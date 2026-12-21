"""Root-owned pull agent for the LiftLab production host (Python 3.12)."""
import datetime as dt
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time
import urllib.request

REPO = "hudayu298-wq/ai-train"
API = "https://api.github.com/repos/" + REPO
OWNER = 265971446
BASE = Path("/opt/liftlab")
CURRENT = BASE / "current"
STATE = Path("/var/lib/liftlab-release")
HOME = Path(__file__).resolve().parent
FIXED = {".env.example", "alembic.ini", *("scripts/" + name + ".py" for name in
         ("backup_data", "send_mail", "manage_account", "agent_worker", "download_retrieval_models"))}
TIMERS = ["liftlab-" + name + ".timer" for name in ("backup", "agent", "mail", "memory")]


def require(ok, reason):
    if not ok:
        raise RuntimeError(reason)


def api(path):
    req = urllib.request.Request(API + path, headers={"User-Agent": "liftlab-release"})
    with urllib.request.urlopen(req, timeout=25) as response:
        return json.load(response)


def main_sha():
    sha = api("/git/ref/heads/main")["object"]["sha"]
    require(re.fullmatch("[0-9a-f]{40}", sha), "invalid main")
    return sha


def run(*cmd, **kwargs):
    subprocess.run(cmd, check=True, **kwargs)


def selected(name):
    if name in FIXED:
        return True
    return (name.startswith(("backend/", "preview/", "deploy/linux/"))
            and not any(p in ("", ".", "..", ".git", ".tools", ".venv", ".pytest_cache", "__pycache__")
                        or p.startswith(".env") for p in name.split("/"))
            and Path(name).suffix.lower() not in (".pyc", ".db", ".sqlite", ".pem", ".key"))


def prepare(root, sha, release):
    tree = api("/git/trees/" + sha + "?recursive=1")
    require(not tree["truncated"], "incomplete tree")
    expected = {item["path"]: item["sha"] for item in tree["tree"]
                if item["type"] == "blob" and selected(item["path"])}
    require(FIXED <= expected.keys(), "missing package files")
    archive = root.parent / "source.tar.gz"
    run("curl", "-fsS", "--max-time", "420", "--retry", "1", "--max-filesize", "268435456",
        "-o", archive, "https://codeload.github.com/" + REPO + "/tar.gz/" + sha, timeout=900)
    files = {}
    with tarfile.open(archive, "r|gz") as tar:
        for member in tar:
            name = member.name.partition("/")[2]
            if name not in expected:
                continue
            require(member.isfile() and member.size <= 128 * 1024**2 and name not in files
                    and (root / name).resolve().is_relative_to(root), "unsafe package entry")
            data = tar.extractfile(member).read()
            oid = hashlib.sha1(b"blob %d\0" % len(data) + data).hexdigest()
            require(oid == expected[name], "content mismatch")
            dest = root / name
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_bytes(data)
            files[name] = hashlib.sha256(data).hexdigest()
            if name.startswith("backend/") and name.endswith(".py"):
                compile(data, name, "exec")
    require(files.keys() == expected.keys(), "incomplete archive")
    (root / "RELEASE.json").write_text(json.dumps(dict(release=release, git_revision=sha,
                                         working_tree_dirty=False, files=files)))
    return files


def pinned(files):
    return {k: v for k, v in files.items() if k.startswith(("backend/migrations/", "deploy/linux/"))
            or k in ("backend/requirements.lock.txt", "alembic.ini", "scripts/backup_data.py")}


def verify_private():
    host = "lianban-test.tail33f536.ts.net"
    ip = subprocess.check_output(["tailscale", "ip", "-4"], text=True).strip()
    for endpoint, code in (("api/health", "200"), ("api/profile", "401"), ("app/", "200")):
        result = subprocess.check_output(["curl", "-sS", "--max-time", "15", "--socks5",
            "127.0.0.1:1055", "--resolve", f"{host}:443:{ip}", "-o", "/dev/null",
            "-w", "%{http_code}", f"https://{host}/{endpoint}"], text=True)
        require(result == code, "private check failed: " + endpoint)


def install(root, release, old):
    web = old / "mobile/build/web"
    try:
        run("bash", root / "deploy/linux/install.sh", root, release, web,
            env=dict(os.environ, PIP_NO_INDEX="1", PIP_FIND_LINKS=str(HOME / "wheels")), timeout=600)
        require(CURRENT.resolve() == BASE / "releases" / release, "wrong release")
        run("diff", "-qr", web, CURRENT / "mobile/build/web")
        verify_private()
    except Exception:
        # No schema, installer or unit changes are accepted by the unattended path.
        if CURRENT.resolve() == BASE / "releases" / release:
            link = BASE / ("restore-" + release)
            link.symlink_to(old)
            os.replace(link, CURRENT)
            run("systemctl", "restart", "liftlab.service")
        elif CURRENT.resolve() == old:
            run("systemctl", "start", "liftlab.service")
        run("systemctl", "start", *TIMERS)
        raise

def parse_request(item, now):
    # Only a freshly published, unedited release owned by this account.
    if ((item.get("author") or {}).get("id") != OWNER or item.get("draft") is not False
            or type(item.get("id")) is not int or not item.get("published_at")):
        return None
    match = re.fullmatch(r"liftlab-(check|deploy)-([0-9a-f]{12})-([0-9]{8,14})",
                         item.get("tag_name", ""))
    if not match or item.get("name") != item["tag_name"]:
        return None
    published = dt.datetime.fromisoformat(item["published_at"]).timestamp()
    updated = dt.datetime.fromisoformat(item["updated_at"]).timestamp()
    if not 0 <= now - published < 1800 or updated > published:
        return None
    return item["id"], match[1], match[2], item["tag_name"]


def latest(confirming=False):
    now = time.time()
    items = api("/releases?per_page=30")
    candidates = [r for item in items if (r := parse_request(item, now))]
    if not candidates:
        return None
    number, operation, prefix, tag = max(candidates)
    if (STATE / str(number)).exists() and not confirming:
        return None
    sha = main_sha()
    target = api("/git/ref/tags/" + tag)["object"]
    if target["type"] == "tag" and re.fullmatch("[0-9a-f]{40}", target["sha"]):
        target = api("/git/tags/" + target["sha"])["object"]
    require(target["type"] == "commit" and target["sha"] == sha and sha.startswith(prefix),
            "tag must directly reference current main")
    return number, operation, sha

def execute(sha, operation, confirm):
    require(operation in ("check", "deploy"), "unknown operation")
    previous = CURRENT.resolve(strict=True)
    require(previous.parent == BASE / "releases", "unexpected production path")
    web = previous / "mobile/build/web"
    require(all((web / f).is_file() for f in ("index.html", "main.dart.js", "flutter_bootstrap.js")),
            "missing existing Web")
    require(shutil.disk_usage(BASE).free > 3 * 1024**3, "low disk space")
    release = time.strftime("%Y%m%dT%H%M%SZ-", time.gmtime()) + sha[:12]
    with tempfile.TemporaryDirectory(dir=STATE) as tmp:
        root = Path(tmp) / "source"
        files = prepare(root, sha, release)
        require(pinned(files) == json.loads((HOME / "pins.json").read_text()), "review required: deployment inputs")
        run("bash", "-n", root / "deploy/linux/install.sh")
        run(previous / ".venv/bin/python", "-I", "-m", "pip", "install", "--dry-run",
            "--ignore-installed", "--no-index", "--find-links", HOME / "wheels",
            "-r", root / "backend/requirements.lock.txt", stdout=subprocess.DEVNULL)
        run("systemctl", "is-active", "--quiet", "liftlab.service")
        verify_private()
        require(CURRENT.resolve() == previous and main_sha() == sha, "release changed during preflight")
        if operation == "deploy":
            require(confirm(), "request changed or expired")
            run("systemctl", "start", "liftlab-backup.service")
            require(CURRENT.resolve() == previous and main_sha() == sha, "release changed during backup")
            install(root, release, previous)
        return {"commit": sha, "operation": operation, "active": CURRENT.resolve().name,
                "verified_files": len(files), "time": int(time.time())}


def main():
    import fcntl
    os.umask(0o077)
    with (STATE / "lock").open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if sys.argv[1:] == ["--check"]:
            print(json.dumps(execute(main_sha(), "check", None)), flush=True)
            return
        require(not sys.argv[1:], "unsupported arguments")
        request = latest()
        if not request:
            return
        number, operation, sha = request
        marker = STATE / str(number)
        if marker.exists():
            return
        # Claim before any side effects. A failure needs a fresh manual request.
        marker.touch(exist_ok=False)
        print("Accepted", number, operation, sha, flush=True)
        receipt = execute(sha, operation, lambda: latest(confirming=True) == request)
        marker.write_text(json.dumps(receipt))
        print(json.dumps(receipt), flush=True)


if __name__ == "__main__":
    main()

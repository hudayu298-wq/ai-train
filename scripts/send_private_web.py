"""Send one checked Web archive from the authorized workstation. Default is preflight only."""
import argparse
import hashlib
from pathlib import Path
import re
import shlex
import subprocess
from uuid import uuid4

HOST = 'root@113.45.193.50'
ACTIVE = '20261221T135703846005Z-6602513f9ef6'


def send(archive, expected, apply):
    key = Path.home() / '.ssh/liftlab_huawei_ed25519'
    worker = Path(__file__).with_name('release_private_web.py')
    if not key.is_file():
        raise RuntimeError('Run on the existing deployment workstation. Do not copy the SSH key.')
    if not re.fullmatch('[0-9a-f]{64}', expected) or hashlib.sha256(archive.read_bytes()).hexdigest() != expected:
        raise ValueError('Web package checksum mismatch')
    options = ['-o', 'StrictHostKeyChecking=yes', '-o', 'IdentitiesOnly=yes', '-i', str(key)]
    remote = '/root/liftlab-web-' + uuid4().hex
    ssh = ['ssh', *options, HOST]
    subprocess.run([*ssh, f'test "$(readlink -f /opt/liftlab/current)" = /opt/liftlab/releases/{ACTIVE} '
                    f'&& mkdir -m 700 {remote}'], check=True)
    for src, dest in [(worker, 'release.py'), (archive, 'web.zip')]:
        subprocess.run(['scp', *options, src.name, HOST + ':' + remote + '/' + dest],
                       cwd=src.parent, check=True)
    script_hash = hashlib.sha256(worker.read_bytes()).hexdigest()
    command = ['python3', '-I', 'release.py', 'web.zip', '--active', ACTIVE, '--sha256', expected]
    if apply:
        command.append('--apply')
    subprocess.run([*ssh, f"cd {remote} && echo '{script_hash}  release.py' | sha256sum -c - && "
                    + shlex.join(command)], check=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('archive', type=Path)
    parser.add_argument('--sha256', required=True)
    parser.add_argument('--apply', action='store_true')
    args = parser.parse_args()
    send(args.archive.resolve(), args.sha256, args.apply)

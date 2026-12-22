"""Windows release helper. Keep the existing signing identity and never install the APK."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import zipfile

ROOT = Path(__file__).resolve().parents[1]
MOBILE = ROOT / 'mobile'
API = 'https://lianban-test.tail33f536.ts.net'


def verify_package(badging, version, code):
    first = badging.splitlines()[0]
    for field, expected in [('name', 'com.liftlab.liftlab'), ('versionName', version),
                            ('versionCode', code)]:
        if f"{field}='{expected}'" not in first.split():
            raise ValueError('Unexpected APK ' + field)
    if 'android.permission.health.READ_WEIGHT' not in badging:
        raise ValueError('Missing Health Connect weight permission')


def build(sdk, java, flutter):
    if not (MOBILE / 'android/key.properties').is_file():
        raise RuntimeError('Use the original signing workstation with android/key.properties')
    if not all(path.exists() for path in (sdk / 'build-tools', java, flutter)):
        raise RuntimeError('Check --sdk, --java and --flutter')
    match = re.search(r'^version: (\d+\.\d+\.\d+)\+(\d+)$',
                      (MOBILE / 'pubspec.yaml').read_text('utf-8'), re.M)
    version, code = match.groups()
    sha = hashlib.sha256((MOBILE / 'lib/live/coaching_engine.dart').read_bytes()).hexdigest()
    env = {**os.environ, 'ANDROID_HOME': str(sdk), 'ANDROID_SDK_ROOT': str(sdk),
           'JAVA_HOME': str(java.parent.parent)}
    subprocess.run([str(flutter), 'pub', 'get', '--enforce-lockfile'], cwd=MOBILE, env=env, check=True)
    subprocess.run([str(flutter), 'build', 'apk', '--release', '--target-platform', 'android-arm64',
                    '--dart-define=API_BASE=' + API, '--dart-define=LIVE_ENGINE_SHA=' + sha,
                    '--no-pub'], cwd=MOBILE, env=env, check=True)
    apk = MOBILE / 'build/app/outputs/flutter-apk/app-release.apk'
    folder = ROOT / '.tools/apks' / f'lianban-{version}-{code}-arm64'
    folder.mkdir(parents=True, exist_ok=True)
    subprocess.run([sys.executable, str(ROOT / 'scripts/export_android_filing.py'),
                    '--apk', str(apk), '--sdk', str(sdk), '--java', str(java),
                    '--api-base', API, '--output', str(folder / 'identity')], check=True)
    tools = sorted((sdk / 'build-tools').iterdir(),
                   key=lambda p: tuple(map(int, re.findall(r'\d+', p.name))), reverse=True)
    aapt = next(p / 'aapt2.exe' for p in tools if (p / 'lib/apksigner.jar').is_file())
    badging = subprocess.check_output([str(aapt), 'dump', 'badging', str(apk)]).decode('utf-8')
    verify_package(badging, version, code)
    with zipfile.ZipFile(apk) as bundle:
        if API.encode() not in bundle.read('lib/arm64-v8a/libapp.so'):
            raise ValueError('Private API endpoint not found in arm64 client')
    digest = hashlib.sha256(apk.read_bytes()).hexdigest()
    target = folder / f'{folder.name}-{digest[:12]}.apk'
    if not target.exists():
        shutil.copyfile(apk, target)
    if hashlib.sha256(target.read_bytes()).hexdigest() != digest:
        raise RuntimeError('APK copy failed verification')
    print(json.dumps({'apk': str(target), 'sha256': digest, 'engine_sha': sha, 'installed': False}))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--sdk', type=Path, default=ROOT / '.tools/android-sdk')
    parser.add_argument('--java', type=Path, default=Path('C:/Program Files/Java/jdk-17/bin/java.exe'))
    parser.add_argument('--flutter', type=Path, default=ROOT / '.tools/flutter/bin/flutter.bat')
    args = parser.parse_args()
    build(args.sdk.resolve(), args.java.resolve(), args.flutter.resolve())

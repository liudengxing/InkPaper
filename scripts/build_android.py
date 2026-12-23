"""InkPaper Android packaging. No installation, tag, push or publication."""
import argparse
from datetime import datetime, timedelta, timezone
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
CLI = ['dart', 'tool/inkpaper.dart']
PROFILES = {
    'debug': ['android-debug'],
    'device': ['android-arm64'],
    'release': ['android-release', 'android-aab'],
}
OUTPUTS = {
    'android-debug': 'flutter-apk/app-debug.apk',
    'android-arm64': 'flutter-apk/app-release.apk',
    'android-release': 'flutter-apk/app-release.apk',
    'android-aab': 'bundle/release/app-release.aab',
}


def require(ok, message):
    if not ok:
        raise ValueError(message)


def output(*args):
    return subprocess.check_output(args, cwd=ROOT, encoding='utf-8', errors='replace').strip()


def sdk_tools():
    sdk = os.getenv('ANDROID_HOME') or os.getenv('ANDROID_SDK_ROOT')
    local = ROOT / 'android/local.properties'
    if local.exists():
        match = re.search(r'^sdk\.dir=(.+)$', local.read_text(encoding='utf-8'), re.M)
        if match:
            sdk = match[1].strip().replace('\\\\', '\\').replace('\\:', ':')
    if not sdk:
        candidates = [Path.home() / 'AppData/Local/Android/Sdk', Path.home() / 'Android/Sdk',
                      Path.home() / 'Library/Android/sdk']
        if shutil.which('adb'):
            candidates.insert(0, Path(shutil.which('adb')).resolve().parents[1])
        sdk = next((d for d in candidates if (d / 'build-tools').is_dir()), None)
    require(sdk, 'Set ANDROID_HOME or sdk.dir in android/local.properties.')
    versions = [p for p in (Path(sdk) / 'build-tools').glob('*')
                if re.fullmatch(r'\d+\.\d+\.\d+', p.name)]
    for folder in sorted(versions, key=lambda p: tuple(map(int, p.name.split('.'))), reverse=True):
        signer = folder / ('apksigner.bat' if os.name == 'nt' else 'apksigner')
        aapt = folder / ('aapt.exe' if os.name == 'nt' else 'aapt')
        if signer.is_file() and aapt.is_file():
            return signer, aapt
    raise ValueError('Android build-tools with apksigner and aapt required.')


def inspect_package(path, tools, version, profile, cert):
    signed = profile != 'debug'
    bundle = path.suffix == '.aab'
    if bundle:
        report = output('jarsigner', '-J-Duser.language=en', '-verify', str(path))
        require('jar verified.' in report and 'unsigned entries' not in report,
                'AAB signature verification failed.')
        report = output('keytool', '-J-Duser.language=en', '-printcert', '-jarfile', str(path))
        fingerprints = re.findall(r'SHA256:\s*([A-Fa-f0-9:]+)', report)
    else:
        signer, aapt = tools
        report = output(str(signer), 'verify', '--print-certs', str(path))
        # apksigner ≤36 prints "Signer #1 certificate SHA-256 digest: …"; 37.0.0
        # (the highest build-tools on the ubuntu-26.04 runner) prints
        # "V3.0 Signer: certificate SHA-256 digest: …". Match the digest line
        # whatever names the signer; the count check below still requires one.
        fingerprints = re.findall(r'certificate SHA-256 digest: (\w+)', report)
        package = output(str(aapt), 'dump', 'badging', str(path)).splitlines()[0]
        name, code = version.split('+')
        for field in ("name='com.didichou.inkpaper'", f"versionCode='{code}'", f"versionName='{name}'"):
            require(field in package, f'APK metadata mismatch: {field}')
    if signed:
        require(len(fingerprints) == 1 and fingerprints[0].replace(':', '').upper() == cert,
                f'Unexpected signing certificate: {path.name}')
    with zipfile.ZipFile(path) as z:
        prefix = 'base/' if bundle else ''
        assets = prefix + 'assets/flutter_assets/'
        for asset in ('fonts/catalog.json', 'assets/fonts/InkPaperBrand-Bold.otf',
                      'assets/fonts/SourceHanSerif-OFL.txt', 'assets/fonts/SourceHanSans-OFL.txt',
                      'assets/fonts/LXGWWenKaiLite-OFL.txt'):
            require(z.getinfo(assets + asset).file_size > 0, f'Missing asset: {asset}')
        require(z.read(assets + 'fonts/catalog.json') == (ROOT / 'fonts/catalog.json').read_bytes(),
                'Font catalog is stale.')
        for pack in json.loads(z.read(assets + 'fonts/catalog.json')):
            for face in pack['faces']:
                require(not any(f.endswith('/' + face['name']) for f in z.namelist()),
                        'Full font packed: ' + face['name'])
        libs = [f[len(prefix):].split('/') for f in z.namelist()
                if f.startswith(prefix + 'lib/') and f.endswith('.so')]
        abis = sorted({f[1] for f in libs})
        if signed:
            expected = ['arm64-v8a'] if profile == 'device' else ['arm64-v8a', 'armeabi-v7a']
            require(abis == expected, f'Unexpected ABI set: {abis}')
            for abi in abis:
                for lib in ('libapp.so', 'libflutter.so'):
                    require(['lib', abi, lib] in libs, f'Missing {abi}/{lib}')
    return abis


def release_date(version, requested):
    # A tag rebuild must retain the original release date, even after midnight.
    if os.getenv('GITHUB_REF_TYPE') == 'tag':
        name = re.escape(version.split('+')[0])
        heading = re.search(
            rf'^## \[{name}\] - (\d{{4}}-\d{{2}}-\d{{2}})\s*$',
            (ROOT / 'CHANGELOG.md').read_text(encoding='utf-8'), re.M,
        )
        require(heading, f'Missing dated CHANGELOG.md entry for {version}')
        recorded = heading[1].replace('-', '')
        require(requested is None or requested == recorded, 'Release date differs from CHANGELOG.md')
        requested = recorded
    if requested is None:
        return datetime.now(timezone(timedelta(hours=8))).strftime('%Y%m%d')
    require(re.fullmatch(r'[0-9]{8}', requested), 'Expected --release-date YYYYMMDD')
    datetime.strptime(requested, '%Y%m%d')
    return requested


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('profile', choices=PROFILES)
    parser.add_argument('--analytics', choices=['true', 'false'], default='false',
                        help='Explicitly enable the invitation in this build only.')
    parser.add_argument('--release-date', metavar='YYYYMMDD',
                        help='Display date for this batch. Defaults to the current date in China.')
    parser.add_argument('--verify', action='store_true', help='Run the batch quality gate once.')
    parser.add_argument('--plan', action='store_true', help='Print plan only. Do not build.')
    args = parser.parse_args()
    version_match = re.search(
        r'^version:\s*(\d+\.\d+\.\d+\+\d+)\s*$',
        (ROOT / 'pubspec.yaml').read_text(encoding='utf-8'), re.M,
    )
    require(version_match, 'Expected version: X.Y.Z+N in pubspec.yaml')
    version = version_match[1]
    args.release_date = release_date(version, args.release_date)
    targets = PROFILES[args.profile]
    checks = [['store-check'], ['verify', '--coverage']] if args.verify else [['deps']]
    commands = [[sys.executable, 'scripts/verify_fonts.py'],
                [sys.executable, 'scripts/verify_voice_model.py']]
    commands.extend(CLI + step for step in checks + [['build', t] for t in targets])
    print(f'InkPaper {version} | release_date={args.release_date} | {args.profile} | analytics={args.analytics}', flush=True)
    if args.plan:
        for command in commands:
            print(' '.join(command))
        return

    # One checkout shares Gradle outputs and Flutter symbol paths. OS locks
    # are released even after a failed or interrupted build.
    (ROOT / 'build').mkdir(exist_ok=True)
    with (ROOT / 'build/inkpaper-android.lock').open('a+b') as lock:
        try:
            if os.name == 'nt':
                import msvcrt
                lock.seek(0)
                msvcrt.locking(lock.fileno(), msvcrt.LK_NBLCK, 1)
            else:
                import fcntl
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError as exc:
            raise ValueError('Another Android build is using this checkout.') from exc
        build(args, version, commands)


def build(args, version, commands):
    dart = shutil.which('dart')
    require(dart, 'Dart not found on PATH. Install the project Flutter SDK.')
    if os.name == 'nt' and dart.lower().endswith('.bat'):
        cached = Path(dart).parent / 'cache/dart-sdk/bin/dart.exe'
        if cached.is_file():
            dart = str(cached)
    tools = sdk_tools()
    if args.profile != 'debug':
        require((ROOT / 'android/key.properties').is_file(), 'Missing android/key.properties')
    cert_match = re.search(
        r"_androidReleaseCertSha256\s*=\s*'([A-F0-9:]+)'",
        (ROOT / CLI[1]).read_text(encoding='utf-8'),
    )
    require(cert_match, 'Could not read pinned Android certificate from CLI.')
    cert = cert_match[1].replace(':', '')
    commit = output('git', 'rev-parse', 'HEAD')
    dirty = bool(output('git', 'status', '--porcelain', '--', '.',
                        ':(exclude)android/release-cert.pem', ':(exclude)android/release-cert.der'))
    now = datetime.now(timezone.utc).strftime('%Y%m%dT%H%M%S%fZ')
    folder = ROOT / 'build/packages' / version / f'{now}-{args.profile}-{commit[:8]}'
    folder.mkdir(parents=True)
    env = dict(os.environ, ENVIRONMENT='development' if args.profile == 'debug' else 'production',
               INKPAPER_RELEASE_DATE=args.release_date, ANALYTICS_UPLOAD_ENABLED='false')
    env.setdefault('PUB_HOSTED_URL', 'https://pub.flutter-io.cn')
    manifest = dict(
        version=version, release_date=args.release_date, profile=args.profile, revision=commit, dirty=dirty,
        analytics=args.analytics == 'true', local_verification=args.verify,
        started_utc=now, artifacts=[],
    )
    for command in commands:
        if command[0] == sys.executable:
            subprocess.run(command, check=True, cwd=ROOT, env=env)
            continue
        building = command[2] == 'build'
        if building:
            env['ANALYTICS_UPLOAD_ENABLED'] = args.analytics
        print('>', ' '.join(command), flush=True)
        subprocess.run([dart, *command[1:]], check=True, cwd=ROOT, env=env)
        if not building:
            continue
        target = command[-1]
        path = ROOT / 'build/app/outputs' / OUTPUTS[target]
        dest = folder / f'InkPaper-{version}-{args.profile}-{commit[:8]}{path.suffix}'
        shutil.copy2(path, dest)
        abis = inspect_package(dest, tools, version, args.profile, cert)
        with dest.open('rb') as stream:
            sha = hashlib.sha256()
            for chunk in iter(lambda: stream.read(1024 * 1024), b''):
                sha.update(chunk)
            digest = sha.hexdigest()
        manifest['artifacts'].append(dict(file=dest.name, bytes=dest.stat().st_size,
                                          sha256=digest, abis=abis, target=target))
        print(f'{dest.name}  {dest.stat().st_size} bytes  SHA256 {digest}')
        if args.profile != 'debug':
            for abi in abis:
                arch = {'armeabi-v7a': 'arm', 'arm64-v8a': 'arm64'}[abi]
                symbol = ROOT / f'build/symbols/app.android-{arch}.symbols'
                require(symbol.is_file(), f'Missing debug symbols: {symbol}')
                symbol_dir = folder / 'symbols' / target
                symbol_dir.mkdir(parents=True, exist_ok=True)
                shutil.copy2(symbol, symbol_dir / symbol.name)
    (folder / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n', encoding='utf-8')
    if os.getenv('GITHUB_ACTIONS') == 'true' and os.getenv('GITHUB_ENV'):
        with open(os.environ['GITHUB_ENV'], 'a', encoding='utf-8') as github_env:
            print(f'INKPAPER_PACKAGES={folder.relative_to(ROOT).as_posix()}', file=github_env)
    print('Verified packages:', folder)


if __name__ == '__main__':
    try:
        main()
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError, zipfile.BadZipFile) as error:
        sys.exit(f'Build stopped: {error}')

"""Verify a single-ABI Flutter APK and write safe build metadata."""
import argparse
import hashlib
import json
from pathlib import Path
import zipfile


def inspect_apk(apk, abi, mode, revision):
    with zipfile.ZipFile(apk) as archive:
        if archive.testzip() is not None:
            raise ValueError('APK ZIP checksum failed')
        entries = archive.infolist()
        names = {entry.filename for entry in entries}
        libraries = [entry for entry in entries
                     if entry.filename.startswith('lib/')
                     and entry.filename.endswith('.so')]
        actual = sorted({entry.filename.split('/')[1] for entry in libraries})
        if actual != [abi]:
            raise ValueError(f'Expected only {abi}; found {actual}')
        required = {'libflutter.so', 'libsqlite3.so'}
        if mode == 'release':
            required.add('libapp.so')
        if abi == 'arm64-v8a':
            required.add('libAMapSDK_MAP_v10_1_200.so')
        missing = sorted(name for name in required
                         if f'lib/{abi}/{name}' not in names)
        if missing:
            raise ValueError(f'Missing native libraries: {missing}')
        kernel = 'assets/flutter_assets/kernel_blob.bin' in names
        if kernel != (mode == 'debug'):
            raise ValueError('Dart kernel does not match requested build mode')
        if mode == 'release' and any('libVkLayer_' in name for name in names):
            raise ValueError('Release contains a debug Vulkan validation layer')
        size = apk.stat().st_size
        return {
            'revision': revision,
            'mode': mode,
            'abi': abi,
            'apkBytes': size,
            'apkMB': round(size / 1_000_000, 2),
            'apkMiB': round(size / (1024 * 1024), 2),
            'sha256': hashlib.sha256(apk.read_bytes()).hexdigest(),
            'nativeLibraries': [
                {'name': entry.filename, 'bytes': entry.file_size}
                for entry in sorted(libraries, key=lambda entry: entry.filename)
            ],
        }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--apk', type=Path, required=True)
    parser.add_argument('--abi', choices=['arm64-v8a', 'x86_64'], required=True)
    parser.add_argument('--mode', choices=['debug', 'release'], required=True)
    parser.add_argument('--revision', required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    try:
        report = inspect_apk(args.apk, args.abi, args.mode, args.revision)
    except (OSError, ValueError, zipfile.BadZipFile) as error:
        parser.exit(1, f'APK verification failed: {error}\n')
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(report, indent=2) + '\n', encoding='utf-8')
    print(json.dumps(report))


if __name__ == '__main__':
    main()

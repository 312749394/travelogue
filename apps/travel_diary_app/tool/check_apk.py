"""Verify a single-ABI Flutter APK and write safe build metadata."""
import argparse
import hashlib
import json
import re
import struct
from pathlib import Path
import zipfile


AMAP_JNI_CLASSES = {
    'Lcom/autonavi/base/ae/gmap/GLMapEngine;',
    'Lcom/autonavi/base/ae/gmap/GLMapState;',
    'Lcom/autonavi/base/amap/mapcore/MapConfig;',
    'Lcom/amap/api/maps/model/LatLng;',
    'Lcom/amap/api/location/AMapLocation;',
}


def dex_classes(data):
    """Read defined class names, rather than strings referencing removed classes."""
    if len(data) < 112 or not data.startswith(b'dex\n'):
        raise ValueError('Invalid DEX header')
    try:
        string_count, string_offset = struct.unpack_from('<II', data, 56)
        type_count, type_offset = struct.unpack_from('<II', data, 64)
        class_count, class_offset = struct.unpack_from('<II', data, 96)
        if any(offset + count * width > len(data) for offset, count, width in (
            (string_offset, string_count, 4), (type_offset, type_count, 4),
            (class_offset, class_count, 32),
        )):
            raise ValueError('Invalid DEX table bounds')
        result = set()
        for index in range(class_count):
            type_index = struct.unpack_from('<I', data, class_offset + index * 32)[0]
            if type_index >= type_count:
                raise ValueError('Invalid DEX class index')
            string_index = struct.unpack_from('<I', data, type_offset + type_index * 4)[0]
            if string_index >= string_count:
                raise ValueError('Invalid DEX string index')
            pos = struct.unpack_from('<I', data, string_offset + string_index * 4)[0]
            for _ in range(5):
                byte = data[pos]
                pos += 1
                if byte < 128:
                    break
            else:
                raise ValueError('Invalid DEX string length')
            end = data.index(0, pos)
            result.add(data[pos:end].decode('utf-8', errors='replace'))
        return result
    except (IndexError, struct.error) as error:
        raise ValueError('Invalid DEX class table') from error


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
        classes = set()
        for name in names:
            if re.fullmatch(r'classes\d*\.dex', name):
                classes.update(dex_classes(archive.read(name)))
        missing_classes = sorted(AMAP_JNI_CLASSES - classes)
        if missing_classes:
            raise ValueError(f'Missing AMap JNI classes: {missing_classes}')
        size = apk.stat().st_size
        return {
            'revision': revision,
            'mode': mode,
            'abi': abi,
            'amapJniClassesVerified': sorted(AMAP_JNI_CLASSES),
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

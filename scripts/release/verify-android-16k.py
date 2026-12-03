#!/usr/bin/env python3
"""Check all packaged arm64 ELF LOAD segments and uncompressed APK offsets."""
import argparse
import hashlib
import json
from pathlib import Path
import struct
import zipfile


def load_segments(binary):
    if binary[:6] != b'\x7fELF\x02\x01':
        raise ValueError('Expected ELF64 little endian')
    offset = struct.unpack_from('<Q', binary, 32)[0]
    entry, count = struct.unpack_from('<HH', binary, 54)
    segments = []
    for index in range(count):
        kind, flags, start, address, _, size, memory, alignment = struct.unpack_from('<IIQQQQQQ', binary, offset + index * entry)
        if kind == 1:
            segments.append({'offset': start, 'vaddr': address, 'alignment': alignment})
    return segments


def verify(path):
    if path.is_dir():
        results = []
        for library in sorted(path.glob("arm64-v8a/*.so")):
            binary = library.read_bytes()
            segments = load_segments(binary)
            okay = bool(segments) and all(s["alignment"] >= 16384 and (s["vaddr"] - s["offset"]) % 16384 == 0 for s in segments)
            results.append({"name": str(library.relative_to(path)), "sha256": hashlib.sha256(binary).hexdigest(), "elf16k": okay, "zip16k": True, "segments": segments})
        return {"profile": "openmuse.android-native-16k/1", "artifact": str(path), "passed": bool(results) and all(r["elf16k"] for r in results), "libraries": results}

    results = []
    with path.open('rb') as source, zipfile.ZipFile(path) as archive:
        for item in archive.infolist():
            if not (item.filename.startswith('lib/arm64-v8a/') and item.filename.endswith('.so')):
                continue
            binary = archive.read(item)
            segments = load_segments(binary)
            source.seek(item.header_offset)
            header = source.read(30)
            if header[:4] != b'PK\x03\x04':
                raise ValueError('Invalid ZIP local header')
            name_size, extra_size = struct.unpack_from('<HH', header, 26)
            data_offset = item.header_offset + 30 + name_size + extra_size
            elf_ok = bool(segments) and all(s['alignment'] >= 16384 and (s['vaddr'] - s['offset']) % 16384 == 0 for s in segments)
            zip_ok = item.compress_type != zipfile.ZIP_STORED or data_offset % 16384 == 0
            results.append({'name': item.filename, 'sha256': hashlib.sha256(binary).hexdigest(), 'elf16k': elf_ok, 'zip16k': zip_ok, 'dataOffset': data_offset, 'segments': segments})
    return {'profile': 'openmuse.android-16k/1', 'artifact': str(path), 'apkSha256': hashlib.sha256(path.read_bytes()).hexdigest(), 'passed': bool(results) and all(r['elf16k'] and r['zip16k'] for r in results), 'libraries': results}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('apk', type=Path)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    result = verify(args.apk)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(result, indent=2) + '\n')
    print('Android ELF/ZIP 16 KB:', 'PASS' if result['passed'] else 'FAIL', len(result['libraries']), 'libraries')
    for library in result['libraries']:
        if not library['elf16k'] or not library['zip16k']:
            print('Rejected:', library['name'], 'ELF', library['elf16k'], 'ZIP', library['zip16k'])
    raise SystemExit(0 if result['passed'] else 1)

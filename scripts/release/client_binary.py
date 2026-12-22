#!/usr/bin/env python3
"""Offline handoff of compiled Flutter applications, with an independently pinned receipt."""
import argparse
import hashlib
import io
import json
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import stat
import subprocess
import tempfile
import unicodedata
import zipfile

ROOT = Path(__file__).resolve().parents[2]
CHANNELS = {'apk': 'client.apk', 'aab': 'client.aab', 'ios': 'Runner.app',
            'ipa': 'client.ipa', 'macos': 'OpenMuse.app', 'web': 'web'}
SOURCE = {'.dart', '.dill', '.rs', '.map', '.symbols', '.dwarf', '.pdb', '.dsym',
          '.swift', '.kt', '.java', '.py', '.cc', '.cpp', '.o', '.class'}
DENY = {'kernel_blob.bin', 'vm_snapshot_data', 'isolate_snapshot_data',
        'pubspec.yaml', 'pubspec.lock', 'package_config.json', 'cargo.toml',
        '.git', '.dart_tool', '.private-components', 'build.dart'}
MAX_BYTES = 3 * 1024**3


def require(value, reason):
    if not value:
        raise ValueError(reason)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def identity(root):
    revision = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=root, text=True).strip()
    pin = json.loads((root / 'config/smart-document-source.json').read_bytes())['commit']
    require(re.fullmatch('[0-9a-f]{40}', pin), 'Invalid document revision')
    return {'client': revision, 'document': pin}


def validate_name(name, seen, android=False):
    parts = name.split('/')
    key = unicodedata.normalize('NFC', name).casefold()
    require(all(part not in ('', '.', '..') for part in parts)
            and not re.search(r'[\\:\x00-\x1f]', name), 'Unsafe file name')
    # AAPT shortens resource names case-sensitively. The signed Android
    # container is copied intact and these entries are never extracted.
    identity = name if android and name.startswith(('res/', 'base/res/')) else key
    require(identity not in seen, 'Duplicate payload path')
    seen.add(identity)
    require(not set(key.split('/')) & DENY and PurePosixPath(key).suffix not in SOURCE
            and '.dsym/' not in key, 'Source or intermediate in compiled payload')


def inspect_bytes(name, data, budget, depth=0):
    budget[0] -= len(data)
    require(depth <= 5 and budget[0] >= 0, 'Payload inspection limit')
    if data.startswith(b'PK\x03\x04'):
        with zipfile.ZipFile(io.BytesIO(data)) as archive:
            return inspect_zip(archive, budget, depth+1)
    if name.casefold().endswith(('.js', '.mjs', '.css')):
        require(not re.search(rb'(?m)^\s*(?://|/\*)[#@]\s*sourceMappingURL=\s*(?![a-zA-Z0-9_.-]+\.map\s*$)', data),
                'Embedded or remote source map')
    require(not data.startswith((b'\x90\xab\xcd\xef', b'\xef\xcd\xab\x90')),
            'Dart kernel intermediate')
    return {}


def inspect_zip(archive, budget, depth, android=False):
    seen, entries = set(), {}
    require(depth <= 5 and len(archive.filelist) <= 100000, 'Archive inspection limit')
    for entry in archive.infolist():
        validate_name(entry.filename.removesuffix('/'), seen, android)
        require(stat.S_IFMT(entry.external_attr >> 16) in (0, stat.S_IFREG, stat.S_IFDIR),
                'Unexpected archive link or special file')
        if entry.is_dir():
            continue
        require(entry.file_size <= budget[0], 'Expanded payload too large')
        data = archive.read(entry)
        inspect_bytes(entry.filename, data, budget, depth)
        entries[entry.filename] = data[:8]
    return entries


def check_layout(target, entries):
    if target in ('apk', 'aab'):
        prefix = 'base/' if target == 'aab' else ''
        native = prefix + 'lib/arm64-v8a/'
        manifest = prefix + ('manifest/' if prefix else '') + 'AndroidManifest.xml'
        require(manifest in entries, 'Missing Android manifest')
        for lib in ['libapp.so', 'libmuse_smart_document.so']:
            require(entries.get(native+lib, b'').startswith(b'\x7fELF\x02\x01'), 'Missing Android AOT or document library')
    elif target == 'web':
        require('index.html' in entries and entries.get('main.dart.js')
                and any(k.endswith('/muse_smart_document_bg.wasm') and v.startswith(b'\0asm')
                        for k, v in entries.items()), 'Missing compiled browser application or WASM')
    else:
        base = {'ipa': 'Payload/Runner.app/', 'ios': '', 'macos': 'Contents/'}[target]
        require(base + 'Info.plist' in entries, 'Missing Apple app metadata')
        for lib in ('App', 'muse_smart_document'):
            name = base + 'Frameworks/' + lib + '.framework/'
            require(any(entries.get(name+part+lib, b'')[:4] in
                        (b'\xcf\xfa\xed\xfe', b'\xca\xfe\xba\xbe', b'\xca\xfe\xba\xbf')
                        for part in ('', 'Versions/A/')), 'Missing Apple AOT or document framework')


def inventory(target, path):
    require(not path.is_symlink(), 'Refusing linked input')
    budget = [MAX_BYTES]
    if target in ('apk', 'aab', 'ipa'):
        require(path.is_file() and path.stat().st_size <= MAX_BYTES, 'Invalid app archive')
        with zipfile.ZipFile(path) as archive:
            check_layout(target, inspect_zip(archive, budget, 1, target in ('apk', 'aab')))
        with path.open('rb') as stream:
            hasher = hashlib.sha256()
            for chunk in iter(lambda: stream.read(1024 * 1024), b''):
                hasher.update(chunk)
        return hasher.hexdigest()
    require(path.is_dir(), 'Expected an application directory')
    files, seen, entries = [], set(), {}
    for item in sorted(path.rglob('*')):
        name = item.relative_to(path).as_posix()
        validate_name(name, seen)
        mode = item.lstat().st_mode
        if stat.S_ISLNK(mode):
            require(name.startswith('Contents/Frameworks/'), 'Link outside framework tree')
            dest = os.readlink(item)
            require(target == 'macos' and not os.path.isabs(dest)
                    and item.resolve(strict=True).is_relative_to(path.resolve()),
                    'Unsafe framework link')
            files.append([name, 'link', dest])
        elif not stat.S_ISDIR(mode):
            require(stat.S_ISREG(mode) and item.stat().st_size <= budget[0], 'Unexpected file')
            data = item.read_bytes()
            inspect_bytes(name, data, budget)
            entries[name] = data[:8]
            files.append([name, mode & 0o111, sha(data)])
    check_layout(target, entries)
    return sha(json.dumps(files, separators=(',', ':')).encode())


def consume(bundle, output, pin, target, version, build, channel, purpose, source):
    require(target in CHANNELS and re.fullmatch(r'[0-9]+[.][0-9]+[.][0-9]+', version)
            and re.fullmatch('[1-9][0-9]*', build) and re.fullmatch('[a-z][a-z0-9-]{0,30}', channel),
            'Invalid handoff identity')
    if purpose == 'distribution':
        lanes = {'apk': ('cn',), 'aab': ('play',), 'ipa': ('ios-appstore', 'ios-cn', 'ios-us')}
        require(channel in lanes.get(target, ()), 'Not a supported store payload')
    else:
        require(purpose == 'validation', 'Unknown purpose')
    require(pin and re.fullmatch('[0-9a-f]{64}', pin), 'Missing trusted SHA-256 receipt pin')
    receipt = bundle / 'receipt.json'
    require(bundle.resolve() == bundle.absolute() and not bundle.is_symlink() and not receipt.is_symlink() and receipt.is_file()
            and receipt.stat().st_size <= 4096, 'Invalid receipt')
    raw = receipt.read_bytes()
    require(sha(raw) == pin, 'Receipt digest mismatch')
    meta = json.loads(raw)
    expected = dict(schema=1, target=target, version=version, build=build, channel=channel,
                    purpose=purpose, **source)
    digest = meta.pop('payloadSha256', '')
    require(isinstance(digest, str) and re.fullmatch('[0-9a-f]{64}', digest), 'Malformed payload digest')
    require(meta == expected, 'Wrong build, channel, source or target')
    name = CHANNELS[target]
    require({p.name for p in bundle.iterdir()} == {name, 'receipt.json'}, 'Unexpected sidecar')
    payload = bundle / name
    require(inventory(target, payload) == digest, 'Payload digest mismatch')
    require(not output.resolve().is_relative_to(bundle.resolve()), 'Output cannot modify handoff')
    require(not output.is_symlink() and not output.exists() and output.resolve() == output.absolute(),
            'Use a new unlinked output')
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as tmp:
        dest = Path(tmp) / name
        if payload.is_file():
            shutil.copyfile(payload, dest, follow_symlinks=False)
        else:
            shutil.copytree(payload, dest, symlinks=True)
        require(inventory(target, dest) == digest, 'Staging verification failed')
        dest.rename(output)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('bundle', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('--pin', required=True)
    parser.add_argument('--target', choices=CHANNELS, required=True)
    parser.add_argument('--version', required=True)
    parser.add_argument('--build', required=True)
    parser.add_argument('--channel', required=True)
    parser.add_argument('--purpose', choices=['validation', 'distribution'], required=True)
    args = parser.parse_args()
    require(not subprocess.check_output(['git', 'status', '--porcelain', '--untracked-files=no'],
                                        cwd=ROOT).strip(), 'Dirty client checkout')
    for private in ['plugins/smart-document', 'distribution/openmuse_smart_document_plugins',
                    '.private-components']:
        require(not os.path.lexists(ROOT / private), 'Use a source-free client checkout')
    consume(**vars(args), source=identity(ROOT))


if __name__ == '__main__':
    main()

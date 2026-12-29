#!/usr/bin/env python3
"""Verify the sibling PDF SDK and stage only the platform runtime files."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[2]
SDK = ROOT.parent / 'pdf-product' / 'sdk'


def require(condition, reason):
    if not condition:
        raise SystemExit('Invalid PDF product: ' + reason)


def verify(mobile104=False):
    if mobile104:
        pin = json.loads((ROOT / 'config/release/mobile-1.0.4-plugins.json').read_bytes())['pdf']
    else:
        pin = json.loads((ROOT / 'config/pdf-product.json').read_bytes())
    commit = subprocess.check_output(['git', '-C', str(SDK), 'rev-parse', 'HEAD'], text=True).strip()
    require(commit == pin['commit'], 'unexpected revision')
    manifest = SDK / 'manifest.json'
    require(not manifest.is_symlink(), 'manifest link')
    data = manifest.read_bytes()
    require(hashlib.sha256(data).hexdigest() == pin['manifestSha256'], 'manifest digest')
    spec = json.loads(data)
    require((spec['version'], spec['abi'], spec['editAbi']) == (pin['version'], 3, 6), 'ABI')
    files = spec['files']
    for path in SDK.rglob('*'):
        name = path.relative_to(SDK).as_posix()
        if name.split('/')[0] in {'.dart_tool', 'build', '.flutter-plugins-dependencies',
                                  'pubspec.lock', 'manifest.json', '.gitattributes'}:
            continue
        require(not path.is_symlink() and (path.is_dir() or name in files), name)
    for name, digest in files.items():
        path = SDK / name
        require(path.resolve().is_relative_to(SDK.resolve()) and path.is_file(), name)
        require(path.suffix not in {'.rs', '.h', '.cpp', '.c', '.dill', '.map', '.a'}, name)
        require(hashlib.sha256(path.read_bytes()).hexdigest() == digest, name)
    return files


# arm64 SDK 1.0.4, stripped with NDK 28.2.13676358. Pin BOTH inputs and
# outputs so that no other native library can replace the verified SDK.
ANDROID_READER = 'platform/android/arm64-v8a/libkspfreetext.so'
READER_INPUT = '328596871492a0c518df9ec2af816e3f2f124d35d031e322e2d22690f8a877d2'
READER_RELEASE = 'dbd08bfe0ea566d76cfd8eea09236ad67f41ba011b95b05ff9b56ca380d21cc5'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--mobile-104', action='store_true')
    parser.add_argument('--llvm-strip', type=Path, help='NDK llvm-strip for 1.0.4 Android release')
    args = parser.parse_args()
    files = verify(args.mobile_104)
    if args.llvm_strip:
        require(args.mobile_104 and files.get(ANDROID_READER) == READER_INPUT, 'unrecognized reader')
    for name, digest in files.items():
        if not name.startswith('platform/'):
            continue
        platform, relative = name.split('/', 2)[1:]
        if platform == 'web':
            target = ROOT / 'app/openmuse_web/web' / relative
        else:
            target = ROOT / 'target/pdf-product-mobile' / platform / relative
        data = (SDK / name).read_bytes()
        require(hashlib.sha256(data).hexdigest() == digest, name)
        require(target.resolve() == target, 'linked output')
        target.parent.mkdir(parents=True, exist_ok=True)
        if args.llvm_strip and name == ANDROID_READER:
            data = subprocess.check_output([args.llvm_strip, '--strip-unneeded', SDK / name, '-o', '-'])
            require(hashlib.sha256(data).hexdigest() == READER_RELEASE, 'stripped reader digest')
        target.write_bytes(data)
    print(f'PDF product ABI 3 / edit ABI 6 verified ({len(files)} files)')


if __name__ == '__main__':
    main()

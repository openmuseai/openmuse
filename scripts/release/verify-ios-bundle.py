#!/usr/bin/env python3
"""Check iOS privacy declarations, asset binaries and Notes exports before upload."""

import argparse
import pathlib
import plistlib
import re
import subprocess


def verify(app: pathlib.Path, version=None, build_number=None) -> None:
    info = plistlib.loads((app / 'Info.plist').read_bytes())
    for key, pattern, expected in (
        ('CFBundleShortVersionString', r'[0-9]+[.][0-9]+[.][0-9]+', version),
        ('CFBundleVersion', r'[1-9][0-9]*', build_number),
    ):
        value = info.get(key)
        if not isinstance(value, str) or not re.fullmatch(pattern, value):
            raise SystemExit(f'Missing or invalid {key}')
        if expected is not None and value != expected:
            raise SystemExit(f'{key} differs from the requested release')
    for bundle in app.glob('*.bundle'):
        metadata = bundle / 'Info.plist'
        if metadata.is_file():
            executable = plistlib.loads(metadata.read_bytes()).get('CFBundleExecutable')
            if executable and not (bundle / executable).is_file():
                raise SystemExit(f'{bundle.name} declares a missing executable')
    if version == '1.0.4':
        for dylib in (app / 'Frameworks').glob('*.dylib'):
            if not dylib.name.startswith('libswift'):
                raise SystemExit(f'Unsupported standalone iOS library: {dylib.name}')
    # file_picker's bundled photo picker references protected Photos APIs even
    # when a user only opens documents. Apple checks these in the final binary.
    required_purposes = (
        'NSPhotoLibraryUsageDescription',
        'NSMicrophoneUsageDescription',
        'NSLocalNetworkUsageDescription',
    )
    missing_purposes = [key for key in required_purposes
                        if not isinstance(info.get(key), str)
                        or not info[key].strip()]
    if missing_purposes:
        raise SystemExit('Missing iOS privacy purpose strings:\n' +
                         '\n'.join(missing_purposes))
    print('iOS privacy purpose strings: PASS (Photos, microphone, local network)')
    assets = app / "Frameworks/App.framework/flutter_assets"
    if not assets.is_dir():
        raise SystemExit(f"Missing Flutter assets: {assets}")
    executable_magic = {
        b"\xfe\xed\xfa\xce", b"\xce\xfa\xed\xfe",
        b"\xfe\xed\xfa\xcf", b"\xcf\xfa\xed\xfe",
        b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca",
        b"\xca\xfe\xba\xbf", b"\xbf\xba\xfe\xca",
        b"\x7fELF",
    }
    rejected = []
    for path in assets.rglob("*"):
        if not path.is_file():
            continue
        with path.open("rb") as stream:
            header = stream.read(4)
        if header in executable_magic or path.suffix.lower() in {
            ".dylib", ".so", ".dll", ".exe",
        }:
            rejected.append(str(path.relative_to(app)))
    if rejected:
        raise SystemExit("Native binaries are not permitted as iOS assets:\n" +
                         "\n".join(rejected))
    if (assets / 'packages/openmuse_siyuan_client/assets/runtime.zip').is_file():
        executable = info['CFBundleExecutable']
        exports = ''
        for binary in [app / executable, app / (executable + '.debug.dylib')]:
            if binary.is_file():
                exports += subprocess.check_output(
                    ['xcrun', 'dyld_info', '-exports', str(binary)], text=True,
                )
        required = {'muse_siyuan_' + name for name in
                    ['start', 'status', 'free', 'flush', 'suspend', 'resume']}
        missing = sorted(name for name in required
                         if not re.search(r'\s_' + name + r'(?:\s|$)', exports))
        if missing:
            raise SystemExit('Notes static FFI exports missing from final iOS binary:\n' + '\n'.join(missing))
        print('iOS Notes static FFI exports: PASS (6 entry points)')
    print("iOS asset executable scan: PASS")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=pathlib.Path)
    parser.add_argument('--version')
    parser.add_argument('--build-number')
    args = parser.parse_args()
    verify(args.app, args.version, args.build_number)

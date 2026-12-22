"""Stage a pinned DocumentCore for a source-free packaging job."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil
import struct
from urllib.parse import unquote, urljoin, urlparse
import tempfile

FILES = {
    'android-arm64': ('aarch64-linux-android.so',),
    'ios-arm64': ('aarch64-apple-ios.dylib',),
    'macos-arm64': ('aarch64-apple-darwin.dylib',),
    'web': ('muse_smart_document.js', 'muse_smart_document_bg.wasm'),
}


def digest(data):
    return hashlib.sha256(data).hexdigest()


def check_format(platform, name, data):
    if platform == 'web':
        if name.endswith('.wasm'):
            return data.startswith(b'\0asm\x01\0\0\0')
        return b'globalThis.muse_smart_document_wasm' in data
    if b'muse_smart_document_call' not in data or b'muse_smart_document_free' not in data:
        return False
    if platform == 'android-arm64':
        return data.startswith(b'\x7fELF\x02\x01') and data[16:20] == b'\x03\x00\xb7\x00'
    if data[:8] != b'\xcf\xfa\xed\xfe\x0c\0\0\x01' or data[12:16] != b'\x06\0\0\0':
        return False
    # LC_BUILD_VERSION distinguishes an arm64 device from simulator and Mac.
    offset = 32
    count, length = struct.unpack_from('<II', data, 16)
    end = offset + length
    if end > len(data) or count > length // 8:
        return False
    platforms = []
    for _ in range(count):
        cmd, size = struct.unpack_from('<II', data, offset)
        if size < 8 or offset + size > end:
            return False
        if cmd == 0x32 and size >= 24:
            platforms.append(struct.unpack_from('<I', data, offset + 8)[0])
        offset += size
    return offset == end and platforms == [2 if platform == 'ios-arm64' else 1]


def stage(source, destination, platform, version, pin):
    if destination.exists() or destination.is_symlink():
        raise ValueError('Use a fresh staging directory')
    manifest = (source / 'manifest.json').read_bytes()
    if digest(manifest) != pin:
        raise ValueError('DocumentCore manifest SHA-256 mismatch')
    lock = json.loads(manifest)
    if (lock['schema'] != 'openmuse.document-core/1' or lock['version'] != version
            or not re.fullmatch('[0-9a-f]{40}', lock['revision'])):
        raise ValueError('Unexpected DocumentCore version or revision')
    with tempfile.TemporaryDirectory(dir=destination.parent) as tmp:
        output = Path(tmp) / 'package'
        output.mkdir()
        for name in FILES[platform]:
            path = source / name
            if path.is_symlink() or not path.is_file() or path.stat().st_size > 64 << 20:
                raise ValueError('Missing or invalid DocumentCore file: ' + name)
            data = path.read_bytes()
            if digest(data) != lock['artifacts'][platform][name]:
                raise ValueError('DocumentCore SHA-256 mismatch: ' + name)
            if not check_format(platform, name, data):
                raise ValueError('Wrong DocumentCore format: ' + name)
            if any(marker in data for marker in (b'/Users/', b'/private/var/folders/', b'\\Users\\')):
                raise ValueError('DocumentCore contains a local build path')
            (output / name).write_bytes(data)
        output.rename(destination)


def stage_flutter_core(config, doc, staging, platform, source, pin):
    """Keep the Flutter binding and replace the source-building native hook."""
    name = 'openmuse_smart_document'
    package, = [p for p in doc['packages'] if p['name'] == name]
    location = urlparse(urljoin(config.resolve().as_uri(), package['rootUri']))
    if location.scheme != 'file' or location.netloc:
        raise ValueError('Expected a local Flutter binding package')
    binding = Path(unquote(location.path))
    version, = re.findall(r'^version:\s*([0-9]+\.[0-9]+\.[0-9]+)\s*$',
                          (binding / 'pubspec.yaml').read_text(), re.MULTILINE)
    target = platform + '-arm64'
    for item in (target, 'web'):
        stage(source, staging / item, item, version, pin)
    root = staging / name
    root.mkdir()
    shutil.copyfile(binding / 'pubspec.yaml', root / 'pubspec.yaml')
    shutil.copytree(binding / 'lib', root / 'lib')
    shutil.copytree(binding / 'assets', root / 'assets')
    for filename in FILES['web']:
        shutil.copyfile(staging / 'web' / filename, root / 'assets' / 'wasm' / filename)
    binary = (staging / target / FILES[target][0]).read_bytes()
    library = 'libmuse_smart_document.' + ('so' if platform == 'android' else 'dylib')
    (root / library).write_bytes(binary)
    hook = Path(__file__).with_name('document_core_hook.dart.in').read_text()
    (root / 'hook').mkdir()
    (root / 'hook/build.dart').write_text(
        hook.replace('TARGET_OS', 'iOS' if platform == 'ios' else 'android')
            .replace('LIBRARY_NAME', library).replace('EXPECTED_SHA256', digest(binary)))
    package['rootUri'] = root.resolve().as_uri() + '/'


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('destination', type=Path)
    parser.add_argument('--platform', choices=FILES, required=True)
    parser.add_argument('--version', required=True)
    parser.add_argument('--pin', required=True, help='Manifest SHA-256 from the release lock')
    stage(**vars(parser.parse_args()))

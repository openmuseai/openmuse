#!/usr/bin/env python3
"""Reject excluded mobile implementations, identifiers and payloads.

A technical exclusion check; passing does not certify copyright ownership.
"""
import argparse
import hashlib
import json
import io
import os
import zlib
from pathlib import Path
import re
import runpy
import subprocess
import struct
import tempfile
import plistlib
import stat
import zipfile
from urllib.parse import unquote, urljoin, urlparse

FORBIDDEN = re.compile(r'word_core|openmuse_office_(?:docx|viewers)|pdfium|pdfrx|gridcraft|spreadsheet_engine|pdf_rebuild|word_render|word_editor|siyuan|genoffice|ioffice|kspfreetext|cn[/._]wps', re.I)
FORBIDDEN_PACKAGES = {'openmuse_office_docx', 'openmuse_office_viewers', 'word_editor', 'word_render', 'pdf_rebuild_flutter', 'pdfium_dart', 'pdfium_flutter', 'pdfrx', 'spreadsheet_editor', 'openmuse_siyuan_client', 'openmuse_siyuan_plugin'}
FORBIDDEN_PERMISSIONS = {
    'android.permission.READ_EXTERNAL_STORAGE',
    'android.permission.WRITE_EXTERNAL_STORAGE',
    'android.permission.READ_MEDIA_IMAGES',
    'android.permission.READ_MEDIA_VIDEO',
    'android.permission.READ_MEDIA_AUDIO',
    'android.permission.READ_MEDIA_VISUAL_USER_SELECTED',
    'android.permission.READ_CONTACTS',
    'android.permission.CAMERA',
    'android.permission.ACCESS_FINE_LOCATION',
    'android.permission.ACCESS_COARSE_LOCATION',
    'android.permission.READ_PHONE_STATE',
    'com.google.android.gms.permission.AD_ID',
}


# Scan payloads as well as names: Flutter notices, DEX, AOT strings and nested
# offline bundles can retain an excluded implementation under a neutral name.
CONTENT = re.compile(FORBIDDEN.pattern.encode('ascii'), re.I)
BUILD_PATH = re.compile(
    rb'(?:/(?:Users)/[^/\0]+/|/private/var/folders/|/home/[^/\0]+/(?:\.cargo|\.pub-cache|work|build)/'
    rb'|[a-z]:[\\/]Users[\\/][^\\/\0]+[\\/])', re.I)
MAX_EXPANDED = 512 * 1024 * 1024


def load_profile(name):
    if name is None:
        return None
    if name != 'mobile-1.0.3':
        raise ValueError('Unknown mobile closure profile')
    path = Path(__file__).resolve().parents[2] / 'config/release/mobile-1.0.3-closure.json'
    value = json.loads(path.read_text())
    if (value.get('schema') != 'openmuse.mobile-closure/1'
            or value.get('version') != '1.0.3'
            or value.get('allowedImplementationInPinnedArtifacts') != 'genoffice'
            or value.get('allowedHostIdentifiers') != ['io.openmuse/genoffice-pptx']
            or value.get('allowedLiteralsInPinnedArtifacts') != ['aiOfficeTabs']
            or set(value.get('bundledArtifacts', {})) != {'flutter_assets/assets/bundled/slides-0.9.7.mcpb'}
            or any(not re.fullmatch('[a-f0-9]{64}', v) for v in value['bundledArtifacts'].values())):
        raise ValueError('Invalid mobile closure profile')
    return value


def pdf_profile(platform, mobile104=False):
    prepare = Path(__file__).resolve().parents[1] / 'ci/prepare-pdf-product.py'
    sdk = runpy.run_path(str(prepare))
    files = sdk['verify'](mobile104)
    if mobile104 and platform == 'android':
        if files[sdk['ANDROID_READER']] != sdk['READER_INPUT']:
            raise ValueError('Unknown Android PDF SDK')
        files[sdk['ANDROID_READER']] = sdk['READER_RELEASE']
    android = platform == 'android'
    assets = 'assets/' if android else 'Frameworks/App.framework/'
    prefix = assets + 'flutter_assets/packages/pdf_rebuild_flutter/'
    native = 'lib/arm64-v8a/' if android else 'Frameworks/'
    source = 'platform/android/arm64-v8a/' if android else 'platform/ios-device/'
    pinned = {prefix + name: digest for name, digest in files.items()
              if name.startswith(('assets/product/', 'assets/licenses/', 'assets/fonts/'))}
    if mobile104 and not android:
        from ios_pdf import relative
    for lib in (['libpdfium.so', 'libkspfreetext.so'] if android else
                ['libpdfium.dylib', 'libksp_product.dylib']):
        pinned[native + (relative(lib) if mobile104 and not android else lib)] = files[source + lib]
    return dict(pdfFiles=pinned, allowedHostIdentifiers=[], bundledArtifacts={},
                pdfMetadata={assets + 'flutter_assets/' + name for name in
                             ['AssetManifest.bin', 'AssetManifest.json', 'NOTICES.Z',
                              'NOTICES.Z!/expanded', 'FontManifest.json']} |
                            ({'lib/arm64-v8a/libapp.so'} if android else
                             {'Frameworks/App.framework/App'}))


def require_android_registrant(archive):
    # Flutter loads this class reflectively. Direct Gradle builds can omit
    # the generated Java source while still including libdartjni.so.
    missing = {b'Lio/flutter/plugins/GeneratedPluginRegistrant;',
               b'Lcom/github/dart_lang/jni/JniPlugin;'}
    for name in archive.namelist():
        if re.fullmatch(r'(?:base/dex/)?classes[0-9]*[.]dex', name):
            data = archive.read(name)
            missing = {entry for entry in missing if entry not in data}
    if missing:
        raise SystemExit('Missing Flutter Android plugin registration: ' +
                         ', '.join(sorted(entry.decode() for entry in missing)))
    print('Flutter registrant and JNI descriptors: PASS')


def mobile104_profile(platform, path):
    root = Path(__file__).resolve().parents[2]
    info = json.loads((root / 'config/release/mobile-1.0.4-plugins.json').read_text())['pptx']
    if info['version'] != '0.9.8' or not re.fullmatch('[a-f0-9]{64}', info['sha256']):
        raise ValueError('Invalid Slides pin')
    profile = pdf_profile(platform, mobile104=True)
    prefix = {'ios': {'.ipa': 'Payload/Runner.app/'}, 'android': {'.aab': 'base/'}}[platform].get(path.suffix, '')
    assets = 'assets/' if platform == 'android' else 'Frameworks/App.framework/'
    slides = prefix + assets + 'flutter_assets/assets/bundled/slides-0.9.8.mcpb'
    profile.update(pdfFiles={prefix + k: v for k, v in profile['pdfFiles'].items()},
                   pdfMetadata={prefix + k for k in profile['pdfMetadata']},
                   sdkRoot=(root.parent / 'pdf-product/sdk').resolve(),
                   allowedHostIdentifiers=['io.openmuse/genoffice-pptx'],
                   allowedLiteralsInPinnedArtifacts=['aiOfficeTabs'],
                   bundledArtifacts={slides: info['sha256']}, exactPaths=True)
    if platform == 'android':
        profile['requireRegistrant'] = True
    if platform == 'ios':
        from ios_pdf import relative
        profile['signedPdf'] = {
            prefix + 'Frameworks/' + relative(lib): profile['sdkRoot'] / 'platform/ios-device' / lib
            for lib in ('libpdfium.dylib', 'libksp_product.dylib')}
        profile['resources'] = {
            prefix + '_CodeSignature/CodeResources': prefix,
            prefix + assets + '_CodeSignature/CodeResources': prefix + assets}
    return profile


def matches_signed_sdk(data, source, digest, framework_files=None):
    # Compare only scratch copies. The store job independently verifies the
    # original app signature, distribution identity and provisioning profile.
    original = source.read_bytes()
    if hashlib.sha256(original).hexdigest() != digest:
        return False
    with tempfile.TemporaryDirectory() as directory:
        copies = [Path(directory) / name for name in ('signed', 'input')]
        for file, payload in zip(copies, (data, original)):
            file.write_bytes(payload)
        from ios_pdf import LIBS, relative, rebase
        if source.name not in LIBS or not framework_files:
            return False
        # A signed framework must be checked with its sealed plist and resource index.
        image = Path(directory) / relative(source.name)
        framework = image.parent
        (framework / '_CodeSignature').mkdir(parents=True)
        image.write_bytes(data)
        image.chmod(0o755)
        for key in ('Info.plist', '_CodeSignature/CodeResources'):
            (framework / key).write_bytes(framework_files[key])
        subprocess.run(['/usr/bin/codesign', '--verify', '--strict', framework], check=True)
        rebase(copies[1], source.name)
        for file in copies:
            subprocess.run(['/usr/bin/codesign', '--remove-signature', file], check=True)
            subprocess.run(['/usr/bin/codesign', '-s', '-', '--identifier',
                            'mobile-sdk.' + source.name, file], check=True)
        return copies[0].read_bytes() == copies[1].read_bytes()


def resource_identifiers(data, profile, prefix):
    # Ignore only known resource keys in Apple's signed resource index.
    resources = plistlib.loads(data)
    for group in ('files', 'files2'):
        files = resources.get(group, {})
        for key in list(files):
            if prefix + key in profile['pdfFiles']:
                # Keep the value in scope for content inspection.
                files['pinned-' + hashlib.sha256(key.encode()).hexdigest()] = files.pop(key)
    return forbidden_matches(plistlib.dumps(resources), profile)


def artifact_match(name, suffix, profile):
    return name == suffix or (not profile.get('exactPaths') and name.endswith('/' + suffix))


def check_packages(path, profile):
    packages = json.loads(path.read_text())['packages']
    if profile and 'sdkRoot' in profile:
        root = profile['sdkRoot']
        # The two path dependencies are covered by the SDK manifest. The
        # hosted engine is resolved by pub with the enforced mobile lock.
        cache = Path(os.environ.get('PUB_CACHE', Path.home() / '.pub-cache'))
        engine = 'pdfrx_engine-0.4.7'
        checksum = cache / 'hosted-hashes/pub.dev' / (engine + '.sha256')
        if checksum.read_text().strip() != '4399846809a75aed03881d8b8a19e5e70addd4b46b22fd94a0effd8859258f07':
            raise ValueError('Unverified PDF engine pin')
        roots = {'pdf_rebuild_flutter': root,
                 'pdfium_dart': root / 'third_party/pdfium_dart',
                 'pdfrx': root / 'third_party/pdfrx',
                 'pdfrx_engine': cache.resolve() / 'hosted/pub.dev' / engine}
        for name, expected in roots.items():
            sdk = [p for p in packages if p['name'] == name]
            if len(sdk) != 1:
                raise ValueError('Missing or duplicate PDF SDK package: ' + name)
            uri = urlparse(urljoin(path.resolve().as_uri(), sdk[0]['rootUri']))
            if (uri.scheme != 'file' or uri.netloc or uri.query or uri.fragment or
                    Path(unquote(uri.path)).resolve() != expected or not expected.is_dir() or
                    sdk[0].get('packageUri', 'lib/') != 'lib/'):
                raise ValueError('Unverified PDF package root: ' + name)
            packages.remove(sdk[0])
    return sorted(p['name'] for p in packages if p['name'] in FORBIDDEN_PACKAGES or FORBIDDEN.search(p['name']))


def invalid_name(name, profile):
    if profile and 'pdfFiles' in profile:
        if name.endswith(('.dart', '.dill', '.rs', '.cpp', '.h', '.map', 'kernel_blob.bin')):
            return True
        if name in profile['pdfFiles']:
            return False
    return bool(forbidden_matches(name.encode(), profile))


def forbidden_matches(data, profile=None, approved_bundle=False):
    normalized = data.replace(b'\x00', b'')
    if profile:
        for identifier in profile['allowedHostIdentifiers']:
            normalized = normalized.replace(identifier.encode('ascii'), b'')
        if approved_bundle:
            for literal in profile['allowedLiteralsInPinnedArtifacts']:
                normalized = normalized.replace(literal.encode('ascii'), b'')
    return sorted({m.group().decode('ascii').lower() for m in CONTENT.finditer(normalized)
                   if not (approved_bundle and m.group().lower() == b'genoffice')})


def inspect_payload(name, data, depth=0, budget=None, profile=None, approved_bundle=False):
    budget = budget if budget is not None else [MAX_EXPANDED]
    budget[0] -= len(data)
    if budget[0] < 0 or depth > 5:
        raise ValueError('Payload inspection budget exceeded: ' + name)
    bad = []
    if BUILD_PATH.search(data) or (b'\0' in data and BUILD_PATH.search(data.replace(b'\0', b''))):
        bad.append(name + ': local build path')
    if profile:
        for suffix, digest in profile['bundledArtifacts'].items():
            if artifact_match(name, suffix, profile):
                if hashlib.sha256(data).hexdigest() != digest:
                    return [name + ': reviewed bundled artifact SHA-256 mismatch']
                approved_bundle = True
    # UTF-16 strings appear in Android XML/DEX resources and native metadata.
    if profile and 'pdfFiles' in profile:
        digest = profile['pdfFiles'].get(name)
        if digest:
            if hashlib.sha256(data).hexdigest() != digest:
                source = profile.get('signedPdf', {}).get(name)
                if source is None or not matches_signed_sdk(
                        data, source, digest, profile.get('frameworkFiles', {}).get(name)):
                    return [name + ': PDF product SHA-256 mismatch']
            return bad
        if invalid_name(name, profile):
            bad.append(name)
    matches = forbidden_matches(data, profile, approved_bundle)
    if profile and name in profile.get('resources', {}):
        matches = resource_identifiers(data, profile, profile['resources'][name])
    if profile and name in profile.get('pdfMetadata', ()):
        # Flutter includes package identifiers in AOT, manifests and notices.
        matches = [m for m in matches if m not in {'pdf_rebuild', 'pdfrx', 'pdfium', 'kspfreetext'}]
        if b'pdfium_flutter' in data.replace(b'\x00', b'').lower():
            matches.append('pdfium_flutter')
    if matches:
        bad.append(name + ': ' + ', '.join(matches))
    if data.startswith(b'PK\x03\x04'):
        with zipfile.ZipFile(io.BytesIO(data)) as nested:
            for item in nested.infolist():
                if item.is_dir():
                    continue
                if item.file_size > budget[0]:
                    raise ValueError('Nested payload too large: ' + name)
                child = name + '!/' + item.filename
                if forbidden_matches(item.filename.encode(), profile, approved_bundle):
                    bad.append(child)
                bad.extend(inspect_payload(child, nested.read(item), depth + 1, budget, profile, approved_bundle))
    elif data.startswith(b'\x1f\x8b') or name.endswith('NOTICES.Z'):
        # Limit decompression before allocating an unbounded notices payload.
        inflater = zlib.decompressobj(16 + zlib.MAX_WBITS if data.startswith(b'\x1f\x8b') else zlib.MAX_WBITS)
        expanded = inflater.decompress(data, max(1, budget[0] + 1))
        if not inflater.eof:
            raise ValueError('Compressed payload incomplete or too large: ' + name)
        bad.extend(inspect_payload(name + '!/expanded', expanded, depth + 1, budget, profile, approved_bundle))
    return bad


def collect_framework_metadata(profile, read):
    if not profile or not profile.get('signedPdf'):
        return
    profile['frameworkFiles'] = {
        name: {key: read(str(Path(name).parent / key))
               for key in ('Info.plist', '_CodeSignature/CodeResources')}
        for name in profile['signedPdf']
    }


def verify(path, profile=None):
    artifact_names = None
    if path.name == 'package_config.json':
        bad = check_packages(path, profile)
    elif path.is_dir():
        collect_framework_metadata(profile, lambda name: (path / name).read_bytes())
        artifact_names = [str(p.relative_to(path)) for p in path.rglob('*') if p.is_file()]
        bad = [str(p.relative_to(path)) for p in path.rglob('*') if p.is_file() and invalid_name(str(p.relative_to(path)), profile)]
        for file in path.rglob('*'):
            if file.is_file():
                bad.extend(inspect_payload(str(file.relative_to(path)), file.read_bytes(), profile=profile))
        executable = path / 'Runner'
        if executable.exists():
            symbols = subprocess.check_output(['nm', '-gU', str(executable)], text=True)
            bad.extend(line for line in symbols.splitlines() if forbidden_matches(line.encode(), profile))
    else:
        with zipfile.ZipFile(path) as archive:
            collect_framework_metadata(profile, archive.read)
            artifact_names = archive.namelist()
            bad = []
            for item in archive.infolist():
                # Xcode emits explicit directories in an IPA. Only empty, real
                # parent entries of digest-pinned files are part of that pin.
                pinned_parent = (
                    path.suffix == '.ipa' and item.is_dir() and item.file_size == 0
                    and stat.S_ISDIR(item.external_attr >> 16)
                    and any(name.startswith(item.filename)
                            for name in (profile or {}).get('pdfFiles', {})))
                if not pinned_parent and invalid_name(item.filename, profile):
                    bad.append(item.filename)
                if not item.is_dir():
                    bad.extend(inspect_payload(item.filename, archive.read(item), profile=profile))
            if (profile or {}).get('requireRegistrant'):
                require_android_registrant(archive)
            manifests = [name for name in archive.namelist()
                         if name == 'AndroidManifest.xml' or name.endswith('/manifest/AndroidManifest.xml')]
            if path.suffix in {'.apk', '.aab'} and not manifests:
                raise SystemExit('Android artifact is missing its compiled manifest')
            for name in manifests:
                manifest = archive.read(name)
                # APK AXML string pools use UTF-8/UTF-16; AAB protobuf XML
                # stores UTF-8 strings. Inspect the actual merged artifact,
                # not only the app's source manifest before library merging.
                restricted = sorted(permission for permission in FORBIDDEN_PERMISSIONS
                                    if any(permission.encode(encoding) in manifest
                                           for encoding in ('utf-8', 'utf-16le')))
                if restricted:
                    raise SystemExit('Unexpected sensitive permissions in mobile release:\n' + '\n'.join(restricted))
            if manifests:
                print('Android merged sensitive-permission scope: PASS')
            native_count = 0
            for name in archive.namelist():
                if not (name.startswith(('lib/arm64-v8a/', 'base/lib/arm64-v8a/')) and name.endswith('.so')):
                    continue
                binary = archive.read(name)
                if binary[:6] != b'\x7fELF\x02\x01':
                    raise SystemExit('Expected an ELF64 little-endian native library: ' + name)
                offset = struct.unpack_from('<Q', binary, 32)[0]
                entry, count = struct.unpack_from('<HH', binary, 54)
                alignments = [struct.unpack_from('<Q', binary, offset + i * entry + 48)[0]
                              for i in range(count)
                              if struct.unpack_from('<I', binary, offset + i * entry)[0] == 1]
                if not alignments or min(alignments) < 16384:
                    raise SystemExit('Native PT_LOAD alignment is below 16 KiB: ' + name)
                native_count += 1
            print(f'Android ELF load-segment alignment: PASS ({native_count} arm64 libraries)')
    if profile and artifact_names is not None:
        for name in profile.get('pdfFiles', {}):
            if artifact_names.count(name) != 1:
                bad.append('Missing or duplicate PDF product file: ' + name)
        for suffix in profile['bundledArtifacts']:
            if sum(artifact_match(name, suffix, profile) for name in artifact_names) != 1:
                bad.append('Missing or duplicate reviewed bundled artifact: ' + suffix)
    if bad:
        raise SystemExit('Excluded implementations or identifiers in mobile release:\n' + '\n'.join(bad))
    print(f'Mobile dependency and payload closure: PASS ({path})')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('artifact', type=Path)
    composition = parser.add_mutually_exclusive_group()
    composition.add_argument('--pdf-product', choices=['android', 'ios'])
    composition.add_argument('--profile', choices=['mobile-1.0.3'])
    composition.add_argument('--mobile-104', choices=['android', 'ios'])
    args = parser.parse_args()
    if args.mobile_104:
        profile = mobile104_profile(args.mobile_104, args.artifact)
    else:
        profile = pdf_profile(args.pdf_product) if args.pdf_product else load_profile(args.profile)
    verify(args.artifact, profile)

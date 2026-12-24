"""Stage the verified PDF SDK for App Store builds without modifying its checkout."""
import json
from pathlib import Path
import plistlib
import runpy
import shutil
import subprocess
from urllib.parse import urljoin, urlparse, unquote

LIBS = {'libpdfium.dylib': 'DocumentPDF', 'libksp_product.dylib': 'KSPProduct'}


def relative(lib):
    name = LIBS[lib]
    return f'{name}.framework/{name}'


def stage_loaders(config, doc, staging):
    sdk = runpy.run_path(str(Path(__file__).resolve().parents[1] / 'ci/prepare-pdf-product.py'))
    files = sdk['verify'](True)
    root = sdk['SDK'].resolve()
    target = (staging / 'ios-pdf').resolve()
    target.mkdir()
    for rel in files:
        dest = target / rel
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(root / rel, dest)
    for rel, lib in [('lib/pdf_edit_backend_factory_io.dart', 'libksp_product.dylib'),
                     ('lib/pdf_page_operations_factory_io.dart', 'libksp_product.dylib'),
                     ('third_party/pdfium_dart/lib/src/pdfium_loader.dart', 'libpdfium.dylib')]:
        path = target / rel
        body = path.read_text()
        old = '/Frameworks/' + lib
        if body.count(old) != 1:
            raise ValueError('Unexpected iOS loader in ' + rel)
        path.write_text(body.replace(old, '/Frameworks/' + relative(lib)))
    for name, rel in [('pdf_rebuild_flutter', '.'), ('pdfium_dart', 'third_party/pdfium_dart')]:
        package, = [p for p in doc['packages'] if p['name'] == name]
        uri = urlparse(urljoin(config.resolve().as_uri(), package['rootUri']))
        if uri.scheme != 'file' or Path(unquote(uri.path)).resolve() != root / rel:
            raise ValueError('Unexpected package source for ' + name)
        package['rootUri'] = (target / rel).as_uri() + '/'


def rebase(image, lib):
    args = ['xcrun', 'install_name_tool', '-id', '@rpath/' + relative(lib)]
    if lib == 'libksp_product.dylib':
        args.extend(['-change', '@loader_path/libpdfium.dylib',
                     '@rpath/' + relative('libpdfium.dylib')])
    subprocess.run([*args, image], check=True)


def wrap(libs, env):
    for lib, name in LIBS.items():
        source = libs / lib
        if source.is_symlink() or not source.is_file():
            raise ValueError('Missing regular PDF library ' + lib)
        image = libs / relative(lib)
        image.parent.mkdir()
        source.rename(image)
        rebase(image, lib)
        info = dict(CFBundleExecutable=name, CFBundleName=name,
                    CFBundleIdentifier='com.openmuseai.mobile.' + name,
                    CFBundlePackageType='FMWK', CFBundleShortVersionString='1.0',
                    CFBundleVersion='1', CFBundleInfoDictionaryVersion='6.0',
                    CFBundleSupportedPlatforms=['iPhoneOS'], MinimumOSVersion='13.0',
                    DTPlatformName='iphoneos', DTSDKName=env['SDK_NAME'])
        (image.parent / 'Info.plist').write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))


if __name__ == '__main__':
    import sys
    config = Path('.dart_tool/package_config.json')
    doc = json.loads(config.read_bytes())
    stage_loaders(config, doc, Path(sys.argv[1]))
    config.write_text(json.dumps(doc))

"""Remove build-only iOS metadata from a staged Runner before final signing."""
import os
from pathlib import Path
import plistlib
import shutil
import subprocess


def symbols(image):
    return sorted(subprocess.check_output(['xcrun', 'nm', '-gUj', image]).splitlines())


def remove_debug_records(image):
    # Preserve native FFI exports, including symbols looked up by name at runtime.
    if not image.is_file() or image.is_symlink():
        raise ValueError('Expected a regular embedded executable')
    records = subprocess.check_output(['xcrun', 'nm', '-ap', image])
    if b' OSO ' not in records:
        return False
    before = symbols(image)
    subprocess.run(['xcrun', 'strip', '-S', image], check=True)
    if symbols(image) != before:
        raise ValueError('Native exports changed during symbol stripping')
    return True


def prepare_douyin_resources(app):
    # The SDK ships a Core Data model with an executable key but no executable.
    # Only correct the staged copy of this specific resource-only bundle.
    bundle = app / 'DYOpenCore.bundle'
    path = bundle / 'Info.plist'
    if bundle.is_symlink() or path.is_symlink():
        raise ValueError('Unexpected linked Douyin resources')
    if not bundle.exists():
        return
    data = path.read_bytes()
    info = plistlib.loads(data)
    if (info.get('CFBundlePackageType') == 'BNDL'
            and info.get('CFBundleIdentifier') == 'org.cocoapods.DYOpenCore'
            and info.get('CFBundleExecutable') == 'DYOpenCore'
            and not (bundle / 'DYOpenCore').exists()):
        del info['CFBundleExecutable']
        fmt = plistlib.FMT_BINARY if data.startswith(b'bplist') else plistlib.FMT_XML
        path.write_bytes(plistlib.dumps(info, fmt=fmt, sort_keys=False))


def align_sherpa_minimum(framework, app_minimum):
    # The device library is rebuilt separately from the vendor resource plist.
    path = framework / 'Info.plist'
    image = framework / 'SherpaOnnxC'
    if path.is_symlink() or image.is_symlink():
        raise ValueError('Unexpected linked speech framework metadata')
    build = subprocess.check_output(['xcrun', 'vtool', '-show-build', image], text=True)
    versions = {line.split()[1] for line in build.splitlines()
                if line.strip().startswith('minos ')}
    if len(versions) != 1:
        raise ValueError('Cannot determine the SherpaOnnxC deployment target')
    minimum = versions.pop()
    if tuple(map(int, minimum.split('.'))) > tuple(map(int, app_minimum.split('.'))):
        raise ValueError('SherpaOnnxC requires a newer iOS than the app')
    info = plistlib.loads(path.read_bytes())
    if info.get('MinimumOSVersion') == minimum:
        return False
    info['MinimumOSVersion'] = minimum
    path.write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY, sort_keys=False))
    return True


def prepare(env):
    if (env.get('CONFIGURATION') != 'Release' or env.get('PLATFORM_NAME') != 'iphoneos'
            or env.get('FLUTTER_BUILD_NAME') != '1.0.4'):
        return
    root = Path(env['TARGET_BUILD_DIR']).resolve()
    app = root / env['WRAPPER_NAME']
    libs = app / 'Frameworks'
    if (app.parent != root or app.suffix != '.app' or libs.resolve() != libs
            or not (libs / 'Flutter.framework').is_dir()):
        raise ValueError('Expected an embedded Flutter device application')
    signer = env.get('EXPANDED_CODE_SIGN_IDENTITY')
    sign = env.get('CODE_SIGNING_ALLOWED') != 'NO'
    if sign and not signer:
        raise ValueError('Missing framework signing identity')
    wrapped = set()
    if (libs / 'libpdfium.dylib').exists():
        config = Path(env['SRCROOT']).parent / '.dart_tool/package_config.json'
        if '/ios-pdf/' not in config.read_text():
            raise ValueError('Use the iOS release wrapper to stage the PDF loaders')
        from ios_pdf import wrap, LIBS
        wrap(libs, env)
        wrapped = set(LIBS.values())
    frameworks = sorted(libs.glob('*.framework'))
    if any(f.is_symlink() or not f.is_dir() for f in frameworks):
        raise ValueError('Unexpected linked framework')
    runner = app / env['EXECUTABLE_NAME']
    if runner.parent != app:
        raise ValueError('Invalid application executable')
    prepare_douyin_resources(app)
    for framework in frameworks:
        changed = framework.stem in wrapped
        if framework.name == 'SherpaOnnxC.framework':
            changed = align_sherpa_minimum(framework, env['IPHONEOS_DEPLOYMENT_TARGET'])
        if framework.name == 'Flutter.framework':
            for name in ('Headers', 'Modules'):
                folder = framework / name
                if folder.is_symlink():
                    raise ValueError('Unexpected linked SDK metadata')
                if folder.is_dir():
                    shutil.rmtree(folder)
                    changed = True
        changed |= remove_debug_records(framework / framework.stem)
        if sign and changed:
            subprocess.run(['codesign', '--force', '--sign', signer,
                            '--timestamp=none', framework], check=True)
            subprocess.run(['codesign', '--verify', '--strict', framework], check=True)
    # Xcode signs the enclosing application after this final embed phase.
    remove_debug_records(runner)


if __name__ == '__main__':
    prepare(os.environ)

"""Keep the generated registrant address portable in Flutter AOT images."""
import contextlib
import argparse
import fcntl
import hashlib
import shutil
from urllib.parse import urljoin, urlparse
from functools import partial
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

from document_core import stage_flutter_core

PACKAGE = 'openmuse_generated'


@contextlib.contextmanager
def portable_registrant(config, prepare=None):
    # Flutter uses package: for libraries covered by the package config,
    # otherwise it retains a file: URL in the VM entry point.
    with config.open('r+b') as file:
        fcntl.flock(file, fcntl.LOCK_EX | fcntl.LOCK_NB)
        original = file.read()
        doc = json.loads(original)
        if doc['configVersion'] != 2 or any(p['name'] == PACKAGE for p in doc['packages']):
            raise ValueError('Unsupported or conflicting Flutter package configuration')
        doc['packages'].append(dict(name=PACKAGE, rootUri='flutter_build/',
                                    packageUri='', languageVersion='3.9'))
        if prepare is not None:
            prepare(doc)
        staged = json.dumps(doc, indent=2).encode()
        file.seek(0)
        file.write(staged)
        file.truncate()
        file.flush()
        try:
            yield
        finally:
            if config.read_bytes() != staged:
                raise RuntimeError('Flutter package configuration changed during compilation')
            file.seek(0)
            file.write(original)
            file.truncate()


@contextlib.contextmanager
def release_assets(pubspec, version):
    # Keep ordinary source checkouts usable with the in-tree legacy bundle.
    if version != '1.0.4':
        yield []
        return
    old = b'    - assets/bundled/slides-0.9.7.mcpb'
    new = b'    - assets/bundled/slides-0.9.8.mcpb'
    if pubspec.is_symlink():
        raise ValueError('Linked app manifest')
    with pubspec.open('r+b') as file:
        fcntl.flock(file, fcntl.LOCK_EX | fcntl.LOCK_NB)
        original = file.read()
        if original.splitlines().count(old) != 1 or new in original:
            raise ValueError('Unexpected Slides asset declarations')
        staged = original.replace(old, new)
        try:
            file.seek(0)
            file.write(staged)
            file.flush()
            yield ['--dart-define=OPENMUSE_SLIDES_098=true']
        finally:
            if pubspec.read_bytes() != staged:
                raise RuntimeError('App manifest changed during compilation')
            file.seek(0)
            file.write(original)
            file.truncate()


def stage_highlighter(config, doc, staging):
    """Remove the missing upstream map reference from a private build copy."""
    package, = [p for p in doc['packages'] if p['name'] == 'duskmoon_highlight']
    uri = urlparse(urljoin(config.resolve().as_uri(), package['rootUri']))
    if uri.scheme != 'file' or uri.netloc:
        raise ValueError('Expected local highlighter')
    src = Path(uri.path)
    relative = Path('assets/tree-sitter/web-tree-sitter.js')
    data = (src / relative).read_bytes()
    marker = b'//# sourceMappingURL=web-tree-sitter.js.map'
    if (hashlib.sha256(data).hexdigest() != '7c49e3c1d87e24e0bb4c2def909d17154dfde281f5f8280225450090bb4b8110'
            or not data.rstrip().endswith(marker) or (src / relative.with_suffix('.js.map')).exists()):
        raise ValueError('Recheck duskmoon_highlight tree-sitter asset')
    dest = staging / 'duskmoon_highlight'
    shutil.copytree(src, dest, ignore=shutil.ignore_patterns('.dart_tool', 'build'))
    (dest / relative).write_bytes(data.replace(marker, b''))
    package['rootUri'] = dest.resolve().as_uri() + '/'


def prepare_android_reader():
    tool = os.environ.get('OPENMUSE_LLVM_STRIP') or shutil.which('llvm-strip')
    if not tool and os.environ.get('ANDROID_NDK_HOME'):
        tool, = Path(os.environ['ANDROID_NDK_HOME']).glob('toolchains/llvm/prebuilt/*/bin/llvm-strip')
    if not tool:
        raise ValueError('Set OPENMUSE_LLVM_STRIP to the NDK 28.2.13676358 llvm-strip executable')
    script = Path(__file__).resolve().parents[1] / 'ci/prepare-pdf-product.py'
    subprocess.run([sys.executable, script, '--mobile-104', '--llvm-strip', tool], check=True)


def main(args):
    if not args or args[0] not in ('apk', 'appbundle', 'ipa', 'ios') or '--release' not in args:
        raise ValueError('Expected a mobile release build')
    config = Path('.dart_tool/package_config.json')
    platform = 'android' if args[0] in ('apk', 'appbundle') else 'ios'
    source = os.environ.get('OPENMUSE_DOCUMENT_CORE_DIR')
    pin = os.environ.get('OPENMUSE_DOCUMENT_CORE_SHA256')
    parser = argparse.ArgumentParser(allow_abbrev=False)
    parser.add_argument('--build-name', required=True)
    options, _ = parser.parse_known_args(args)
    if options.build_name == '1.0.3' and not source and not pin:
        subprocess.run(['flutter', 'build', *args], check=True)
        return
    if not source or not pin:
        raise ValueError('Missing DocumentCore binary directory or manifest pin')
    with tempfile.TemporaryDirectory(dir=config.parent) as directory:
        prepare = partial(stage_flutter_core, config, staging=Path(directory),
                          platform=platform, source=Path(source), pin=pin)
        def stage(doc):
            prepare(doc)
            if options.build_name == '1.0.4':
                stage_highlighter(config, doc, Path(directory))
                if platform == 'android':
                    prepare_android_reader()
                elif platform == 'ios':
                    from ios_pdf import stage_loaders
                    stage_loaders(config, doc, Path(directory))

        with portable_registrant(config, stage):
            with release_assets(Path('pubspec.yaml'), options.build_name) as flags:
                subprocess.run(['flutter', 'build', *args, *flags, '--no-pub'], check=True)


if __name__ == '__main__':
    main(sys.argv[1:])

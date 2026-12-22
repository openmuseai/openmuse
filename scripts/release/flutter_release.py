"""Keep the generated registrant address portable in Flutter AOT images."""
import contextlib
import argparse
import fcntl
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
        with portable_registrant(config, prepare):
            with release_assets(Path('pubspec.yaml'), options.build_name) as flags:
                subprocess.run(['flutter', 'build', *args, *flags, '--no-pub'], check=True)


if __name__ == '__main__':
    main(sys.argv[1:])

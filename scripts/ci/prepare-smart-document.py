#!/usr/bin/env python3
"""Materialize the pinned private SmartDoc packages in the Flutter workspace."""
import argparse
import json
from pathlib import Path
import re
import shutil
import subprocess
import tarfile
import tempfile

ROOT = Path(__file__).resolve().parents[2]
COMPONENT_CACHE = ROOT / '.private-components'
PACKAGE_DIRS = (
    Path('plugins/smart-document'),
    Path('distribution/openmuse_smart_document_plugins'),
)


def stage(source):
    pin = json.loads((ROOT / 'config/smart-document-source.json').read_text())['commit']
    if not re.fullmatch(r'[0-9a-f]{40}', pin):
        raise ValueError('SmartDoc source must be pinned to a full Git commit.')
    if not (source / '.git').exists():
        raise ValueError(f'Clone the private smartDocument Git repository at {source}.')
    COMPONENT_CACHE.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=COMPONENT_CACHE) as temporary:
        directory = Path(temporary)
        archive = directory / 'sources.tar'
        with archive.open('wb') as output:
            subprocess.run(['git', '-C', str(source), 'archive', pin,
                            *(p.as_posix() for p in PACKAGE_DIRS)], stdout=output, check=True)
        with tarfile.open(archive) as sources:
            sources.extractall(directory, filter='data')

        for package in PACKAGE_DIRS:
            incoming = directory / package
            target = ROOT / package
            if not target.exists():
                continue
            for path in incoming.rglob('*'):
                if path.is_file():
                    current = target / path.relative_to(incoming)
                    if not current.is_file() or current.read_bytes() != path.read_bytes():
                        raise ValueError(f'{target} differs from pin {pin}. Move it aside and retry.')

        for package in PACKAGE_DIRS:
            target = ROOT / package
            if not target.exists():
                shutil.move(directory / package, target)
    print(f'Staged SmartDoc packages at {pin}.')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    cached = COMPONENT_CACHE / 'smartDocument'
    local = ROOT.parent / 'componets/smartDocument'
    parser.add_argument('--source', type=Path, default=cached if cached.exists() else local)
    try:
        stage(parser.parse_args().source)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, f'{error}\n')

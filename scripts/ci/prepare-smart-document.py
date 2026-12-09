#!/usr/bin/env python3
"""Materialize the pinned private SmartDoc packages in the Flutter workspace."""
import argparse
import json
from pathlib import Path, PurePosixPath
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


def unpack_sources(archive, directory):
    """Extract plain Git source files on every supported Python version."""
    members = archive.getmembers()
    if len(members) > 5000 or sum(member.size for member in members) > 64 * 1024 * 1024:
        raise ValueError('SmartDoc source archive exceeds the source budget.')
    seen = set()
    for member in members:
        name = PurePosixPath(member.name)
        if (name.is_absolute() or not name.parts or '..' in name.parts or
                '\\' in member.name or ':' in member.name or
                not (member.isdir() or member.isfile()) or name in seen):
            raise ValueError('Unsafe SmartDoc source archive entry.')
        seen.add(name)
    # Links, devices and traversal were rejected before writing any content.
    for member in members:
        target = directory.joinpath(*PurePosixPath(member.name).parts)
        if member.isdir():
            target.mkdir(parents=True, exist_ok=True)
        else:
            target.parent.mkdir(parents=True, exist_ok=True)
            with archive.extractfile(member) as source, target.open('xb') as output:
                shutil.copyfileobj(source, output)
            target.chmod(0o755 if member.mode & 0o111 else 0o644)


def stage(source, fetch=False):
    identity = json.loads((ROOT / 'config/smart-document-source.json').read_text())
    if identity['repository'] != 'openmuseai/smartDocument':
        raise ValueError('Unrecognized private SmartDoc source repository.')
    pin = identity['commit']
    if not re.fullmatch(r'[0-9a-f]{40}', pin):
        raise ValueError('SmartDoc source must be pinned to a full Git commit.')
    if not (source / '.git').exists():
        if not fetch or source != COMPONENT_CACHE / 'smartDocument':
            raise ValueError(f'Clone the private smartDocument Git repository at {source}, or use --fetch.')
        if source.exists():
            raise ValueError(f'Refusing to initialize an existing source directory: {source}')
        source.mkdir(parents=True)
        subprocess.run(['git', 'init', '--quiet', str(source)], check=True)
    # This explicitly selected private checkout can be bind-mounted into a
    # builder with a different uid. Trust only this path for these commands;
    # never change global Git configuration or trust every mounted repository.
    git = ['git', '-c', 'safe.directory=' + str(source.resolve()), '-C', str(source)]
    available = subprocess.run(
        [*git, 'cat-file', '-e', pin + '^{commit}'],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    ).returncode == 0
    if not available:
        if not fetch or source != COMPONENT_CACHE / 'smartDocument':
            raise ValueError(f'SmartDoc source {source} does not contain the pinned commit {pin}.')
        subprocess.run(
            [*git, 'fetch', '--no-tags', '--depth=1',
             'https://github.com/' + identity['repository'] + '.git', pin],
            check=True,
        )
    COMPONENT_CACHE.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=COMPONENT_CACHE) as temporary:
        directory = Path(temporary)
        archive = directory / 'sources.tar'
        with archive.open('wb') as output:
            subprocess.run([*git, 'archive', pin,
                            *(p.as_posix() for p in PACKAGE_DIRS)], stdout=output, check=True)
        with tarfile.open(archive) as sources:
            unpack_sources(sources, directory)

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
    parser.add_argument('--source', type=Path, default=cached if cached.exists() or not local.exists() else local)
    parser.add_argument('--fetch', action='store_true',
                        help='Fetch the immutable private source into the local cache using Git authentication.')
    try:
        args = parser.parse_args()
        stage(args.source, fetch=args.fetch)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, f'{error}\n')

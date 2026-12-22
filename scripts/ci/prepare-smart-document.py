#!/usr/bin/env python3
"""Materialize the pinned private SmartDoc packages in the Flutter workspace."""
import argparse
import json
import os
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


def is_link(path):
    return path.is_symlink() or getattr(path, 'is_junction', lambda: False)()


def verify_existing(package, incoming, pin):
    """Preflight both packages before installing either one."""
    target = ROOT
    for part in package.parts:
        target = target / part
        if is_link(target):
            raise ValueError(f'Refusing linked SmartDoc destination: {target}')
    if not target.exists():
        return

    def mismatch():
        raise ValueError(f'{target} differs from pin {pin}. Move it aside and retry.')

    if not target.is_dir():
        mismatch()
    expected = {p.relative_to(incoming) for p in incoming.rglob('*') if p.is_file()}
    pending = [target]
    while pending:
        directory = pending.pop()
        for current in directory.iterdir():
            relative = current.relative_to(target)
            if is_link(current):
                mismatch()
            if current.is_dir():
                # Flutter writes these at package level. Never skip nested
                # source directories such as lib/build.
                if directory != target or current.name not in {'.dart_tool', 'build'}:
                    pending.append(current)
                continue
            if not current.is_file():
                mismatch()
            if relative not in expected:
                if directory == target and current.name == '.flutter-plugins-dependencies':
                    continue
                mismatch()
            source = incoming / relative
            if (current.stat().st_size != source.stat().st_size or
                    current.read_bytes() != source.read_bytes()):
                mismatch()
            expected.remove(relative)
    if expected:
        mismatch()


def protect_release_checkout(root, env):
    refs = [env.get(name, '') for name in ('GITHUB_REF_NAME', 'GITHUB_BASE_REF', 'GITHUB_HEAD_REF')]
    if (root / '.git').exists():
        refs.append(subprocess.check_output(['git', '-C', str(root), 'branch', '--show-current'],
                                            text=True).strip())
    if any(re.search(r'(?:release.*|^v?)1[.]0[.]4(?:$|[^0-9])', ref, re.I) for ref in refs):
        raise ValueError('Binary-only release checkout. Use a separate private compiler at the pinned commit.')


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
            verify_existing(package, directory / package, pin)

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
        protect_release_checkout(ROOT, os.environ)
        stage(args.source, fetch=args.fetch)
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, f'{error}\n')

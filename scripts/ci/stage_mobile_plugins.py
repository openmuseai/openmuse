"""Stage a reviewed Slides bundle and the local PDF SDK for Mobile 1.0.4."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]


def stage_slides(source, destination, digest):
    if source.is_symlink() or not source.is_file():
        raise ValueError('Expected a regular Slides package')
    if destination.resolve() != destination:
        raise ValueError('Linked Slides destination')
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=destination.parent) as temp:
        staged = Path(temp) / destination.name
        checksum = hashlib.sha256()
        with source.open('rb') as src, staged.open('xb') as out:
            for block in iter(lambda: src.read(1024 * 1024), b''):
                checksum.update(block)
                out.write(block)
        if checksum.hexdigest() != digest:
            raise ValueError('Slides checksum mismatch')
        staged.replace(destination)


def stage(bundle):
    manifest = json.loads((ROOT / 'config/release/mobile-1.0.4-plugins.json').read_text())
    mobile = ROOT / 'app/openmuse_mobile'
    pin = manifest['pptx']
    if not re.fullmatch(r'[0-9]+[.][0-9]+[.][0-9]+', pin['version']):
        raise ValueError('Invalid Slides version')
    asset = f"assets/bundled/slides-{pin['version']}.mcpb"
    host = (mobile / 'lib/host/bundled_mcp_packages.dart').read_text()
    if '    - assets/bundled/slides-0.9.7.mcpb' not in (mobile / 'pubspec.yaml').read_text().splitlines():
        raise ValueError('Missing Slides asset declaration')
    for value in (asset, pin['sha256'], 'io.openmuse/genoffice-pptx@' + pin['version']):
        if f"'{value}'" not in host:
            raise ValueError('Unexpected Slides host pin')
    subprocess.run([sys.executable, ROOT / 'scripts/ci/prepare-pdf-product.py', '--mobile-104'], check=True)
    stage_slides(bundle, mobile / asset, pin['sha256'])
    print(f"Verified Slides {pin['version']} and PDF {manifest['pdf']['version']}")


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('bundle', type=Path, help='Reviewed Slides MCPB')
    stage(parser.parse_args().bundle)

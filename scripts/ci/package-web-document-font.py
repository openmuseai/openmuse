"""Package the licensed document font separately from the startup UI subset."""
import hashlib
import json
import os
from pathlib import Path
from tempfile import NamedTemporaryFile
from urllib.request import urlopen

APP = Path(__file__).resolve().parents[2] / 'app' / 'openmuse_web'
FONT = 'NotoSansCJKsc-Regular.otf'


def package(app, source=None):
    assets = app / 'build/web/assets/assets/fonts'
    catalog = json.loads((app / 'assets/fonts/SOURCES.json').read_text())
    entry = catalog['OpenMuseWebHan-UI.otf']
    if entry['license'] != 'OFL-1.1' or not (assets / entry['licenseFile']).is_file():
        raise ValueError('Missing document font license')
    target = assets / FONT
    expected = entry['sourceSha256']
    if target.is_file() and hashlib.sha256(target.read_bytes()).hexdigest() == expected:
        return
    with (Path(source).open('rb') if source else urlopen(entry['source'], timeout=60)) as stream:
        data = stream.read(24 * 1024 * 1024)
    if hashlib.sha256(data).hexdigest() != expected:
        raise ValueError('Unexpected document font digest')
    with NamedTemporaryFile(dir=assets, delete=False) as tmp:
        tmp.write(data)
    path = Path(tmp.name)
    try:
        path.chmod(0o644)
        path.replace(target)
    finally:
        path.unlink(missing_ok=True)


if __name__ == '__main__':
    package(APP, os.environ.get('OPENMUSE_DOCUMENT_FONT'))

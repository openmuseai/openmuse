"""Build/check the local Web UI Han face; it is not an Office document font.

Run with fontTools installed, supplying the upstream Noto CJK Sans2.004 SC
Regular OTF when rebuilding. --check verifies current translated UI coverage.
"""
import argparse
import hashlib
import json
from pathlib import Path

from fontTools import subset
from fontTools.ttLib import TTFont

ROOT = Path(__file__).resolve().parents[2]
OUTPUT = ROOT / 'app/openmuse_web/assets/fonts/OpenMuseWebHan-UI.otf'


def required_characters():
    def strings(value):
        if isinstance(value, str):
            yield value
        elif isinstance(value, dict):
            for child in value.values():
                yield from strings(child)
        elif isinstance(value, list):
            for child in value:
                yield from strings(child)

    paths = list((ROOT / 'packages/openmuse_i18n/assets/messages').rglob('*.json'))
    paths.append(ROOT / 'packages/openmuse_i18n/assets/catalog.json')
    paths.extend((ROOT / 'packages/openmuse_runtime_config/assets/releases').glob('*.json'))
    text = ''.join(s for p in paths for s in strings(json.loads(p.read_text())))
    for directory in ['app/openmuse_web/lib', 'plugins/auth-gotrue/lib', 'packages/openmuse_remote_agent/lib', 'packages/muse_dsh_conversation_core/lib', 'packages/muse_dsh_conversation_flutter/lib']:
        text += ''.join(p.read_text() for p in (ROOT / directory).rglob('*.dart'))
    return {ord(c) for c in text if '\u3400' <= c <= '\u9fff' or '\u3000' <= c <= '\u303f' or '\uff00' <= c <= '\uffef'}


parser = argparse.ArgumentParser()
parser.add_argument('source', nargs='?')
parser.add_argument('--check', action='store_true')
args = parser.parse_args()
required = required_characters()
if not args.check:
    if not args.source:
        parser.error('Upstream font path is required for rebuilding')
    source = Path(args.source)
    font = TTFont(source)
    missing = required - set(font.getBestCmap())
    if missing:
        raise SystemExit(f'Upstream lacks {len(missing)} required UI characters')
    options = subset.Options()
    options.name_IDs = ['*']
    options.name_languages = ['*']
    sub = subset.Subsetter(options=options)
    sub.populate(unicodes=required | set(range(32, 127)) | {0x2026, 0x2014, 0x2013, 0x2018, 0x2019, 0x201c, 0x201d})
    sub.subset(font)
    names = {1: 'OpenMuse Web Han UI', 2: 'Regular', 4: 'OpenMuse Web Han UI Regular',
             6: 'OpenMuseWebHanUI-Regular', 16: 'OpenMuse Web Han UI', 17: 'Regular'}
    for record in font['name'].names:
        if record.nameID in names:
            record.string = names[record.nameID].encode(record.getEncoding())
    font.save(OUTPUT)
    provenance = OUTPUT.parent / 'SOURCES.json'
    entries = json.loads(provenance.read_text())
    entries[OUTPUT.name] = {
        'source': 'https://raw.githubusercontent.com/notofonts/noto-cjk/Sans2.004/Sans/OTF/SimplifiedChinese/NotoSansCJKsc-Regular.otf',
        'sourceSha256': hashlib.sha256(source.read_bytes()).hexdigest(),
        'sha256': hashlib.sha256(OUTPUT.read_bytes()).hexdigest(),
        'license': 'OFL-1.1', 'licenseFile': 'NotoSansCJKsc-OFL.txt',
        'recipe': 'scripts/ci/build-web-ui-font.py', 'requiredUiCharacters': len(required),
        'scope': 'Renamed derivative subset for bundled UI translations; arbitrary document text is not certified.',
    }
    provenance.write_text(json.dumps(entries, ensure_ascii=False, indent=2) + '\n')
font = TTFont(OUTPUT)
missing = required - set(font.getBestCmap())
if missing:
    raise SystemExit(f'Web UI font lacks {len(missing)} translated characters')
print(json.dumps({'passed': True, 'uiCharacters': len(required), 'fontBytes': OUTPUT.stat().st_size}))

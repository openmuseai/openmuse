#!/usr/bin/env python3
"""Validate preserved real-app suite results and fingerprint deliverable apps."""
import argparse
import base64
from collections import Counter
from datetime import datetime
import hashlib
import html
import json
from pathlib import Path
import plistlib
import subprocess
import zipfile
from zoneinfo import ZoneInfo

parser = argparse.ArgumentParser()
parser.add_argument('--evidence', type=Path, default=Path('target/pdf104'))
args = parser.parse_args()
repo = Path(__file__).resolve().parents[2]
root = args.evidence.resolve()
def read(path):
    return json.loads(path.read_text())
def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()
manifest = read(repo / 'plugins/pdf-component/assets/acceptance/manifest.json')
cases = {item['id']: item for item in manifest['cases']}
for sample in cases.values():
    path = repo / 'plugins/pdf-component/assets/acceptance' / sample['file']
    assert digest(path) == sample['sha256'], 'Fixture fingerprint changed'
desktop = read(root / 'e2e/desktop/application-result.json')
android_native = read(root / 'e2e/android/application-result.json')
web_native = read(root / 'e2e/web/application-result.json')
assert desktop['status'] == 'passed'
assert android_native['passed'] is True and not android_native['errors'] and android_native['tests']
assert web_native['result'] == 'true' and not web_native['failureDetails']
reports = {'Desktop/macOS': desktop, 'Mobile/Android physical': android_native['report'], 'Web/Chrome': web_native['data']}
ios_path = root / 'e2e/ios-simulator/application-result.json'
if ios_path.is_file():
    ios = read(ios_path)
    assert ios['passed'] is True and not ios['errors'] and ios['tests']
    reports['Mobile/iOS arm64 simulator'] = ios['report']
for platform, report in reports.items():
    assert report['fullApplication'] is True and report['nativeProductDocument'] is True
    assert report['pluginId'] == 'io.openmuse/pdf' and report['inputUnchanged'] is True
    cycles = report['cycles']
    assert Counter(c['sample'] for c in cycles) == Counter({key: 2 for key in cases})
    for key, sample in cases.items():
        pair = [c for c in cycles if c['sample'] == key]
        assert pair[0]['rasters'] == pair[1]['rasters'], 'Reopen raster changed'
        assert len(pair[0]['rasters']) == sample['pages']
    if platform != 'Web/Chrome':
        assert report['corruptRejected'] is True and report['recoveredAfterCorrupt'] is True
artifacts = []
for name in ['OpenMuse-1.0.4-macOS.zip', 'OpenMuse-1.0.4-Web.zip', 'OpenMuse-1.0.4-Android-main.apk', 'OpenMuse-1.0.4-Android-E2E.apk', 'OpenMuse-1.0.4-iOS-arm64-Simulator.zip']:
    path = root / 'artifacts' / name
    assert path.is_file() and path.stat().st_size > 0, 'Missing app artifact: ' + name
    artifacts.append({'name': name, 'bytes': path.stat().st_size, 'sha256': digest(path)})
with zipfile.ZipFile(root / 'artifacts/OpenMuse-1.0.4-macOS.zip') as archive:
    info = plistlib.loads(archive.read('OpenMuse.app/Contents/Info.plist'))
    assert info['CFBundleShortVersionString'] == '1.0.4' and info['CFBundleVersion'] == '120301'
with zipfile.ZipFile(root / 'artifacts/OpenMuse-1.0.4-Web.zip') as archive:
    info = json.loads(archive.read('web/version.json'))
    assert info['version'] == '1.0.4' and info['build_number'] == '120301'
result = {
    'schema': 'openmuse.pdf104.acceptance/1', 'version': '1.0.4+120301',
    'generatedAt': datetime.now(ZoneInfo('Asia/Shanghai')).isoformat(),
    'clientHead': subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=repo, text=True).strip(),
    'clientBranch': subprocess.check_output(['git', 'branch', '--show-current'], cwd=repo, text=True).strip(),
    'threeApplicationLanesPassed': True, 'corpusCases': len(cases),
    'pagesPerCorpus': sum(s['pages'] for s in cases.values()),
    'lanes': {key: {'passed': True, 'cycles': len(value['cycles']), 'entry': value['entry']} for key, value in reports.items()},
    'artifacts': artifacts,
    'limits': ['Development acceptance builds and development PDF signing key; no store release receipt.',
               'Production boot factories are exercised; first-run agreement acceptance and real cloud account sign-in are outside PDF E2E.',
               'Web OS file chooser is simulated at the production byte-import port.',
               'Resource list viewport is positioned by test setup; resource opening and zoom use actual app controls.',
               'iOS artifact is arm64 simulator only; no physical iPhone or Intel simulator claim.',
               'WPS editing, OCR, conversion, performance percentiles and complete visual baseline review are not claimed.',
               'External core/plugin repositories contain existing local changes; artifact hashes do not certify clean-source reproducibility.'],
}
(root / 'acceptance.json').write_text(json.dumps(result, ensure_ascii=False, indent=2) + '\n')
rows = ''.join('<tr><td>'+html.escape(k)+'</td><td>通过</td><td>'+str(v['cycles'])+'</td></tr>' for k,v in result['lanes'].items())
images = []
for title, rel in [('Desktop · 实际主应用', 'e2e/desktop/openmuse-desktop-graphics-cycle-0.png'), ('Web · 完整表单外观', 'e2e/web/openmuse-web-form-appearance.png'), ('Android 真机 · 实际主应用', 'e2e/android/openmuse-mobile-graphics-cycle-0.png')]:
    path = root / rel
    if path.is_file():
        images.append('<figure><img alt="'+html.escape(title)+'" src="data:image/png;base64,'+base64.b64encode(path.read_bytes()).decode()+'"><figcaption>'+title+'</figcaption></figure>')
links = ''.join('<li><a href="artifacts/'+a['name']+'">'+a['name']+'</a><br><code>'+a['sha256']+'</code></li>' for a in artifacts)
limits = ''.join('<li>'+html.escape(s)+'</li>' for s in result['limits'])
page = '<!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>OpenMuse 1.0.4 PDF 验收</title><style>body{font:16px system-ui;max-width:1150px;margin:40px auto;padding:0 22px;color:#26342d}table{border-collapse:collapse;width:100%}td,th{padding:12px;border-bottom:1px solid #ddd;text-align:left}img{max-width:100%;max-height:700px;object-fit:contain}figure{margin:24px 0;background:#f5f7f5;padding:15px}li{margin:12px 0}code{font-size:12px;word-break:break-all}.ok{color:#28734c}</style></head><body><h1>OpenMuse 1.0.4 · PDF 核心渲染验收</h1><p class="ok">Desktop、Web、Android 真机：完整主应用构建与 PDF E2E 通过。</p><p>每端 9 份固定 SHA 样本、14 页、18 次正常主流程循环；缩放、关闭重开、原生端错误恢复。Android 额外验证插件停启。</p><table><tr><th>验证环境</th><th>实际结果</th><th>主流程循环</th></tr>'+rows+'</table><h2>主应用产物</h2><ul>'+links+'</ul><h2>真实截图</h2>'+''.join(images)+'<h2>验收边界</h2><ul>'+limits+'</ul><p>详情：<a href="acceptance.json">固定结果与产物 SHA</a>；<a href="build-inputs.json">依赖输入指纹</a>；<a href="ui-contract.html">三端交互合同</a>。</p></body></html>'
(root / 'acceptance.html').write_text(page)
print(json.dumps({'threeApplicationLanesPassed': True, 'lanes': list(reports), 'artifacts': len(artifacts)}, ensure_ascii=False))

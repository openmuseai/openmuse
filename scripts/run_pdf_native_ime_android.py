#!/usr/bin/env python3
"""Drive actual Gboard Pinyin candidates while the full OpenMuse E2E is waiting.

Run run_pdf_edit_device.py first with PDF_NATIVE_IME and
PDF_NATIVE_IME_INTERNAL_PREEDIT enabled. This coordinator injects only native
screen touches; it never injects text or Flutter editing values.
"""
import argparse
import json
from pathlib import Path
import re
import subprocess
import time

p = argparse.ArgumentParser(description=__doc__)
p.add_argument('--device', required=True)
p.add_argument('--evidence', required=True, type=Path)
p.add_argument('--run-log', type=Path, help='Wait until the installer has cleared stale stages and launched the app')
a = p.parse_args()
a.evidence.mkdir(parents=True, exist_ok=True)
package = 'com.openmuseai.mobile.acceptance'
gboard = 'com.google.android.inputmethod.latin/com.android.inputmethod.latin.LatinIME'
def adb(*args):
    return subprocess.check_output(['adb', '-s', a.device, *args], text=True, timeout=30)
def stage():
    try:
        return adb('shell', 'run-as', package, 'cat', 'files/pdf-native-ime-stage').strip()
    except subprocess.CalledProcessError:
        return ''
def wait_stage(value):
    end = time.monotonic() + 180
    while time.monotonic() < end:
        if stage() == value:
            return
        time.sleep(.3)
    raise RuntimeError('Native app did not reach ' + value)
def probe(action='dump'):
    raw = adb('shell', 'am', 'instrument', '-w', '-e', 'action', action,
              'com.openmuseai.qa.pdfime/com.openmuseai.qa.pdfime.ImeInstrumentation')
    if 'INSTRUMENTATION_CODE: -1' not in raw:
        raise RuntimeError(raw)
    match = re.search(r'INSTRUMENTATION_RESULT: result=(.+)', raw)
    return json.loads(match.group(1))
original = adb('shell', 'settings', 'get', 'secure', 'default_input_method').strip()
try:
    if a.run_log:
        end = time.monotonic() + 180
        while time.monotonic() < end and ('Waiting for OpenMuse main' not in a.run_log.read_text()):
            time.sleep(.5)
        if 'Waiting for OpenMuse main' not in a.run_log.read_text():
            raise RuntimeError('Application installer did not launch the current test artifact')
    wait_stage('ready')
    if original != gboard:
        adb('shell', 'ime', 'set', gboard)
        raise RuntimeError('IME changed; focus the PDF field and rerun this coordinator before typing')
    window = adb('shell', 'dumpsys', 'window')
    if not re.search(r'mFocusedApp=.*com.openmuseai.mobile.acceptance', window):
        raise RuntimeError('Actual OpenMuse QA must be focused')
    initial = probe()
    touches = []
    for letter in 'zhongwen':
        node = next(n for n in initial['nodes'] if n['package'] == 'com.google.android.inputmethod.latin' and n['description'].lower() == letter)
        x1, y1, x2, y2 = map(int, re.findall(r'\d+', node['bounds']))
        x, y = (x1 + x2) // 2, (y1 + y2) // 2
        adb('shell', 'input', 'tap', str(x), str(y))
        touches.append({'letter': letter, 'x': x, 'y': y})
        time.sleep(.2)
    preedit = probe()
    for _ in range(5):
        if preedit['chineseCandidate']:
            break
        time.sleep(.4)
        preedit = probe()
    if not preedit['chineseCandidate']:
        raise RuntimeError('Actual Chinese Pinyin candidate was not found')
    (a.evidence / 'native-ime-preedit-ui.json').write_text(json.dumps(preedit, ensure_ascii=False, indent=2) + '\n')
    (a.evidence / 'native-ime-touches.json').write_text(json.dumps({'ime': original, 'touches': touches}, indent=2) + '\n')
    adb('shell', 'run-as', package, 'touch', 'files/pdf-native-ime-preedit-ready')
    wait_stage('composing-verified')
    node = next(n for n in preedit['nodes'] if n['package'] == 'com.google.android.inputmethod.latin' and (n['text'] == '中文' or n['description'] == '中文'))
    x1, y1, x2, y2 = map(int, re.findall(r'\d+', node['bounds']))
    adb('shell', 'input', 'tap', str((x1 + x2) // 2), str((y1 + y2) // 2))
    (a.evidence / 'native-ime-candidate-touch.json').write_text(json.dumps({'candidate': '中文', 'bounds': node['bounds'], 'candidateTouched': True}, ensure_ascii=False, indent=2) + '\n')
    wait_stage('complete')
    print('Actual Gboard Pinyin candidate, Chinese commit and OpenMuse save/reopen completed.')
finally:
    # Switching to Gboard is arranged by the caller so restoration is explicit.
    pass

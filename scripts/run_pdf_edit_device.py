#!/usr/bin/env python3
"""Run the actual OpenMuse acceptance flavor and collect native suite results."""
import argparse, hashlib, json, re, subprocess, time
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('--device',required=True);p.add_argument('--apk',type=Path,required=True);p.add_argument('--evidence',type=Path,required=True);p.add_argument('--skip-install',action='store_true');a=p.parse_args()
package='com.openmuseai.mobile.acceptance';a.evidence.mkdir(parents=True,exist_ok=True)
def adb(*args,timeout=20):return subprocess.check_output(['adb','-s',a.device,*args],timeout=timeout)
analyzer=Path.home()/'Library/Android/sdk/cmdline-tools/latest/bin/apkanalyzer'
if subprocess.check_output([str(analyzer),'manifest','application-id',str(a.apk)],text=True).strip()!=package:raise SystemExit('OpenMuse acceptance application ID required')
if not a.skip_install:
 print('Installing actual OpenMuse application acceptance flavor; preserving store app data.',flush=True)
 subprocess.run(['adb','-s',a.device,'install','-r',str(a.apk)],check=True,timeout=1200)
base=adb('shell','pm','path',package).decode().strip().removeprefix('package:')
if not re.fullmatch(r'/data/app/[A-Za-z0-9_./=+~-]+/base\.apk',base):raise SystemExit('Invalid installed APK path')
if adb('shell','sha256sum',base).decode().split()[0]!=hashlib.sha256(a.apk.read_bytes()).hexdigest():raise SystemExit('Installed application differs from tested APK')
adb('shell','am','force-stop',package)
adb('shell','run-as',package,'rm','-f','files/pdf-edit-result.json','files/pdf-edit-stage','files/pdf-native-ime-stage','files/pdf-native-ime-preedit-ready')
adb('shell','am','start','-n',package+'/com.openmuseai.mobile.MainActivity','--ez','enable-checked-mode','true','--ez','enable-impeller','false')
adb('shell','cmd','statusbar','collapse')
print('Waiting for OpenMuse main, resource UI and native PDF assertions.',flush=True)
end=time.monotonic()+600;captured=set()
while time.monotonic()<end:
 stage=subprocess.run(['adb','-s',a.device,'shell','run-as',package,'cat','files/pdf-edit-stage'],capture_output=True,text=True,timeout=15).stdout.strip()
 if re.fullmatch('[a-z0-9-]{1,64}',stage) and stage not in captured:
  (a.evidence/(stage+'.png')).write_bytes(adb('exec-out','screencap','-p'))
  adb('shell','run-as',package,'touch','files/pdf-edit-release-'+stage);captured.add(stage)
  print('Captured actual application stage:',stage,flush=True)
 result=subprocess.run(['adb','-s',a.device,'shell','run-as',package,'cat','files/pdf-edit-result.json'],capture_output=True,text=True,timeout=15)
 if result.returncode==0 and result.stdout.strip():
  value=json.loads(result.stdout)
  if not isinstance(value.get('passed'),bool) or not value.get('tests'):raise SystemExit('Invalid native result')
  (a.evidence/'edit-result.json').write_text(json.dumps(value,ensure_ascii=False,indent=2)+'\n')
  print('Actual OpenMuse application suite passed:',value['passed'],flush=True)
  raise SystemExit(0 if value['passed'] else 1)
 time.sleep(1)
raise SystemExit('Application suite did not complete within ten minutes')

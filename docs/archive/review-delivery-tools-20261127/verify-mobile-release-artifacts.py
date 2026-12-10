import importlib.util,pathlib,urllib.request,urllib.error,time,hashlib,json,zipfile,io,struct,plistlib,subprocess,sys
s=importlib.util.spec_from_file_location('g',str(pathlib.Path(__file__).with_name('release-github.py')));g=importlib.util.module_from_spec(s);s.loader.exec_module(g)
e=pathlib.Path('/Users/mac/src/openmuse-io/Muse-CI/docs/releases/draft-review-git-tree/evidence/web-release');f=json.loads((e/'frozen-version-final.json').read_text());snap=json.loads((e/'github-final-ci-snapshot.json').read_text());stage=pathlib.Path('.data/web-release-qa/native-artifacts');stage.mkdir(exist_ok=True)
sp=importlib.util.spec_from_file_location('closure','scripts/release/verify-mobile-closure.py');closure=importlib.util.module_from_spec(sp);sp.loader.exec_module(closure)
class NoRedirect(urllib.request.HTTPRedirectHandler):
 def redirect_request(self,*args):return None
def sha(p):
 h=hashlib.sha256()
 with p.open('rb') as stream:
  for b in iter(lambda:stream.read(8*1024*1024),b''):h.update(b)
 return h.hexdigest()
reportFile=e/'mobile-artifact-checks-final.json';rows=json.loads(reportFile.read_text()) if reportFile.exists() else []
for platform in ['android','ios']:
 if len(sys.argv)>1 and platform!=sys.argv[1]:continue
 run=next(r for r in snap['runs'] if r['name']==('Android build' if platform=='android' else 'iOS build') and r['head_branch']==f['tag'])
 if run['conclusion']!='success':print('Not ready:',platform,run['status'],run['conclusion']);continue
 meta=next(a for a in g.api(f"repos/openmuseai/openmuse/actions/runs/{run['id']}/artifacts")['artifacts'] if a['name']==f"OpenMuse-{platform}-{f['clientCommit']}")
 if any(r['artifactId']==meta['id'] for r in rows):continue
 dest=e/('github-'+meta['name']+'.zip')
 if not dest.exists():
  req=urllib.request.Request(meta['archive_download_url']+'?x='+str(time.time_ns()),headers={'Authorization':'Bearer '+g.token})
  try:r=urllib.request.build_opener(NoRedirect).open(req)
  except urllib.error.HTTPError as ex:
   if ex.code!=302:raise
   r=urllib.request.urlopen(ex.headers['Location'],timeout=300)
  with r,dest.open('wb') as out:
   for chunk in iter(lambda:r.read(8*1024*1024),b''):out.write(chunk)
 if meta.get('digest'):assert 'sha256:'+sha(dest)==meta['digest']
 folder=stage/meta['name'];folder.mkdir(exist_ok=True)
 with zipfile.ZipFile(dest) as z:
  assert z.testzip() is None
  for name in z.namelist():
   parts=pathlib.PurePosixPath(name);assert not parts.is_absolute() and '..' not in parts.parts
   if name.endswith('/'):continue
   with z.open(name) as src,(folder/parts.name).open('wb') as out:
    for b in iter(lambda:src.read(8*1024*1024),b''):out.write(b)
 info=(folder/'build-info.txt').read_text();assert 'commit: '+f['clientCommit'] in info
 files=[]
 for line in (folder/'SHA256SUMS.txt').read_text().splitlines():
  digest,name=line.split(maxsplit=1);p=folder/name.lstrip('*');assert sha(p)==digest and digest in info;files.append({'name':p.name,'bytes':p.stat().st_size,'sha256':digest})
 if platform=='android':
  app=folder/'OpenMuse-Android-arm64.apk';closure.verify(app,closure.load_profile('mobile-1.0.3'))
  tools=sorted(pathlib.Path('/Users/mac/Library/Android/sdk/build-tools').glob('*/apksigner'));assert tools
  output=subprocess.check_output([str(tools[-1]),'verify','--verbose','--print-certs',str(app)],text=True,stderr=subprocess.STDOUT);assert 'Verified using v2 scheme (APK Signature Scheme v2): true' in output
  (e/'final-android-apksigner.txt').write_text(output)
  with zipfile.ZipFile(app) as z:assert 'lib/arm64-v8a/libopenmuse_paired_relay.so' in z.namelist()
  extra={'closureVerified':True,'signatureV2Verified':True,'signing':'internal alpha; not store signing','physicallyInstalled':False}
 else:
  appzip=folder/'OpenMuse-iOS-unsigned.app.zip'
  with zipfile.ZipFile(appzip) as z:
   assert z.testzip() is None
   infoPlist=plistlib.loads(z.read('Runner.app/Info.plist'));assert infoPlist['CFBundleIdentifier']=='com.openmuseai.mobile'
   for name in ['Runner.app/PrivacyInfo.xcprivacy','Runner.app/Frameworks/Flutter.framework/PrivacyInfo.xcprivacy']:plistlib.loads(z.read(name))
   runner=z.read('Runner.app/Runner');assert runner[:4]==b'\xcf\xfa\xed\xfe' and struct.unpack('<I',runner[4:8])[0]==0x100000c
   assert 'Runner.app/_CodeSignature/CodeResources' not in z.namelist()
   assets=[name for name in z.namelist() if name.endswith('assets/bundled/slides-0.9.7.mcpb')];assert len(assets)==1
   assert not closure.inspect_payload(assets[0],z.read(assets[0]),profile=closure.load_profile('mobile-1.0.3'))
  extra={'bundleId':infoPlist['CFBundleIdentifier'],'version':infoPlist['CFBundleShortVersionString'],'build':infoPlist['CFBundleVersion'],'privacyManifestsParsed':2,'architecture':'arm64','signing':'unsigned build; not device/TestFlight installable','physicallyInstalled':False}
 rows.append({'artifactId':meta['id'],'workflowRun':run['id'],'sourceCommit':f['clientCommit'],'platform':platform,'files':files,'folder':str(folder.resolve()),**extra});reportFile.write_text(json.dumps(rows,indent=2));print('Verified mobile artifact',platform,files,flush=True)

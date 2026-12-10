import pathlib,re,tarfile,json
base=pathlib.Path('/Users/mac/src/openmuse-io');account=(base/'Muse-Client/.account').read_text();private=[]
for line in account.splitlines():
 if re.search(r'token|password|secret|密码',line,re.I) and ':' in line:
  value=line.split(':',1)[1].strip().strip('\"\'').split('#',1)[0].strip()
  if len(value)>=8 and ' ' not in value and not value.startswith(('http','${','<')):private.append(value.encode())
assert private,'No configured private values found for negative scan'
p=pathlib.Path('.data/web-release-qa/release-assets/OpenMuse-review-preview3-corresponding-source.tar.gz');hits=[]
with tarfile.open(p,'r|gz') as archive:
 for member in archive:
  if not member.isfile():continue
  data=archive.extractfile(member).read()
  if any(value in data for value in private):hits.append(member.name)
e=base/'Muse-CI/docs/releases/draft-review-git-tree/evidence/web-release';r={'configuredPrivateValuesChecked':len(private),'matchedFiles':hits,'passed':not hits};(e/'source-private-value-check.json').write_text(json.dumps(r,indent=2));print('Configured private-value negative scan',len(private),'values; matched paths:',hits);assert not hits

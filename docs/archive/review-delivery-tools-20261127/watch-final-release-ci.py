import importlib.util,pathlib,time,datetime
s=importlib.util.spec_from_file_location('g',str(pathlib.Path(__file__).with_name('release-github.py')));g=importlib.util.module_from_spec(s);s.loader.exec_module(g)
ids=[46107787204,46107787279,46107837035,46107788236,46107788247,46107788263];previous={}
for attempt in range(60):
 done=True
 for rid in ids:
  try:r=g.api(f'repos/openmuseai/openmuse/actions/runs/{rid}')
  except Exception as ex:print('Status fetch temporarily unavailable',rid,type(ex).__name__,flush=True);done=False;continue
  state=(r['status'],r['conclusion'])
  if previous.get(rid)!=state:print(datetime.datetime.now(datetime.timezone.utc).isoformat(),rid,r['name'],*state,flush=True);previous[rid]=state
  done=done and r['status']=='completed'
 if done:break
 time.sleep(30)

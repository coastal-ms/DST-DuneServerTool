"""Bounded cold-start and restart recovery; only invokes read-only observers."""
import atlas_process
from pathlib import Path
import json,subprocess,sys,os,datetime,hashlib,shutil
import atlas_readers

def restore_cached_runtime(root):
 """Reuse compatible observer addresses; the fast reader revalidates the process.

 Never refresh timestamps here. A changed process must pass normal discovery.
 """
 root=Path(root)
 if root.parent.name!='runtimes':return {}
 result={}
 compatible=('inspect-reflection.py','worm-fast.py','snapshot-native.py','resource-field-id.py')
 try:manifest={name:hashlib.sha256((root/name).read_bytes()).hexdigest() for name in compatible}
 except (OSError,ValueError,KeyError):return result
 candidates=sorted((p for p in root.parent.iterdir() if p.is_dir() and p!=root),key=lambda p:p.stat().st_mtime,reverse=True)[:32]
 for relative,key in (('', 'native'),('hagga','haggaNative')):
  target=root/relative
  try:
   current=json.loads((target/'runtime-context.json').read_text())
   if current.get('pid',0)>0:continue
   expected=current['sha256']
  except (OSError,ValueError,KeyError):continue
  choices=[]
  for candidate in candidates:
   folder=candidate/relative
   try:
    previous={name:hashlib.sha256((candidate/name).read_bytes()).hexdigest() for name in compatible}
    if any(not manifest.get(name) or previous.get(name)!=manifest[name] for name in compatible):continue
    paths={name:folder/name for name in ('runtime-context.json','native-hits-new.json','native-snapshot-current.json')}
    if any(path.stat().st_size>16777216 for path in paths.values()):continue
    context=json.loads(paths['runtime-context.json'].read_text());frame=json.loads(paths['native-snapshot-current.json'].read_text())
    if context.get('sha256')!=expected or context.get('pid',0)<=0 or frame.get('pid')!=context['pid'] or str(frame.get('startTime'))!=str(context.get('startTime')):continue
    if not isinstance(frame.get('systems'),list) or not isinstance(context.get('needles'),dict) or not context['needles']:continue
    captured=datetime.datetime.fromisoformat(frame['capturedAt'])
    age=(datetime.datetime.now(datetime.timezone.utc)-captured).total_seconds()
    if not 0<=age<=86400:continue
    json.loads(paths['native-hits-new.json'].read_text())
    choices.append((captured,paths,frame))
   except (OSError,ValueError,KeyError,TypeError):continue
  if not choices:continue
  _,paths,frame=max(choices,key=lambda value:value[0])
  import shutil
  for name,path in paths.items():shutil.copyfile(path,target/name)
  result[key]=frame
 return result

def execute(root,name,timeout,partition=None):
 root=Path(root);script=root/name
 if not script.exists():script=root.parent/name
 env={**os.environ,'DST_ATLAS_WORLD_ROOT':str(root.resolve())}
 if partition is not None:env['DST_ATLAS_PARTITION']=str(partition)
 result=atlas_process.run([sys.executable,str(script)],cwd=root,env=env,capture_output=True,text=True,timeout=timeout,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
 return result.returncode==0

def collect_native(root,run=execute,partition=None):
 root=Path(root)
 atlas_readers.ensure(root.parent if root.name=='polar' else root)
 files=('runtime-context.json','native-hits-new.json','native-snapshot-current.json')
 def context():
  try:return json.loads((root/files[0]).read_text())
  except (OSError,ValueError):return {}
 def transfer(source,destination):
  for name in files:
   if not (source/name).is_file():return False
  destination.mkdir(parents=True,exist_ok=True)
  for name in files:
   temporary=destination/('.partition-'+name)
   shutil.copyfile(source/name,temporary)
   temporary.replace(destination/name)
  return True
 cache=root/'partition-runtime'
 if partition is not None and context().get('partition')!=partition:
  previous=context().get('partition')
  if type(previous) is int and previous>0:transfer(root,cache/str(previous))
  transfer(cache/str(partition),root)
 selected=partition is None or context().get('partition')==partition
 if not selected or not run(root,'snapshot-native.py',120):
  discovered=run(root,'discover-runtime.py',300) if partition is None else run(root,'discover-runtime.py',300,partition)
  if not discovered or not run(root,'snapshot-native.py',120):
   raise RuntimeError('Native observation unavailable for this server build or process')
 value=json.loads((root/'native-snapshot-current.json').read_text())
 current=context()
 if value.get('pid')!=current.get('pid') or str(value.get('startTime'))!=str(current.get('startTime')):
  raise RuntimeError('Native observation belongs to another process')
 if partition is not None and current.get('partition')!=partition:
  raise RuntimeError('Native observation belongs to another partition')
 if type(current.get('partition')) is int:value['partition']=current['partition']
 return value

def collect_pois(root,shared,run=execute):
 root=Path(root);shared=Path(shared)
 atlas_readers.ensure(shared)
 def observe():
  # The common bootstrap accepts the target map directory as its one argument.
  result=atlas_process.run([sys.executable,str(shared/'ensure-poi-discovery.py'),str(root)],cwd=root,capture_output=True,text=True,timeout=430,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
  return result.returncode==0 and run(root,'export-native-pois.py',80)
 if not observe():raise RuntimeError('Map point observation unavailable for this process')

def refresh_actor_cache(folder,frame,kind,run=execute):
 """Discover auxiliary actors without holding up spice and position frames."""
 folder=Path(folder)
 def matches(record):
  return record.get('pid')==frame['pid'] and str(record.get('startTime'))==str(frame['startTime'])
 routes=sorted({m['routeId'] for m in frame.get('stormManagers',[]) if m['routeId']!='0'})
 if kind=='event' and not routes:return False
 path=folder/(kind+'-actor-cache.json')
 try:
  cache=json.loads(path.read_text())
  age=(datetime.datetime.now(datetime.timezone.utc)-datetime.datetime.fromisoformat(cache['capturedAt'])).total_seconds()
  if matches(cache) and 0<=age<(30 if kind=='vehicle' and cache.get('bounded') else 120) and (kind=='vehicle' or cache.get('managerRouteIds')==routes):return False
 except (OSError,ValueError,TypeError,KeyError):pass
 if not matches(json.loads((folder/'runtime-context.json').read_text())):return False
 script='find-event-actors.py' if kind=='event' else 'find-live-vehicles.py'
 if not run(folder,script,260):raise RuntimeError('Background actor discovery unavailable')
 cache=json.loads(path.read_text())
 if not matches(cache):return False
 if kind=='event':
  cache['managerRouteIds']=routes
  temp=path.with_suffix('.routes.tmp')
  temp.write_text(json.dumps(cache))
  temp.replace(path)
 return True

def marker_type(site):
    kind = site.get('type')
    if kind in (None, '', 'None') and not site.get('overrideType'):
        return {'StaticMarker_EcoLab': 'Ecolab', 'StaticMarker_Cave': 'Cave',
                'StaticMarker_ShipWreck': 'Shipwreck'}.get(site.get('configAsset'), kind)
    return kind

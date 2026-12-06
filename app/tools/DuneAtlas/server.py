"""Private local map research service. All game SQL uses a READ ONLY transaction."""
import atlas_process
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
from pathlib import Path
import datetime, json, subprocess, threading, time, secrets, urllib.parse, re, gzip, hashlib, os, sys
from collections import deque
from typing import NamedTuple
import atlas_gathering
import atlas_preferences
import atlas_live
import atlas_viewers
import atlas_runtime
import atlas_assets
import atlas_lifecycle
import atlas_history
import atlas_checkpoint
import atlas_players

ROOT=Path(__file__).resolve().parent
REPO=Path(os.environ['DST_ATLAS_APP_ROOT']).resolve()
SNAPSHOT_ROOT=Path(os.environ.get('DST_ATLAS_SNAPSHOT_ROOT',str(ROOT))).resolve()
PREFERENCES_ROOT=Path(os.environ.get('DST_ATLAS_PREFERENCES_ROOT',str(ROOT))).resolve()
ASSET_ROOT=Path(os.environ.get('DST_ATLAS_ASSET_ROOT',str(ROOT/'icons'))).resolve()
SNAPSHOT_ROOT.mkdir(parents=True,exist_ok=True)
PREFERENCES_ROOT.mkdir(parents=True,exist_ok=True)
access=ROOT/'access.json'
if not access.exists():access.write_text(json.dumps({'key':secrets.token_urlsafe(24)}),encoding='utf-8')
KEY=json.loads(access.read_text(encoding='utf-8'))['key']
class MapRuntime(NamedTuple):
    folder: Path
    native: str
    feed: str
    feed_error: str
    native_error: str
    positions: str


POLAR = 'PolarCap_1'
POLAR_FOLDER = ROOT / 'polar'
REGIONS = {
    'DeepDesert': MapRuntime(ROOT, 'native', 'wormFeed', 'wormError', 'nativeError', 'positions'),
    'HaggaBasin': MapRuntime(ROOT / 'hagga', 'haggaNative', 'haggaWormFeed', 'haggaWormError', 'haggaNativeError', 'haggaPositions'),
    POLAR: MapRuntime(POLAR_FOLDER, 'polarNative', 'polarFeed', 'polarError', 'polarNativeError', 'polarPositions'),
}
POLAR_FOLDER.mkdir(exist_ok=True)
for filename in ('inspect-reflection.py', 'remote.ps1', 'bounded-memory.py'):
    target = POLAR_FOLDER / filename
    content = (ROOT / filename).read_bytes()
    if not target.exists() or target.read_bytes() != content:
        temp = target.with_suffix(f'.{os.getpid()}.tmp')
        temp.write_bytes(content)
        temp.replace(target)

state={'connected':False,'error':'Waiting for first read-only database snapshot','snapshot':None}
try:
    cached_native=json.loads((ROOT/'native-snapshot-current.json').read_text())
    current_context=json.loads((ROOT/'runtime-context.json').read_text())
    if cached_native['pid']==current_context['pid'] and (datetime.datetime.now(datetime.timezone.utc)-datetime.datetime.fromisoformat(cached_native['capturedAt'])).total_seconds()<180:state['native']=cached_native
except Exception:
    pass
legacy_roots=[ROOT]
if ROOT.parent.name=='runtimes':legacy_roots+=sorted(ROOT.parent.iterdir())[:32]
history_frames,storm_profiles=atlas_history.load(SNAPSHOT_ROOT,legacy_roots)
storm_history=deque(history_frames,maxlen=751)
state['stormHistory']=list(storm_history)
state['stormProfiles']=storm_profiles
try:state['baseModels']=json.loads((ROOT/'base-models-current.json').read_text())
except (FileNotFoundError,ValueError):pass
active_player_regions=set()
wire_cache={}
wire_lock=threading.RLock()
lock=threading.RLock()
stop=threading.Event()

def collect_once():
    started=time.monotonic()
    try:
        result=atlas_process.run(['pwsh','-NoProfile','-File',str(ROOT/'query.ps1'),'-SqlFile',str(ROOT/'collect.sql'),'-OutputFile',str(ROOT/'latest-query.json')],capture_output=True,text=True,timeout=35,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
        if result.returncode: raise RuntimeError('Database snapshot failed; see private collector log')
        value=json.loads((ROOT/'latest-query.json').read_text(encoding='utf-8-sig'))
        snapshot=json.loads(value['rows'][0][0])
        if snapshot['readOnly']!='on': raise RuntimeError('Read-only transaction was not confirmed')
        with control:
            previous=state.get('snapshot')
            with lock: state.update(connected=True,error=None,snapshot=snapshot,queryMs=value['durationMs'])
            # A newly online player should not wait for the next native period.
            # Reuse the existing discovery job, only when the roster changes.
            for region in active_player_regions:
                wanted=atlas_players.roster(snapshot,region)
                before=atlas_players.roster(previous,region)
                if wanted and {p['entityId'] for p in wanted}!={p['entityId'] for p in (before or [])}:
                    job=REGIONS[region].native
                    if job not in active_jobs:
                        urgent_jobs.add(job);waiting_jobs[job]=0
            control.notify_all()
    except atlas_process.Cancelled:
        raise
    except Exception as e:
        with lock: state.update(connected=False,error=str(e))
        with (ROOT/'collector.log').open('a',encoding='utf-8') as f:f.write(datetime.datetime.now(datetime.timezone.utc).isoformat()+' '+str(e)+'\n')

def collect_native_once(region="DeepDesert"):
    folder,native_key,feed_key,_,error_key,positions_job=REGIONS[region]
    if region==POLAR and not polar_ready():return
    started=time.monotonic()
    try:
        with lock:previous=state.get(native_key)
        value=atlas_runtime.collect_native(folder)
        if region in active_player_regions:
            with lock:
                snapshot=state.get('snapshot') or {}
                old_feed=state.get(feed_key) or {}
            wanted=atlas_players.roster(snapshot,region)
            old_players=(previous or {}).get('players',[])
            same=previous and (previous.get('pid'),str(previous.get('startTime')))==(value.get('pid'),str(value.get('startTime')))
            if wanted and (not same or {p['entityId'] for p in old_players}!={p['entityId'] for p in wanted} or old_feed.get('playerRefreshNeeded')):
                try:
                    (folder/'player-roster.json').write_text(json.dumps(wanted))
                    if not atlas_runtime.execute(folder,'atlas_players.py',30):raise ValueError('Player discovery unavailable')
                    cache=atlas_players.load_cache(folder,json.loads((folder/'runtime-context.json').read_text()))
                    value['players']=cache.get('players',[])
                except (OSError,ValueError,KeyError):value['players']=[]
            else:value['players']=old_players if wanted and same else []
        else:value['players']=[]
        for storm in value.get('storms',[]):
            if storm.get('zones'):
                profile_key=str(value['pid'])+':'+str(json.loads((folder/'runtime-context.json').read_text())['startTime'])+':'+storm['id']
                with lock:
                    storm_profiles[profile_key]={k:storm[k] for k in ['zones','rotation','scale']}
                    storm_profiles[profile_key].update(capturedAt=value['capturedAt'],source='Observed native storm zone dimensions and root transform')
                    atlas_history.save(SNAPSHOT_ROOT,storm_history,storm_profiles)
        with lock: state.update({native_key:value,error_key:None,"stormProfiles":dict(storm_profiles)})
        if region!=POLAR:atlas_checkpoint.save(SNAPSHOT_ROOT,ROOT,region,value,native=True)
        with control:
            urgent_jobs.add(positions_job)
            control.notify_all()
        if previous and (previous.get('pid'),str(previous.get('startTime')))!=(value.get('pid'),str(value.get('startTime'))):
            gathering_queue.reset_world(region)
            with control:
                urgent_jobs.add('gathering');waiting_jobs['gathering']=0
                atlas_process.cancel_job('gathering');control.notify_all()
    except atlas_process.Cancelled:
        raise
    except Exception as e:
        with lock: state.update({error_key:str(e)})

worm_readers={}
def collect_worms_once(region="DeepDesert"):
    folder,native_key,feed_key,error_key,_,_=REGIONS[region]
    if region==POLAR and not polar_ready():return
    if region not in worm_readers:
        import importlib.util
        spec=importlib.util.spec_from_file_location('worm_fast',ROOT/'worm-fast.py');module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module);reader=module.WormReader(folder)
        worm_readers[region]=reader
    reader=worm_readers[region]
    started=time.monotonic()
    try:
        with lock: native=state.get(native_key)
        if not native:raise ValueError('Waiting for native discovery')
        with lock:snapshot=state.get('snapshot') or {};previous_feed=state.get(feed_key) or {}
        player_enabled=region in active_player_regions
        feed=reader.read(native,player_roster=atlas_players.roster(snapshot,region),player_enabled=player_enabled)
        if feed.get('playerRefreshNeeded') and not previous_feed.get('playerRefreshNeeded'):
            with control:urgent_jobs.add(native_key);control.notify_all()
        if region!=POLAR and feed.get('storms'):
            observed={'map':region,'pid':feed['pid'],'startTime':feed.get('startTime'),'capturedAt':feed['capturedAt'],'storms':feed['storms']}
            with lock:
                storm_history.append(observed)
                retained=atlas_history.compact(storm_history)
                storm_history.clear();storm_history.extend(retained)
                atlas_history.save(SNAPSHOT_ROOT,storm_history,storm_profiles)
        with lock:state.update({feed_key:feed,error_key:None,"stormHistory":list(storm_history)})
        if region!=POLAR:atlas_checkpoint.save(SNAPSHOT_ROOT,ROOT,region,feed)
    except atlas_process.Cancelled:
        raise
    except Exception as e:
        # Keep the last timestamped reading through a transient failure. The
        # viewer still expires stale observations; a failed read is not zero.
        with lock:state.update({error_key:str(e)})

def collect_base_models_once():
    started=time.monotonic()
    try:
        result=atlas_process.run(['pwsh','-NoProfile','-File',str(ROOT/'query.ps1'),'-SqlFile',str(ROOT/'base-models.sql'),'-OutputFile',str(ROOT/'base-models-query.json')],capture_output=True,text=True,timeout=45,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
        if result.returncode:raise ValueError('Base layout read unavailable')
        result=atlas_process.run([sys.executable,str(ROOT/'base-miniatures.py')],capture_output=True,text=True,timeout=45,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
        if result.returncode:raise ValueError('Base miniature generation unavailable')
        value=json.loads((SNAPSHOT_ROOT/'base-models-current.json').read_text(encoding='utf-8'))
        with lock:state.update(baseModels=value,baseModelError=None)
    except atlas_process.Cancelled:
        raise
    except Exception as e:
        with lock:state.update(baseModelError=str(e))

def collect_pois_once():
    started=time.monotonic()
    errors={}
    for folder in [ROOT,ROOT/'hagga']:
        try:
            atlas_runtime.collect_pois(folder,ROOT)
        except Exception as e:errors['HaggaBasin' if folder.name=='hagga' else 'DeepDesert']=str(e)
    with lock:state['poiErrors']=errors

def gathering_metadata(region='DeepDesert'):
    if region not in REGIONS:raise ValueError('Unknown map')
    folder=REGIONS[region].folder
    value=json.loads((folder/'gathering-manifest.json').read_text());context=json.loads((folder/'runtime-context.json').read_text())
    now=datetime.datetime.now(datetime.timezone.utc) if state.get('live') or state.get('refreshing') else datetime.datetime.fromisoformat(state['frozenAt']);age=(now-datetime.datetime.fromisoformat(value['capturedAt'])).total_seconds()
    with lock:feed=state.get('wormFeed');snapshot=state.get('snapshot')
    if value['pid']!=context['pid'] or str(value['startTime'])!=str(context['startTime']) or not 0<=age<1200:raise ValueError('Expired gathering geometry')
    server={'DeepDesert':'DeepDesert_1','HaggaBasin':'Survival_1',POLAR:POLAR}[region]
    if not snapshot or not any(v['map']==server and v['alive'] and v['ready'] for v in snapshot['servers']):raise ValueError('World is not ready')
    if region=='DeepDesert':
        if not feed or feed['pid']!=value['pid'] or (now-datetime.datetime.fromisoformat(feed['capturedAt'])).total_seconds()>=max(12,state.get('refreshSeconds',3)*2):raise ValueError('World read is stale')
    else:
        live=state.get(REGIONS[region].feed)
        if not live or live['pid']!=value['pid'] or str(live['startTime'])!=str(value['startTime']) or (now-datetime.datetime.fromisoformat(live['capturedAt'])).total_seconds()>=max(12,state.get('refreshSeconds',3)*2):raise ValueError('World read is stale')
    if not re.fullmatch('[0-9a-f]{12}',value['version']):raise ValueError('Invalid geometry version')
    return value

def collect_gathering_once():
    key=gathering_queue.next()
    if not key:return
    region,kind=key;folder=REGIONS[region].folder
    if region==POLAR and not state.get('polarFeed'):return
    try:
        context=json.loads((folder/'runtime-context.json').read_text())
        # Cold upgrades begin with a bootstrap identity. Waiting for native
        # discovery is not a failed category read and must not incur a retry delay.
        if context.get('pid',0)<=0:return
        atlas_runtime.atlas_readers.ensure(ROOT)
        try:
            cache=json.loads((folder/'poi-source-actor-cache.json').read_text())
            ready=cache['pid']==context['pid'] and str(cache['startTime'])==str(context['startTime']) and (datetime.datetime.now(datetime.timezone.utc)-datetime.datetime.fromisoformat(cache['capturedAt'])).total_seconds()<900
        except (OSError,ValueError,KeyError):ready=False
        scripts=([('find-poi-sources.py',60)] if not ready else [])+[('read-gathering-instances.py',420),('publish-gathering.py',30)]
        env={**os.environ,'DST_ATLAS_WORLD_ROOT':str(folder),'DST_ATLAS_GATHERING_KIND':kind,'DST_ATLAS_SNAPSHOT_ROOT':str(SNAPSHOT_ROOT)}
        for script,timeout in scripts:
            with (folder/(script+'.log')).open('w',encoding='utf-8') as log:
                result=atlas_process.run([sys.executable,str(folder/script if (folder/script).is_file() else ROOT/script)],env=env,stdout=log,stderr=subprocess.STDOUT,text=True,timeout=timeout)
            if result.returncode:raise ValueError(region+' gathering read unavailable')
        gathering_queue.finish(key)
        with lock:
            state.setdefault('gatheringErrors',{})[region]=None
            state['gatheringUpdatedAt']=datetime.datetime.now(datetime.timezone.utc).isoformat()
    except atlas_process.Cancelled:raise
    except Exception as e:
        gathering_queue.finish(key,False)
        with lock:state.setdefault('gatheringErrors',{})[region]=str(e)


try:
    seeded=json.loads((SNAPSHOT_ROOT/'static-state-seed.json').read_text(encoding='utf-8-sig'))
    state.update(seeded)
except (FileNotFoundError,ValueError):pass
try:static_pois=json.loads((SNAPSHOT_ROOT/'static-pois-seed.json').read_text(encoding='utf-8-sig'))
except (FileNotFoundError,ValueError):static_pois={'items':[],'sources':[]}
# Carry compatible addresses across installer bundles before starting workers.
state.update(atlas_runtime.restore_cached_runtime(ROOT))
state.update(atlas_checkpoint.restore(SNAPSHOT_ROOT,ROOT))
state.update(stormHistory=list(storm_history),stormProfiles=storm_profiles,preferencesSupported=True,live=False,refreshing=False,stopping=False,frozenAt=state.get('frozenAt') or (state.get('wormFeed') or {}).get('capturedAt') or (state.get('snapshot') or {}).get('observedAt') or datetime.datetime.now(datetime.timezone.utc).isoformat(),activity=[])
def restore_base_data():
    import importlib.util
    best=None;latest=''
    try:
        value=json.loads((SNAPSHOT_ROOT/'base-models-current.json').read_text(encoding='utf-8'))
        if isinstance(value.get('models'),dict):best=value;latest=value.get('observedAt','')
    except (OSError,ValueError):pass
    for folder in legacy_roots:
        try:
            path=folder/'base-models-query.json'
            if path.stat().st_size>67108864:continue
            source=json.loads(json.loads(path.read_text(encoding='utf-8-sig'))['rows'][0][0])
            if source.get('readOnly')!='on' or source.get('observedAt','')<=latest:continue
            spec=importlib.util.spec_from_file_location('base_layouts',ROOT/'base-miniatures.py')
            renderer=importlib.util.module_from_spec(spec);spec.loader.exec_module(renderer)
            best=renderer.build(source,SNAPSHOT_ROOT);latest=source['observedAt']
        except (OSError,ValueError,KeyError,TypeError,IndexError):continue
    if best:state['baseModels']=best
restore_base_data()

def restore_gathering_data():
    import shutil
    for region,folder in [('DeepDesert',ROOT),('HaggaBasin',ROOT/'hagga')]:
        saved=SNAPSHOT_ROOT/'gathering'/region
        if saved.is_dir() and not (folder/'gathering-manifest.json').exists():
            shutil.copytree(saved,folder,dirs_exist_ok=True)
restore_gathering_data()

control=threading.Condition()
live_enabled=atlas_live.load(PREFERENCES_ROOT)
viewers=atlas_viewers.Leases()

def polar_requested():
    return any(p and p.get('region')==POLAR for p in viewers.selections())

def polar_ready():
    return polar_requested() and any(
        row['map']==POLAR and row['alive'] and row['ready']
        for row in ((state.get('snapshot') or {}).get('servers') or [])
    )

def sync_viewer_demand():
    global active_player_regions
    selected=atlas_players.requested_regions(viewers.selections())
    for region in selected-active_player_regions:
        job=REGIONS[region].native
        urgent_jobs.add(job);waiting_jobs[job]=0
    active_player_regions=selected
    previous=set(gathering_queue.selected)
    gathering_queue.update_many(viewers.selections())
    if gathering_queue.selected-previous:
        urgent_jobs.add('gathering');waiting_jobs['gathering']=0

def touch_viewer(viewer='legacy',preferences=None):
    with control:
        was_watching=viewers.active()
        viewers.touch(viewer,preferences)
        if not was_watching and live_enabled:
            # Re-entry must not inherit a cancelled discovery's long cooldown.
            selected=REGIONS.get((preferences or {}).get('region'), REGIONS['DeepDesert'])
            urgent_jobs.update(('db',selected.positions))
            if not state.get(selected.native):
                urgent_jobs.add(selected.native)
                waiting_jobs[selected.native]=0
        sync_viewer_demand()
        control.notify_all()
state['live']=live_enabled
if live_enabled:state['liveStartedAt']=datetime.datetime.now(datetime.timezone.utc).isoformat()
refresh_generation=0
refresh_required=set()
refresh_background=set()
completed={}
waiting_jobs={}
urgent_jobs=set()
active_jobs=set()
MAX_ACTIVE_JOBS=3
JOB_PERIODS={'db':10,'native':15,'positions':3,'haggaNative':15,'haggaPositions':3,'polarNative':15,'polarPositions':3,'bases':60,'pois':60,'gathering':900}
state['refreshSeconds']=atlas_preferences.load_refresh_seconds(PREFERENCES_ROOT)
gathering_queue=atlas_gathering.Queue()
if gathering_queue.selected:
    urgent_jobs.add('gathering');waiting_jobs['gathering']=0
for region,folder in [('DeepDesert',ROOT),('HaggaBasin',ROOT/'hagga')]:
    try:
        manifest=json.loads((folder/'gathering-manifest.json').read_text())
        context=json.loads((folder/'runtime-context.json').read_text())
        if manifest['pid']==context['pid'] and str(manifest['startTime'])==str(context['startTime']):
            for kind,stamp in manifest.get('categoryTimes',{}).items():
                age=(datetime.datetime.now(datetime.timezone.utc)-datetime.datetime.fromisoformat(stamp)).total_seconds()
                gathering_queue.finished[(region,kind)]=time.monotonic()-max(0,age)
    except (OSError,ValueError,KeyError):pass

def job_period(name):
    seconds=state.get('refreshSeconds',3)
    if name=='gathering':return 1
    if name in ('positions','haggaPositions','polarPositions'):return seconds
    return max(JOB_PERIODS[name],seconds)

marker_icon_body=None
marker_icon_lock=threading.Lock()

def replace_snapshot(source,target):
    for attempt in range(4):
        try:source.replace(target);return
        except PermissionError:
            if attempt==3:return
            time.sleep(.05)

def capture_static_files():
    global static_pois
    items=[];sources=[]
    for folder in [ROOT,ROOT/'hagga']:
        try:
            value=json.loads((folder/'native-pois-current.json').read_text());context=json.loads((folder/'runtime-context.json').read_text())
            if value['pid']!=context['pid'] or str(value['startTime'])!=str(context['startTime']):continue
            items.extend(value['items']);sources.append({k:value[k] for k in ['pid','startTime','capturedAt']})
        except Exception:items.extend(v for v in static_pois.get('items',[]) if v.get('map')==('HaggaBasin' if folder.name=='hagga' else 'DeepDesert'))
    static_pois={'items':items,'sources':sources}
    with lock:
        frozen=json.dumps(state)
        (SNAPSHOT_ROOT/'static-state-seed.tmp').write_text(frozen,encoding='utf-8');replace_snapshot(SNAPSHOT_ROOT/'static-state-seed.tmp',SNAPSHOT_ROOT/'static-state-seed.json')
        (SNAPSHOT_ROOT/'static-pois-seed.tmp').write_text(json.dumps(static_pois),encoding='utf-8');replace_snapshot(SNAPSHOT_ROOT/'static-pois-seed.tmp',SNAPSHOT_ROOT/'static-pois-seed.json')

SNAPSHOT_TIMEOUT=120

def expire_snapshot(generation):
    """Bound the whole refresh, including cold discovery and dependent reads."""
    global refresh_required,refresh_background
    with control:
        if generation!=refresh_generation or not state['refreshing']:return
        refresh_required=set()
        refresh_background=set()
        atlas_process.cancel()
        with lock:
            state.update(refreshing=False,stopping=bool(active_jobs),refreshError='Snapshot refresh timed out after 2 minutes. Last available data is shown. Retry or start live for continuing discovery.')
            if not active_jobs:
                state['frozenAt']=datetime.datetime.now(datetime.timezone.utc).isoformat()
                capture_static_files()
        control.notify_all()

def collection_worker(name,observe):
    last_finished=None
    cooldown=0
    while not stop.is_set():
        with control:
            generation=refresh_generation
            requested=name in (refresh_required|refresh_background) and completed.get(name,0)<generation
            watching=viewers.active()
            sync_viewer_demand()
            if not watching and not state['refreshing'] and not any(completed.get(job,0)<refresh_generation for job in refresh_background):
                for job in active_jobs:atlas_process.cancel_job(job)
            ready=live_enabled and watching and (name in urgent_jobs or last_finished is None or time.monotonic()-last_finished>=max(job_period(name),cooldown))
            if name in ('polarNative','polarPositions'):
                ready=ready and polar_ready()
                requested=requested and completed.get('db',0)>=generation
                if name=='polarPositions':
                    ready=ready and bool(state.get('polarNative'))
                    requested=requested and completed.get('polarNative',0)>=generation
            dependency='haggaNative' if name=='haggaPositions' else 'native'
            if requested and name in ('positions','haggaPositions','pois','gathering') and (completed.get(dependency,0)<generation or completed.get('db',0)<generation):ready=False;requested=False
            if requested and name in refresh_background and any(completed.get(k,0)<generation for k in refresh_required):
                control.wait(timeout=.3);continue
            def lane(job):return 'positions' if job in ('db','positions','haggaPositions','polarPositions') else 'optional' if job in ('gathering','pois') else 'core'
            lane_busy=any(lane(job)==lane(name) for job in active_jobs)
            # Optional discovery yields its remote I/O between bounded batches;
            # it cannot hold database/native jobs behind a whole resource scan.
            if requested or ready:waiting_jobs.setdefault(name,time.monotonic())
            else:waiting_jobs.pop(name,None)
            peers=[k for k in waiting_jobs if lane(k)==lane(name)]
            first=min(peers,key=lambda k:waiting_jobs[k]) if peers else name
            resource=gathering_queue.next()
            if live_enabled and resource in gathering_queue.selected and resource not in gathering_queue.finished and lane(name)=='optional':first='gathering'
            if (not requested and not ready) or len(active_jobs)>=MAX_ACTIVE_JOBS or lane_busy or first!=name:
                control.wait(timeout=.3);continue
            waiting_jobs.pop(name,None)
            urgent_jobs.discard(name)
            active_jobs.add(name)
            with lock:state['activity']=sorted(active_jobs)
        started=time.monotonic()
        cancelled=False
        try:
            mode="positions" if name in ("db","positions","haggaPositions","polarPositions") else "optional" if name in ("gathering","pois") else "core"
            with atlas_process.priority(mode,ROOT/"io-budget",name):observe()
        except atlas_process.Cancelled:
            cancelled=True
        except Exception as e:
            with lock:state[name+'Error']=str(e)
        finally:
            with control:
                active_jobs.discard(name);completed[name]=max(generation,completed.get(name,0));last_finished=time.monotonic()
                # Expensive reads get at least as much idle time as work time.
                # A slow SSH read must never become a continuous launch loop.
                cooldown=0 if cancelled else min(5,last_finished-started) if name=="gathering" else last_finished-started
                with lock:
                    state['activity']=sorted(active_jobs)
                    if state['refreshing'] and all(completed.get(k,0)>=refresh_generation for k in refresh_required):
                        state['refreshing']=False
                        if not live_enabled:
                            state['frozenAt']=datetime.datetime.now(datetime.timezone.utc).isoformat();capture_static_files()
                    if not live_enabled and not active_jobs and not state['refreshing']:
                        state['stopping']=False;state['frozenAt']=datetime.datetime.now(datetime.timezone.utc).isoformat();capture_static_files()
                control.notify_all()

class Handler(BaseHTTPRequestHandler):
    def handle_one_request(self):
        try:super().handle_one_request()
        except (BrokenPipeError,ConnectionResetError,ConnectionAbortedError):self.close_connection=True

    def preference_user(self):
        user=self.headers.get('X-DST-Atlas-User','remote-legacy' if self.headers.get('X-DST-Atlas-Timing')=='remote' else 'local-host')
        if not re.fullmatch(r'[a-z0-9-]{8,100}',user):raise ValueError('Invalid preference identity')
        return user

    def player_markers_allowed(self):
        return self.headers.get('X-DST-Atlas-Players')=='allowed'

    def player_preferences(self,value):
        return atlas_players.viewer_preferences(value,Handler.player_markers_allowed(self))

    def preference_viewer(self,user):
        viewer=self.headers.get('X-DST-Atlas-Viewer','legacy')
        if viewer!='legacy' and not re.fullmatch(r'[A-Za-z0-9_-]{16,80}',viewer):raise ValueError('Invalid viewer')
        return user+':'+viewer

    def do_POST(self):
        global live_enabled,refresh_generation,refresh_required,refresh_background
        url=urllib.parse.urlsplit(self.path);host=self.headers.get('Host')
        if host not in (f'127.0.0.1:{self.server.server_port}',f'localhost:{self.server.server_port}') or urllib.parse.parse_qs(url.query).get('key')!=[KEY]:return self.send_error(403)
        if self.headers.get('Origin') not in (None,'http://'+host):return self.send_error(403)
        if self.headers.get('Content-Type','').split(';')[0]!='application/json':return self.send_error(415)
        try:
            length=int(self.headers.get('Content-Length','0'))
            if not 0<length<=(40960 if url.path=='/preferences' else 2048):raise ValueError()
            payload=json.loads(self.rfile.read(length))
            if not isinstance(payload,dict):raise ValueError()
        except Exception:return self.send_error(400)
        if self.headers.get('X-DST-Atlas-Timing')=='remote' and url.path in ('/live/stop','/refresh'):return self.send_error(403,'Only the local host can stop or refresh map collection')
        try:user=Handler.preference_user(self);viewer=Handler.preference_viewer(self,user)
        except ValueError:return self.send_error(400)
        if url.path=='/viewer':
            viewer=self.headers.get('X-DST-Atlas-Viewer','')
            if not re.fullmatch(r'[A-Za-z0-9_-]{16,80}',viewer) or payload.get('active') is not False:return self.send_error(400)
            with control:
                viewers.release(Handler.preference_viewer(self,user))
                sync_viewer_demand()
                if not viewers.active() and not state['refreshing'] and not any(completed.get(job,0)<refresh_generation for job in refresh_background):
                    for job in active_jobs:atlas_process.cancel_job(job)
                control.notify_all()
            body=b'{}'
            self.send_response(200);self.send_header('Content-Type','application/json');self.send_header('Content-Length',str(len(body)));self.end_headers();self.wfile.write(body);return
        if url.path=='/preferences':
            try:
                with control:
                    change_timing=payload.pop('changeTiming',False)
                    if type(change_timing) is not bool:raise ValueError('Invalid timing request')
                    change_timing=change_timing and self.headers.get('X-DST-Atlas-Timing')!='remote'
                    if not change_timing:
                        payload['refreshSeconds']=state['refreshSeconds']
                    previous=atlas_preferences.load_user(PREFERENCES_ROOT,user) or {}
                    preferences=atlas_preferences.save_user(PREFERENCES_ROOT,user,Handler.player_preferences(self,payload))
                    if change_timing:
                        atlas_preferences.save_refresh_seconds(PREFERENCES_ROOT,preferences['refreshSeconds'])
                        with lock:state['refreshSeconds']=preferences['refreshSeconds']
                    if self.headers.get('X-DST-Atlas-Viewer'):touch_viewer(viewer,preferences)
                    added=set(preferences['layers'])-set(previous.get('layers',[]))
                    target='pois' if any(v.startswith('poi:') and not v.startswith('poi:resource:') for v in added) else None
                    if target:
                        urgent_jobs.add(target);waiting_jobs[target]=0
                    control.notify_all()
                body=json.dumps(preferences).encode()
            except ValueError:return self.send_error(400,'Invalid map selections')
            self.send_response(200);self.send_header('Content-Type','application/json');self.send_header('Content-Length',str(len(body)));self.send_header('Cache-Control','no-store');self.end_headers();self.wfile.write(body);return
        if url.path not in ('/live/start','/live/stop','/refresh'):return self.send_error(404)
        if self.headers.get('X-DST-Atlas-Timing')=='remote' and url.path!='/live/start':return self.send_error(403,'Only the local host can stop or refresh map collection')
        touch_viewer(viewer,Handler.player_preferences(self,atlas_preferences.load_user(PREFERENCES_ROOT,user)))
        with control:
            if url.path=='/live/start':
                if state['stopping'] or (active_jobs-{'gathering'}) and not live_enabled:return self.send_error(409,'Map collection is stopping')
                try:atlas_live.save(PREFERENCES_ROOT,True)
                except OSError:return self.send_error(500,'Could not save the Live preference. Please retry.')
                atlas_process.reset()
                if not live_enabled:
                    # A new Live session bypasses the previous scan's idle cooldown.
                    # Keep lane limits and normal recovery pauses for subsequent reads.
                    urgent_jobs.update(('db','positions','haggaPositions','native','haggaNative'))
                    with lock:state['liveStartedAt']=datetime.datetime.now(datetime.timezone.utc).isoformat()
                live_enabled=True
                with lock:state.update(live=True,stopping=False,refreshError=None)
            elif url.path=='/live/stop':
                try:atlas_live.save(PREFERENCES_ROOT,False)
                except OSError:return self.send_error(500,'Could not save the Live preference. Please retry.')
                live_enabled=False
                refresh_required=set()
                refresh_background=set()
                atlas_process.cancel()
                with lock:
                    state.update(live=False,refreshing=False,stopping=bool(active_jobs),frozenAt=datetime.datetime.now(datetime.timezone.utc).isoformat())
                    if not active_jobs:capture_static_files()
            else:
                if live_enabled or state['refreshing'] or (active_jobs-{'gathering'}):return self.send_error(409,'Wait for current collection to finish')
                atlas_process.reset()
                refresh_generation+=1;refresh_required={'db','native','positions','haggaNative','haggaPositions'}
                if polar_requested():refresh_required.update(('polarNative','polarPositions'))
                refresh_background={'bases','pois'} | ({'gathering'} if payload.get('gathering') else set())
                with lock:state.update(refreshing=True,refreshError=None)
                deadline=threading.Timer(SNAPSHOT_TIMEOUT,expire_snapshot,args=(refresh_generation,))
                deadline.daemon=True;deadline.start()
            control.notify_all()
            with lock:body=json.dumps({'live':state['live'],'refreshing':state['refreshing'],'stopping':state['stopping']}).encode()
        self.send_response(200);self.send_header('Content-Type','application/json');self.send_header('Content-Length',str(len(body)));self.send_header('Cache-Control','no-store');self.end_headers();self.wfile.write(body)

    def do_GET(self):
        global marker_icon_body
        url=urllib.parse.urlsplit(self.path)
        if self.headers.get('Host') not in (f'127.0.0.1:{self.server.server_port}',f'localhost:{self.server.server_port}'):
            return self.send_error(403)
        if urllib.parse.parse_qs(url.query).get('key')!=[KEY]:return self.send_error(403)
        try:user=Handler.preference_user(self);viewer=Handler.preference_viewer(self,user)
        except ValueError:return self.send_error(400)
        if url.path=='/preferences':
            preferences=Handler.player_preferences(self,atlas_preferences.load_user(PREFERENCES_ROOT,user))
            if preferences:preferences={**preferences,'refreshSeconds':state['refreshSeconds']}
            body=json.dumps(preferences).encode();mime='application/json'
        elif url.path=='/polar-catalog':
            body=(ROOT/'polar-static-catalog.json').read_bytes();mime='application/json'
        elif url.path=='/marker-icons':
            with marker_icon_lock:
                if marker_icon_body is None:marker_icon_body=json.dumps(atlas_assets.marker_icons(ASSET_ROOT,ROOT/'icons')).encode()
                body=marker_icon_body
            mime='application/json'
        elif url.path=='/collection-status':
            # Settings can inspect collection without creating viewer demand.
            with lock:body=json.dumps({key:state.get(key) for key in ('live','refreshing','stopping','activity','refreshSeconds','refreshError')}).encode()
            mime='application/json'
        elif url.path=='/state':
            with control:
                preferences=viewers.preferences[viewer] if viewer in viewers.preferences else atlas_preferences.load_user(PREFERENCES_ROOT,user)
                touch_viewer(viewer,Handler.player_preferences(self,preferences))
            with lock:body=json.dumps(atlas_players.public_state({**state,'canSeePlayers':Handler.player_markers_allowed(self),'preferenceScope':user,'canControlTiming':self.headers.get('X-DST-Atlas-Timing')!='remote','canControlCollection':self.headers.get('X-DST-Atlas-Timing')!='remote','canStartCollection':True},Handler.player_markers_allowed(self))).encode()
            mime='application/json'
        elif url.path in ['/gathering','/gathering/HaggaBasin','/gathering/PolarCap_1']:
            try:body=json.dumps(gathering_metadata(url.path.split('/')[2] if url.path.count('/')==2 else 'DeepDesert')).encode()
            except Exception:body=json.dumps({'counts':{},'unavailable':True}).encode()
            mime='application/json'
        elif re.fullmatch(r'/gathering/(DeepDesert|HaggaBasin|PolarCap_1)/[A-Za-z]+',url.path):
            try:
                region=url.path.split('/')[2];manifest=gathering_metadata(region);kind=url.path.rsplit('/',1)[1];folder=REGIONS[region].folder
                if kind not in manifest['counts']:return self.send_error(404)
                body=(folder/'gathering-data'/manifest['version']/(kind+'.json')).read_bytes()
            except Exception:return self.send_error(503)
            mime='application/json'
        elif url.path=='/pois' and not state.get('live') and not state.get('refreshing'):
            body=json.dumps(static_pois).encode();mime='application/json'
        elif url.path=='/pois':
            items=[];sources=[]
            for region,folder in [('DeepDesert',ROOT),('HaggaBasin',ROOT/'hagga')]:
                try:
                    value=json.loads((folder/'native-pois-current.json').read_text())
                    context=json.loads((folder/'runtime-context.json').read_text())
                    age=(datetime.datetime.now(datetime.timezone.utc)-datetime.datetime.fromisoformat(value['capturedAt'])).total_seconds()
                    if value['pid']!=context['pid'] or str(value['startTime'])!=str(context['startTime']) or not 0<=age<120:raise ValueError('Expired map point actor read')
                    items.extend(value['items']);sources.append({k:value[k] for k in ['pid','startTime','capturedAt']})
                except Exception:items.extend(v for v in static_pois.get('items',[]) if v.get('map')==region)
            body=json.dumps({'items':items,'sources':sources}).encode();mime='application/json'
        elif re.fullmatch(r'/bases/[0-9]{1,20}\.(svg|json)',url.path):
            name=url.path.rsplit('/',1)[1]
            target=SNAPSHOT_ROOT/'bases'/name
            if not target.is_file():return self.send_error(404)
            body=target.read_bytes();mime='application/json' if name.endswith('.json') else 'image/svg+xml'
        elif re.fullmatch(r'/icons/[a-z0-9-]+\.(svg|png|webp)',url.path):
            name=url.path.rsplit('/',1)[1]
            if name.startswith('poi-'):
                target=REPO/'webui/dist/wickmaps'/name[4:]
                if not target.is_file():target=REPO.parent/'webui/public/wickmaps'/name[4:]
            else:target=atlas_assets.icon_path(name,ASSET_ROOT,ROOT/'icons')
            if target is None or not target.is_file():return self.send_error(404)
            body=target.read_bytes();mime={'.svg':'image/svg+xml','.png':'image/png','.webp':'image/webp'}[target.suffix]
        elif url.path=='/':body=(ROOT/'index.html').read_bytes();mime='text/html; charset=utf-8'
        else:return self.send_error(404)
        cache_control='private, no-cache' if url.path in ('/marker-icons','/polar-catalog') or url.path.startswith('/icons/') else 'no-store'
        etag='"'+hashlib.sha256(body).hexdigest()+'"'
        if self.headers.get('If-None-Match')==etag:
            self.send_response(304);self.send_header('ETag',etag);self.send_header('Cache-Control',cache_control);self.end_headers();return
        compressed=False
        if mime=='application/json' and len(body)>1024 and 'gzip' in self.headers.get('Accept-Encoding',''):
            with wire_lock:
                entry=wire_cache.get(url.path)
                if not entry or entry[0]!=etag:
                    entry=(etag,gzip.compress(body,compresslevel=3,mtime=0));wire_cache[url.path]=entry
                    if len(wire_cache)>80:wire_cache.pop(next(iter(wire_cache)))
                body=entry[1]
            compressed=True
        self.send_response(200);self.send_header('Content-Type',mime);self.send_header('Content-Length',str(len(body)));self.send_header('Cache-Control',cache_control);self.send_header('ETag',etag);self.send_header('Vary','Accept-Encoding');self.send_header('X-Content-Type-Options','nosniff')
        if compressed:self.send_header('Content-Encoding','gzip')
        self.end_headers();self.wfile.write(body)
    def log_message(self,*args):pass

if __name__=='__main__':
    host_guard=atlas_lifecycle.from_environment()
    port=int(os.environ.get('DST_ATLAS_PORT','0'))
    if not 0<=port<=65535:raise ValueError('Invalid local atlas port')
    server=ThreadingHTTPServer(('127.0.0.1',port),Handler)
    for name,observer in [('db',collect_once),('native',collect_native_once),('positions',collect_worms_once),('haggaNative',lambda:collect_native_once('HaggaBasin')),('haggaPositions',lambda:collect_worms_once('HaggaBasin')),('polarNative',lambda:collect_native_once(POLAR)),('polarPositions',lambda:collect_worms_once(POLAR)),('bases',collect_base_models_once),('pois',collect_pois_once),('gathering',collect_gathering_once)]:
        threading.Thread(target=collection_worker,args=(name,observer),daemon=True).start()
    import os
    (ROOT/'ready.json').write_text(json.dumps({'pid':os.getpid(),'url':f'http://127.0.0.1:{server.server_port}/?key='+KEY,'readOnly':True}),encoding='utf-8')
    def watch_backend():
        global live_enabled
        try:
            if host_guard.wait_for_exit(stop):
                try:
                    with control:
                        live_enabled=False
                        with lock:
                            state.update(live=False,refreshing=False,stopping=False,frozenAt=datetime.datetime.now(datetime.timezone.utc).isoformat())
                            capture_static_files()
                finally:
                    stop.set()
                    with control:control.notify_all()
                    server.shutdown()
        finally:host_guard.close()
    if host_guard:threading.Thread(target=watch_backend,daemon=True).start()
    try:server.serve_forever()
    finally:stop.set();atlas_process.cancel();server.server_close()

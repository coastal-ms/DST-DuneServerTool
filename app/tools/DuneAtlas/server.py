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
PARALLEL_MAPS=bool(os.environ.get('DST_MAP_ROOT'))
for region in ('DeepDesert','HaggaBasin'):
    runtime=REGIONS[region]
    try:
        cached_native=json.loads((runtime.folder/'native-snapshot-current.json').read_text())
        current_context=json.loads((runtime.folder/'runtime-context.json').read_text())
        age=(datetime.datetime.now(datetime.timezone.utc)-datetime.datetime.fromisoformat(cached_native['capturedAt'])).total_seconds()
        if 0<=age<180 and atlas_checkpoint.same(cached_native,current_context):
            state[runtime.native]=cached_native
    except (OSError,KeyError,TypeError,ValueError):
        pass
legacy_roots=[ROOT]
if ROOT.parent.name=='runtimes':legacy_roots+=sorted(ROOT.parent.iterdir())[:32]
history_frames,storm_profiles=atlas_history.load(SNAPSHOT_ROOT,legacy_roots)
storm_starts=atlas_history.load_starts(SNAPSHOT_ROOT)
state['stormStarts']=storm_starts
storm_history=deque(history_frames,maxlen=751)
state['stormHistory']=list(storm_history)
state['stormProfiles']=storm_profiles
try:state['baseModels']=json.loads((ROOT/'base-models-current.json').read_text())
except (FileNotFoundError,ValueError):pass
active_player_regions=set()
watched_regions=frozenset()
map_jobs={job:region for region,runtime in REGIONS.items()
          for job in (runtime.native,runtime.positions)}
wire_cache={}
wire_lock=threading.RLock()
lock=threading.RLock()
stop=threading.Event()

database_pipe=atlas_process.SnapshotConnection()
COLLECT_SQL=(ROOT/'collect.sql').read_text(encoding='utf-8-sig') if atlas_process.guest_adapter() else None

map_servers={'HaggaBasin':'Survival_1','DeepDesert':'DeepDesert_1',POLAR:POLAR}
rescanned_processes={}
native_targets={}

def map_availability(snapshot):
    servers = snapshot.get('servers')
    if not servers:
        return {}
    result = {}
    for region, server in map_servers.items():
        matching = [row for row in servers if row.get('map') == server]
        if any(row.get('alive') and row.get('ready') for row in matching):
            result[region] = 'ready'
        elif any(row.get('alive') for row in matching):
            result[region] = 'starting'
        else:
            result[region] = 'unloaded'
    return result

def paused_regions():
    return {region for region, status in state['mapAvailability'].items() if status in ('unloaded','starting')}

def update_map_availability(snapshot, value):
    availability = map_availability(snapshot)
    previous = state['mapAvailability']
    with lock:
        state.update(connected=True,error=None,snapshot=snapshot,queryMs=value['durationMs'],
                     mapAvailability=availability)
        for region in paused_regions():
            runtime = REGIONS[region]
            state.update({runtime.feed: None, runtime.feed_error: None, runtime.native_error: None})
            motion_windows.pop(runtime.feed,None)
    for region in paused_regions():
        if previous.get(region) in ('unloaded','starting'):
            continue
        runtime = REGIONS[region]
        warming.pop(runtime.native,None)
        warm_finished.pop(runtime.native,None)
        pending_places.discard(region)
        pending_vehicles.discard(region)
        for job in (runtime.native,runtime.positions):
            atlas_process.cancel_job(job)
        if active_gathering_region == region:
            atlas_process.cancel_job('gathering')
    for region,status in availability.items():
        if status != 'ready' or previous.get(region) not in ('unloaded','starting'):
            continue
        runtime = REGIONS[region]
        urgent_jobs.update((runtime.native,runtime.positions,'pois','gathering','actors'))
        waiting_jobs[runtime.native]=0
        gathering_queue.reset_world(region)

def ready_servers(snapshot):
    return {s['map'] for s in (snapshot or {}).get('servers',[]) if s.get('alive') and s.get('ready')}

def queue_ready_maps(previous,snapshot):
    # Startup discovery can run before the map has loaded actors. Repeat
    # once on the ready edge even when a different region is on screen.
    became_ready=ready_servers(snapshot)-ready_servers(previous)
    for region,server in map_servers.items():
        job=REGIONS[region].native
        if server in became_ready and job in warm_finished:
            warming[job]=warm_finished[job]
            urgent_jobs.add(job)
            if region in watched_regions:
                pending_vehicles.add(region)
                urgent_jobs.add('actors')

def collect_once():
    started=time.monotonic()
    try:
        adapter=atlas_process.guest_adapter()
        if adapter:
            snapshot=database_pipe.snapshot(adapter,COLLECT_SQL)
            value={'durationMs':round((time.monotonic()-started)*1000)}
        else:
            result=atlas_process.run(['pwsh','-NoProfile','-File',str(ROOT/'query.ps1'),'-SqlFile',str(ROOT/'collect.sql'),'-OutputFile',str(ROOT/'latest-query.json')],capture_output=True,text=True,timeout=35,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
            if result.returncode: raise RuntimeError('Database snapshot failed; see private collector log')
            value=json.loads((ROOT/'latest-query.json').read_text(encoding='utf-8-sig'))
            snapshot=json.loads(value['rows'][0][0])
        names = (adapter.partition_names() if adapter and hasattr(adapter, 'partition_names')
                 else value.get('partitionNames', {}))
        for partition in snapshot.get('partitions', []):
            name = names.get(str(partition['partition']))
            if isinstance(name, str) and name.strip():
                partition['label'] = name
        if snapshot['readOnly']!='on': raise RuntimeError('Read-only transaction was not confirmed')
        with control:
            previous=state.get('snapshot')
            update_map_availability(snapshot,value)
            if PARALLEL_MAPS:queue_ready_maps(previous,snapshot)
            # A newly online player should not wait for the next native period.
            # Reuse the existing discovery job, only when the roster changes.
            if PARALLEL_MAPS and previous:
                # A newly spawned or transferred vehicle should not wait for
                # a complete round of optional scans. Queue only its map.
                def vehicle_ids(frame,region):
                    return {v.get('id') for v in frame.get('vehicles',[]) if v.get('map')==region}
                for region in watched_regions:
                    if vehicle_ids(snapshot,region)-vehicle_ids(previous,region):
                        pending_vehicles.add(region)
                        urgent_jobs.add('actors')
            for region in active_player_regions:
                wanted=atlas_players.roster(snapshot,region,partition=native_targets.get(region))
                before=atlas_players.roster(previous,region,partition=native_targets.get(region))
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
    if region==POLAR and not polar_ready() and native_key not in warming and native_key not in warm_finished:return
    started=time.monotonic()
    try:
        with lock:previous=state.get(native_key)
        partition=native_targets.get(region)
        value=atlas_runtime.collect_native(folder) if partition is None else atlas_runtime.collect_native(folder,partition=partition)
        # Bootstrap may find only class defaults. Re-reading those same
        # addresses cannot discover the instances created later in startup.
        identity=(value.get('pid'),value.get('startTime'))
        systems={s['name'] for s in value.get('systems',[])}
        incomplete='ResourceFieldSubsystem' not in systems or (region!=POLAR and 'SandwormSubsystem' not in systems)
        if (PARALLEL_MAPS and incomplete and map_servers[region] in ready_servers(state.get('snapshot'))
                and rescanned_processes.get(region)!=identity):
            args=(partition,) if partition is not None else ()
            if not atlas_runtime.execute(folder,'discover-runtime.py',300,*args):
                raise RuntimeError('Map discovery failed after startup')
            value=atlas_runtime.collect_native(folder) if partition is None else atlas_runtime.collect_native(folder,partition=partition)
            rescanned_processes[region]=identity
        # Retain validated candidates through an upgrade until discovery
        # supplies the next list. Every fast read rechecks each entity.
        if (PARALLEL_MAPS and previous and previous.get('vehicles') and not value.get('vehicles')
                and (previous.get('pid'),previous.get('startTime'))==identity
                and not (folder/'vehicle-actor-cache.json').exists()):
            value['vehicles']=previous['vehicles']
        if region in active_player_regions:
            with lock:
                snapshot=state.get('snapshot') or {}
                old_feed=state.get(feed_key) or {}
            wanted=atlas_players.roster(snapshot,region,partition=value.get('partition'))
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
        with lock:
            if region != POLAR and value.get('observedStormStarts') and partition is None:
                previous_starts=storm_starts.get(region,[])
                observed_starts=atlas_history.merge_starts(previous_starts,value['observedStormStarts'])
                if observed_starts!=previous_starts:
                    storm_starts[region]=observed_starts
                    atlas_history.save_starts(SNAPSHOT_ROOT,storm_starts)
            if native_targets.get(region)!=partition:return
            state.update({native_key:value,error_key:None,"stormProfiles":dict(storm_profiles),"stormStarts":dict(storm_starts)})
        if region!=POLAR or PARALLEL_MAPS:atlas_checkpoint.save(SNAPSHOT_ROOT,ROOT,region,value,native=True)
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
# Two prior fixes per running map, never persisted or exposed as a history API.
motion_windows={}
def remember_motion(key,previous,current):
    identity=('pid','startTime')
    frames=motion_windows.get(key,())
    if not frames or previous is not frames[-1] or any(previous.get(k)!=current.get(k) for k in identity):
        frames=()
    motion_windows[key]=(*frames[-2:],current)

def recent_motion(feed,frames,players):
    if not feed or len(frames)<2 or frames[-1] is not feed:return feed
    result=dict(feed)
    for layer in ('players','vehicles','items','storms'):
        if layer=='players' and not players:continue
        if not feed.get(layer):continue
        key='entityId' if layer in ('players','vehicles') else 'id'
        earlier=[(f['capturedAt'],{row[key]:row.get('location') for row in f.get(layer,[]) if key in row}) for f in frames[:-1]]
        rows=[]
        for row in feed[layer]:
            trail=[]
            for stamp,index in earlier:
                location=index.get(row.get(key))
                if location:trail.append([stamp,*location[:2]])
                else:trail.clear()
            rows.append({**row,'trail':trail} if trail else row)
        result[layer]=rows
    return result

def collect_worms_once(region="DeepDesert"):
    folder,native_key,feed_key,error_key,_,_=REGIONS[region]
    if region==POLAR and native_key not in warm_finished and not polar_ready():return
    if region not in worm_readers:
        import importlib.util
        spec=importlib.util.spec_from_file_location('worm_fast',ROOT/'worm-fast.py');module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module);reader=module.WormReader(folder)
        worm_readers[region]=reader
    reader=worm_readers[region]
    native=None
    started=time.monotonic()
    try:
        with lock: native=state.get(native_key)
        if not native:raise ValueError('Waiting for native discovery')
        with lock:snapshot=state.get('snapshot') or {};previous_feed=state.get(feed_key) or {}
        player_enabled=region in active_player_regions
        roster=atlas_players.roster(snapshot,region,partition=native.get('partition'))
        worm_error=None
        try:
            feed=reader.read(native,player_roster=roster,player_enabled=player_enabled)
        except ValueError as exc:
            if 'worm' not in str(exc).lower():raise
            # Territory changes invalidate worm addresses only. Keep the
            # independent, validated player, vehicle and weather positions.
            worm_error=str(exc)
            feed=reader.read({**native,'systems':[]},player_roster=roster,player_enabled=player_enabled)
            with control:
                urgent_jobs.add(native_key)
                control.notify_all()
        if native.get('partition'):feed['partition']=native['partition']
        if region!=POLAR and (worm_error or not any(s.get('name')=='SandwormSubsystem' for s in native.get('systems',[]))):
            feed['wormsPending']=True
        if feed.get('playerRefreshNeeded') and not previous_feed.get('playerRefreshNeeded'):
            with control:urgent_jobs.add(native_key);control.notify_all()
        if region!=POLAR and feed.get('storms'):
            observed={'map':region,'partition':feed.get('partition'),'pid':feed['pid'],'startTime':feed.get('startTime'),'capturedAt':feed['capturedAt'],'storms':feed['storms']}
            with lock:
                storm_history.append(observed)
                retained=atlas_history.compact(storm_history)
                storm_history.clear();storm_history.extend(retained)
                # The slower native job checkpoints storm history.
        with lock:
            if PARALLEL_MAPS:
                # A process can change while a read is in flight.
                active=state.get(native_key) or {}
                if any(active.get(k)!=native.get(k) for k in ('pid','startTime')):return
                remember_motion(feed_key,previous_feed,feed)
            target=native_targets.get(region)
            if target is not None and feed.get('partition')!=target:return
            state.update({feed_key:feed,error_key:worm_error,"stormHistory":list(storm_history)})
        # Live coordinates stay in memory. Discovery checkpoints remain independent.
    except atlas_process.Cancelled:
        raise
    except Exception as e:
        # Keep the last timestamped reading through a transient failure. The
        # viewer still expires stale observations; a failed read is not zero.
        with lock:state.update({error_key:str(e)})
        if ('changed' in str(e) or 'Waiting for' in str(e)) and PARALLEL_MAPS and native:
            # Re-read the map after startup changes its territory list.
            # The scheduler coalesces retries and enforces the minimum period.
            with control:
                urgent_jobs.add(native_key)
                control.notify_all()

def collect_actor_caches():
    # Only one background worker per host. Refresh one cache per pass
    # so a busy region cannot monopolize all of the optional work.
    global actor_cursor
    # Give newly watched maps a first vehicle pass before rotating
    # through the slower rediscovery work. The cache checks PID and age.
    with control:
        pending=[(region,'vehicle') for region in REGIONS if region in pending_vehicles]
    slots=[(region,kind) for kind in ('vehicle','event') for region in REGIONS]
    for i in range(len(pending)+len(slots)):
        if i<len(pending):
            region,kind=pending[i]
            with control:pending_vehicles.discard(region)
        else:
            region,kind=slots[actor_cursor%len(slots)]
            actor_cursor+=1
            if (region,kind) in pending:continue
        if PARALLEL_MAPS and region not in watched_regions and not state['refreshing']:continue
        if region in paused_regions():continue
        if region==POLAR and not polar_ready():continue
        runtime=REGIONS[region]
        with lock:frame=state.get(runtime.native)
        if not frame:
            if PARALLEL_MAPS and kind=='vehicle' and region in watched_regions:
                with control:pending_vehicles.add(region)
            continue
        if atlas_runtime.refresh_actor_cache(runtime.folder,frame,kind):
            with control:
                urgent_jobs.add(runtime.native)
                if pending_vehicles:urgent_jobs.add('actors')
                control.notify_all()
            return

actor_cursor=0
pending_vehicles=set()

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
        region='HaggaBasin' if folder.name=='hagga' else 'DeepDesert'
        with control:
            if PARALLEL_MAPS and live_enabled and region not in watched_regions and region not in pending_places:continue
            if region in paused_regions():continue
            identity=warm_finished.get(REGIONS[region].native)
        with lock:
            state['poiReading']={'map':region,'partition':native_targets.get(region)}
        try:
            atlas_runtime.collect_pois(folder,ROOT)
            with lock:state['placesUpdatedAt']=time.monotonic()
        except atlas_process.Cancelled:raise
        except Exception:errors[region]='Map point discovery unavailable'
        finally:
            with lock:state.pop('poiReading',None)
        with control:
            if identity==warm_finished.get(REGIONS[region].native):pending_places.discard(region)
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
    # Never start a costly resource scan for a hidden category. Keep its
    # previous snapshot and refresh it on selection if it has expired.
    global active_gathering_region
    with control:
        key=gathering_queue.next(selected_only=True,excluded_regions=paused_regions())
        if not key:return
        region,kind=key;folder=REGIONS[region].folder
        if region==POLAR and not state.get('polarFeed'):return
        active_gathering_region=region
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
    finally:
        with control:active_gathering_region=None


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
active_gathering_region=None
state['mapAvailability']={}
state['mapsDisabled']=atlas_live.disabled(PREFERENCES_ROOT)
live_enabled=not state['mapsDisabled'] and atlas_live.load(PREFERENCES_ROOT)
viewers=atlas_viewers.Leases()

def polar_requested():
    return any(p and p.get('region')==POLAR for p in viewers.selections())

def polar_ready():
    return polar_requested() and any(
        row['map']==POLAR and row['alive'] and row['ready']
        for row in ((state.get('snapshot') or {}).get('servers') or [])
    )

def refresh_native_targets(selections):
    snapshot=state.get('snapshot') or {}
    for region,runtime in REGIONS.items():
        configured={row['partition'] for row in snapshot.get('partitions',[])
                    if row['server']==map_servers[region]}
        requested={p.get('partition') for p in selections if p.get('region')==region}
        choices=configured.intersection(requested)
        old=native_targets.get(region)
        target=(old if old in choices else min(choices or configured)) if len(configured)>1 else None
        if target==old:continue
        if target is None:native_targets.pop(region,None)
        else:native_targets[region]=target
        urgent_jobs.update((runtime.native,runtime.positions))
        waiting_jobs[runtime.native]=0

def sync_viewer_demand():
    global active_player_regions,watched_regions
    selections=viewers.selections()
    refresh_native_targets(selections)
    # Map demand is independent of the permission to see player markers.
    regions={p.get('region','DeepDesert') for p in selections}
    if len(selections)<len(viewers.viewers):regions.add('DeepDesert')
    regions.intersection_update(REGIONS)
    if PARALLEL_MAPS:
        for region in regions-watched_regions:
            runtime=REGIONS[region]
            urgent_jobs.update((runtime.native,runtime.positions))
            waiting_jobs[runtime.native]=0
            if region!=POLAR:urgent_jobs.add('pois')
        pending_vehicles.intersection_update(regions)
        pending_vehicles.update(regions-watched_regions)
        if pending_vehicles:urgent_jobs.add('actors')
    watched_regions=frozenset(regions)
    selected=atlas_players.requested_regions(selections)
    for region in selected-active_player_regions:
        job=REGIONS[region].native
        urgent_jobs.add(job);waiting_jobs[job]=0
    active_player_regions=selected
    previous=set(gathering_queue.selected)
    gathering_queue.update_many(selections)
    if gathering_queue.selected-previous:
        urgent_jobs.add('gathering');waiting_jobs['gathering']=0

def touch_viewer(viewer='legacy',preferences=None):
    with control:
        if state['mapsDisabled']:return
        was_watching=viewers.active()
        viewers.touch(viewer,preferences)
        if not was_watching and live_enabled:
            # Re-entry must not inherit a cancelled discovery's long cooldown.
            urgent_jobs.update(('db','positions','haggaPositions','native','haggaNative'))
            selected=REGIONS.get((preferences or {}).get('region'), REGIONS['DeepDesert']).native
            waiting_jobs[selected]=0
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
# One bounded batch per game process, including after a guest helper upgrade.
# The existing worker owns discovery, so a viewer can share an in-flight job.
# Start delivering cached identities immediately. The first bounded read
# validates them again and will request rediscovery on a mismatch.
warming={}
pending_places=set()
warm_attempts={}
warm_finished={}
recovered=set()
if PARALLEL_MAPS:
    for region,runtime in REGIONS.items():
        frame=state.get(runtime.native) or {}
        if frame.get('pid') and frame.get('startTime'):
            recovered.add(runtime.native)

def running_maps(proc=Path('/proc')):
    result={}
    for entry in proc.iterdir():
        if not entry.name.isdecimal():continue
        try:
            if 'DuneSandboxServer' not in os.readlink(entry/'exe'):continue
            args=(entry/'cmdline').read_bytes()
            started=(entry/'stat').read_text().rsplit(')',1)[1].split()[19]
            for token,region in ((b'DeepDesert_1','DeepDesert'),(b'Survival_1','HaggaBasin'),(b'PolarCap_1',POLAR)):
                if token in args:
                    result[region]=(int(entry.name),started)
                    break
        except (OSError,IndexError,ValueError):continue
    return result

def queue_startup(processes,now):
    with control:
        if not live_enabled or state['mapsDisabled']:return
        for region,runtime in REGIONS.items():
            job=runtime.native
            identity=None if region in paused_regions() else processes.get(region)
            feed=state.get(runtime.feed)
            if feed and (feed.get('pid'),str(feed.get('startTime')))!=identity:
                with lock:
                    if state.get(runtime.feed) is feed:
                        state[runtime.feed]=None
                        state[runtime.feed_error]='Waiting for current map process' if identity else None
            if job in active_jobs or (job in warming and warming[job]==identity):continue
            if identity!=warm_finished.get(job):warm_finished.pop(job,None)
            if not identity:
                pending_places.discard(region)
                warming.pop(job,None)
                continue
            if identity==warm_finished.get(job):continue
            last,count,due=warm_attempts.get(job,(None,0,0))
            if last!=identity:count=0
            elif count>=3 or now<due:continue
            if job in recovered:
                recovered.discard(job)
                frame=state.get(job) or {}
                if (frame.get('pid'),str(frame.get('startTime')))==identity:
                    warm_finished[job]=identity
                    urgent_jobs.add(runtime.positions)
            warming[job]=identity
            urgent_jobs.add(job)
        control.notify_all()

def continuous_jobs():
    if not live_enabled or state['mapsDisabled'] or not PARALLEL_MAPS:return set()
    jobs=set()
    if pending_places:jobs.add('pois')
    if warming or warm_finished:jobs.add('db')
    for native in warm_finished:
        runtime=REGIONS[map_jobs[native]]
        jobs.add(runtime.positions)
        # Reacquire changed identities even when nobody has the page open.
        if state.get(runtime.feed_error):jobs.add(native)
    return jobs

def startup_worker():
    while not stop.is_set():
        if live_enabled and not state['mapsDisabled']:
            try:queue_startup(running_maps(),time.monotonic())
            except OSError:pass
        stop.wait(15)

def next_warm_job():
    preferred=(saved_preferences.get('region'), 'DeepDesert','HaggaBasin',POLAR)
    jobs=[REGIONS[r].native for r in preferred if r in REGIONS and REGIONS[r].native in warming]
    return next((j for j in jobs if map_jobs[j] in watched_regions),jobs[0] if jobs else None)

def finish_warm_job(job,now):
    identity=warming.pop(job,None)
    if not identity:return
    frame=state.get(job) or {}
    if not state.get(REGIONS[map_jobs[job]].native_error) and (frame.get('pid'),str(frame.get('startTime')))==identity:
        warm_finished[job]=identity
        if map_jobs[job]!=POLAR:pending_places.add(map_jobs[job])
        warm_attempts.pop(job,None)
    else:
        previous,count,_=warm_attempts.get(job,(None,0,0))
        warm_attempts[job]=(identity,count+1 if identity==previous else 1,now+30)

# Database snapshots may take seconds. Never queue a position read behind SQL.
MAX_ACTIVE_JOBS=7
JOB_PERIODS={'actors':5,'db':10,'native':15,'positions':3,'haggaNative':15,'haggaPositions':3,'polarNative':15,'polarPositions':3,'bases':60,'pois':60,'gathering':900}
saved_preferences=atlas_preferences.load(PREFERENCES_ROOT) or {}
saved_timing=atlas_preferences.load_timing(PREFERENCES_ROOT) or saved_preferences.get('refreshSeconds')
state['refreshSeconds']=saved_timing or (1 if PARALLEL_MAPS else 3)

def set_timing(seconds):
    global saved_timing
    if seconds!=saved_timing:
        atlas_preferences.save_timing(PREFERENCES_ROOT,seconds)
        saved_timing=seconds
    with lock:state['refreshSeconds']=seconds

def recover_timing(handler,user):
    # Older builds saved timing only in the account's preference file.
    # Only an authorized viewer may seed the shared collector interval.
    if saved_timing is None and handler.headers.get('X-DST-Atlas-Timing')=='local':
        previous=atlas_preferences.load_user(PREFERENCES_ROOT,user)
        if previous:set_timing(previous['refreshSeconds'])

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
    last_started=None
    last_session=None
    position=name in ('positions','haggaPositions','polarPositions')
    cooldown=0
    while not stop.is_set():
        with control:
            continuous=continuous_jobs()
            if state['mapsDisabled'] or (name not in continuous and not viewers.active() and not warming and not state['refreshing'] and not active_jobs
                    and all(completed.get(job,0)>=refresh_generation for job in refresh_background)):
                control.wait(timeout=5)
                continue
            generation=refresh_generation
            requested=name in (refresh_required|refresh_background) and completed.get(name,0)<generation
            watching=viewers.active()
            sync_viewer_demand()
            if not watching and not state['refreshing'] and not any(completed.get(job,0)<refresh_generation for job in refresh_background):
                for job in active_jobs-warming.keys()-continuous_jobs():atlas_process.cancel_job(job)
            # Keep position feeds on start-to-start cadence. Slow reads still
            # back off and never overlap or accumulate a catch-up queue.
            period=job_period(name)
            if PARALLEL_MAPS and name in ('actors','bases','pois'):period=max(period,{'actors':10,'bases':180,'pois':180}[name])
            if name=='db' and not watching and not requested:
                period=10 if any(s.get('alive') and not s.get('ready') for s in (state.get('snapshot') or {}).get('servers',[])) else 60
            due=0 if last_finished is None else (
                max(last_started+period,last_finished+cooldown) if position
                else last_finished+max(period,cooldown))
            remaining=due-time.monotonic()
            # Viewer churn cannot force repeated warm discovery or faster polling.
            urgent=name in urgent_jobs and (last_started is None or last_session!=state.get('liveStartedAt') or
                time.monotonic()-last_started>=min(period, 1 if position else 5))
            ready=live_enabled and watching and (urgent or remaining<=0)
            if PARALLEL_MAPS and not requested:
                if name in map_jobs:
                    ready=ready and map_jobs[name] in watched_regions
                elif name in ('actors','pois','gathering','bases'):
                    # Give first discovery priority, but don't starve optional
                    # updates if a requested server is offline.
                    ready=ready and not any(
                        (REGIONS[r].native in active_jobs or REGIONS[r].native in urgent_jobs)
                        and (r!=POLAR or polar_ready()) and not state.get(REGIONS[r].native)
                        for r in watched_regions)
            if name in ('polarNative','polarPositions'):
                ready=ready and polar_ready()
                requested=requested and completed.get('db',0)>=generation
                if name=='polarPositions':
                    ready=ready and bool(state.get('polarNative'))
                    requested=requested and completed.get('polarNative',0)>=generation
            if name in continuous and not requested:
                ready=name=='pois' or remaining<=0 or (urgent and last_started is None)
            if live_enabled and warming and not requested:
                if name in warming:
                    ready=name==next_warm_job() and not any(job in active_jobs for job in warming)
                elif name in ('actors','pois','gathering','bases'):
                    ready=False
            if name in map_jobs:
                if map_jobs[name] in paused_regions():ready=False
                if requested and completed.get('db',0)<generation:requested=False;ready=False
            dependency='haggaNative' if name=='haggaPositions' else 'native'
            if requested and name in ('positions','haggaPositions','pois','gathering') and (completed.get(dependency,0)<generation or completed.get('db',0)<generation):ready=False;requested=False
            if requested and name in refresh_background and any(completed.get(k,0)<generation for k in refresh_required):
                control.wait(timeout=.3);continue
            def lane(job):
                if PARALLEL_MAPS and job in ('positions','haggaPositions','polarPositions'):return job
                if PARALLEL_MAPS and job=='actors':return 'actors'
                if PARALLEL_MAPS and job=='bases':return 'optional'
                if PARALLEL_MAPS and job in ('native','haggaNative','polarNative'):return 'native'
                return 'database' if job=='db' else 'positions' if job in ('positions','haggaPositions','polarPositions') else 'optional' if job in ('gathering','pois') else 'core'
            lane_busy=any(lane(job)==lane(name) for job in active_jobs)
            # Optional discovery yields its remote I/O between bounded batches;
            # it cannot hold database/native jobs behind a whole resource scan.
            if requested or ready:waiting_jobs.setdefault(name,time.monotonic())
            else:waiting_jobs.pop(name,None)
            peers=[k for k in waiting_jobs if lane(k)==lane(name)]
            first=min(peers,key=lambda k:waiting_jobs[k]) if peers else name
            resource=gathering_queue.next(selected_only=True,excluded_regions=paused_regions()) if lane(name)=="optional" else None
            if live_enabled and resource in gathering_queue.selected and resource not in gathering_queue.finished and lane(name)=='optional' and not warming:first='gathering'
            if (not requested and not ready) or len(active_jobs)>=MAX_ACTIVE_JOBS or lane_busy or first!=name:
                wait=min(.3,remaining) if position and live_enabled and (watching or name in continuous) and remaining>0 else .3
                control.wait(timeout=wait);continue
            waiting_jobs.pop(name,None)
            last_session=state.get('liveStartedAt')
            urgent_jobs.discard(name)
            active_jobs.add(name)
            with lock:state['activity']=sorted(active_jobs)
        started=time.monotonic()
        cancelled=False
        try:
            mode="positions" if name in ("db","positions","haggaPositions","polarPositions") else "optional" if name in ("gathering","pois","actors") else "core"
            if PARALLEL_MAPS and live_enabled and name in ('native','haggaNative','polarNative'):
                mode="live-map"
            with atlas_process.priority(mode,ROOT/"io-budget",name):
                if map_jobs.get(name) not in paused_regions():observe()
        except atlas_process.Cancelled:
            cancelled=True
        except Exception as e:
            with lock:state[name+'Error']=str(e)
        finally:
            with control:
                active_jobs.discard(name);completed[name]=max(generation,completed.get(name,0));last_finished=time.monotonic()
                finish_warm_job(name,last_finished)
                last_started=started
                # Expensive reads get at least as much idle time as work time.
                # A slow SSH read must never become a continuous launch loop.
                cooldown=0 if cancelled or name=="actors" else min(5,last_finished-started) if name=="gathering" else last_finished-started
                if position:
                    # A late successful sample must not incur a second full
                    # read interval. Keep failure backoff and never overlap.
                    error=REGIONS[map_jobs[name]].feed_error
                    if cooldown<period or (PARALLEL_MAPS and not state.get(error)):cooldown=0
                with lock:
                    state['activity']=sorted(active_jobs)
                    if state['refreshing'] and all(completed.get(k,0)>=refresh_generation for k in refresh_required):
                        state['refreshing']=False
                        if not live_enabled:
                            state['frozenAt']=datetime.datetime.now(datetime.timezone.utc).isoformat();capture_static_files()
                    if not live_enabled and not active_jobs and not state['refreshing']:
                        state['stopping']=False;state['frozenAt']=datetime.datetime.now(datetime.timezone.utc).isoformat();capture_static_files()
                control.notify_all()

# The saved catalog can be several MB. Only short-lived encounters
# belong on the live feed. Preserve the complete snapshot for collectors.
location_lock=threading.Lock()
location_snapshot=None
location_sets=([],[])
def split_locations(snapshot):
    global location_snapshot,location_sets
    with location_lock:
        if snapshot is not location_snapshot:
            live,saved=[],[]
            for point in (snapshot or {}).get('locations') or []:
                (live if point.get('type')=='SmallShipwreckSite' else saved).append(point)
            location_snapshot=snapshot
            location_sets=live,saved
        return location_sets

def live_response(frame,allowed):
    snapshot=frame.get('snapshot')
    if PARALLEL_MAPS and snapshot:
        frame={**frame,'snapshot':{**snapshot,'locations':split_locations(snapshot)[0]}}
    return atlas_players.public_state(frame,allowed)

def point_response(points):
    if PARALLEL_MAPS:
        with lock:snapshot=state.get('snapshot')
        # The places catalog is shared, so never include private player data.
        points={**points,'savedLocations':atlas_players.public_state(split_locations(snapshot)[1],False)}
    return json.dumps(points).encode()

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
                    for job in active_jobs-warming.keys()-continuous_jobs():atlas_process.cancel_job(job)
                control.notify_all()
            body=b'{}'
            self.send_response(200);self.send_header('Content-Type','application/json');self.send_header('Content-Length',str(len(body)));self.end_headers();self.wfile.write(body);return
        if url.path=='/preferences':
            try:
                with control:
                    recover_timing(self,user)
                    change_timing=self.headers.get('X-DST-Atlas-Timing')!='remote' and 'refreshSeconds' in payload
                    if not change_timing:
                        payload['refreshSeconds']=state.get('refreshSeconds',3)
                    previous=atlas_preferences.load_user(PREFERENCES_ROOT,user) or {}
                    preferences=Handler.player_preferences(self,atlas_preferences.save_user(PREFERENCES_ROOT,user,Handler.player_preferences(self,payload)))
                    if user=='local-host':atlas_preferences.save(PREFERENCES_ROOT,preferences)
                    if change_timing:set_timing(preferences['refreshSeconds'])
                    if self.headers.get('X-DST-Atlas-Viewer'):touch_viewer(viewer,preferences)
                    previous_layers=previous.get('layersByRegion',{}).get(preferences['region'])
                    if previous_layers is None:previous_layers=previous.get('layers',[]) if previous.get('region')==preferences['region'] else []
                    added=set(preferences['layers'])-set(previous_layers)
                    target='pois' if any(v.startswith('poi:') and not v.startswith('poi:resource:') for v in added) else None
                    if target:
                        urgent_jobs.add(target);waiting_jobs[target]=0
                    control.notify_all()
                body=json.dumps(preferences).encode()
            except ValueError:return self.send_error(400,'Invalid map selections')
            self.send_response(200);self.send_header('Content-Type','application/json');self.send_header('Content-Length',str(len(body)));self.send_header('Cache-Control','no-store');self.end_headers();self.wfile.write(body);return
        if url.path not in ('/live/start','/live/stop','/refresh'):return self.send_error(404)
        if self.headers.get('X-DST-Atlas-Timing')=='remote' and url.path!='/live/start':return self.send_error(403,'Only the local host can stop or refresh map collection')
        # Settings can change availability without registering as a viewer.
        if 'mapsDisabled' not in payload:
            touch_viewer(viewer,Handler.player_preferences(self,atlas_preferences.load_user(PREFERENCES_ROOT,user)))
        with control:
            disabling=url.path=='/live/stop' and payload.get('mapsDisabled') is True
            enabling=url.path=='/live/start' and payload.get('mapsDisabled') is False
            if (disabling or enabling) and self.headers.get('X-DST-Atlas-Timing')=='remote':
                return self.send_error(403,'Only administrators can change map availability')
            if state['mapsDisabled'] and not enabling:
                return self.send_error(403,'Maps are disabled by the administrator')
            if url.path=='/live/start':
                if state['stopping'] or (active_jobs-{'gathering'}) and not live_enabled:return self.send_error(409,'Map collection is stopping')
                try:
                    if not live_enabled or enabling:atlas_live.save(PREFERENCES_ROOT,True)
                except OSError:return self.send_error(500,'Could not save the Live preference. Please retry.')
                if enabling:
                    state['mapsDisabled']=False
                    if self.headers.get('X-DST-Atlas-Viewer'):
                        viewers.touch(viewer,Handler.player_preferences(self,atlas_preferences.load_user(PREFERENCES_ROOT,user)))
                        sync_viewer_demand()
                if not live_enabled:
                    atlas_process.reset()
                    # A new Live session bypasses the previous scan's idle cooldown.
                    # Keep lane limits and normal recovery pauses for subsequent reads.
                    urgent_jobs.update(('db','positions','haggaPositions','native','haggaNative'))
                    with lock:state['liveStartedAt']=datetime.datetime.now(datetime.timezone.utc).isoformat()
                live_enabled=True
                with lock:state.update(live=True,stopping=False,refreshError=None)
            elif url.path=='/live/stop':
                try:
                    if disabling:atlas_live.save(PREFERENCES_ROOT,False,disabled=True)
                    else:atlas_live.save(PREFERENCES_ROOT,False)
                except OSError:return self.send_error(500,'Could not save the Live preference. Please retry.')
                live_enabled=False
                warming.clear()
                pending_places.clear()
                warm_finished.clear()
                warm_attempts.clear()
                if disabling:
                    state['mapsDisabled']=True
                    viewers.clear()
                    sync_viewer_demand()
                    urgent_jobs.clear()
                    waiting_jobs.clear()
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
            with lock:body=json.dumps({'mapsDisabled':state['mapsDisabled'],'live':state['live'],'refreshing':state['refreshing'],'stopping':state['stopping']}).encode()
        self.send_response(200);self.send_header('Content-Type','application/json');self.send_header('Content-Length',str(len(body)));self.send_header('Cache-Control','no-store');self.end_headers();self.wfile.write(body)

    def do_GET(self):
        global marker_icon_body
        url=urllib.parse.urlsplit(self.path)
        if self.headers.get('Host') not in (f'127.0.0.1:{self.server.server_port}',f'localhost:{self.server.server_port}'):
            return self.send_error(403)
        if urllib.parse.parse_qs(url.query).get('key')!=[KEY]:return self.send_error(403)
        try:user=Handler.preference_user(self);viewer=Handler.preference_viewer(self,user)
        except ValueError:return self.send_error(400)
        if url.path in ('/state','/preferences') and saved_timing is None:
            with control:recover_timing(self,user)
        if url.path=='/preferences':
            preferences=Handler.player_preferences(self,atlas_preferences.load_user(PREFERENCES_ROOT,user))
            if preferences:preferences={**preferences,'refreshSeconds':state['refreshSeconds']}
            body=json.dumps(preferences).encode();mime='application/json'
        elif url.path=='/marker-icons':
            with marker_icon_lock:
                if marker_icon_body is None:marker_icon_body=json.dumps(atlas_assets.marker_icons(ASSET_ROOT,ROOT/'icons')).encode()
                body=marker_icon_body
            mime='application/json'
        elif url.path=='/collection-status':
            # Settings can inspect collection without creating viewer demand.
            with lock:body=json.dumps({key:state.get(key) for key in ('live','mapsDisabled','refreshing','stopping','activity','refreshSeconds','refreshError')}).encode()
            mime='application/json'
        elif url.path=='/positions':
            # No viewer registration, SQL or live reads on this endpoint.
            with lock:
                packet={key:state.get(key) for key in ('live','mapsDisabled','refreshSeconds','liveStartedAt')}
                if packet['live'] and not packet['mapsDisabled']:
                    for region,rt in REGIONS.items():
                        if state['mapAvailability'].get(region) in ('unloaded','starting'):continue
                        packet[rt.feed]=recent_motion(state.get(rt.feed),motion_windows.get(rt.feed,()),Handler.player_markers_allowed(self))
                        packet[rt.feed_error]=state.get(rt.feed_error)
            body=json.dumps(atlas_players.public_state(packet,Handler.player_markers_allowed(self)),separators=(',',':')).encode()
            mime='application/json'
        elif url.path=='/tracks':
            with lock:history=state.get('stormHistory',[])
            body=json.dumps(atlas_players.public_state(history,False),separators=(',',':')).encode()
            mime='application/json'
        elif url.path=='/state':
            with control:
                preferences=viewers.preferences[viewer] if viewer in viewers.preferences else atlas_preferences.load_user(PREFERENCES_ROOT,user)
                touch_viewer(viewer,Handler.player_preferences(self,preferences))
            with lock:frame=state.copy()
            for region,runtime in REGIONS.items():
                if frame['mapAvailability'].get(region) in ('unloaded','starting'):
                    frame.update({runtime.feed:None,runtime.feed_error:None,runtime.native_error:None})
            if PARALLEL_MAPS and frame.get('live'):
                frame.pop('stormHistory',None)
                frame['separateMotion']=True
            body=json.dumps(live_response({**frame,'canSeePlayers':Handler.player_markers_allowed(self),'preferenceScope':user,'canControlTiming':self.headers.get('X-DST-Atlas-Timing')!='remote','canControlCollection':self.headers.get('X-DST-Atlas-Timing')!='remote','canStartCollection':not frame['mapsDisabled']},Handler.player_markers_allowed(self))).encode()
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
            body=point_response(static_pois);mime='application/json'
        elif url.path=='/pois':
            items=[];sources=[]
            for region,folder in [('DeepDesert',ROOT),('HaggaBasin',ROOT/'hagga')]:
                try:
                    value=json.loads((folder/'native-pois-current.json').read_text())
                    context=json.loads((folder/'runtime-context.json').read_text())
                    age=(datetime.datetime.now(datetime.timezone.utc)-datetime.datetime.fromisoformat(value['capturedAt'])).total_seconds()
                    current=warm_finished.get(REGIONS[region].native)==(value['pid'],str(value['startTime']))
                    if not atlas_checkpoint.same(value,context) or age<0 or (age>=120 and not current):raise ValueError('Expired map point actor read')
                    partition=context.get('partition')
                    items.extend({**point,'partition':partition} for point in value['items'])
                    sources.append(dict(map=region,pid=value['pid'],startTime=value['startTime'],
                                        capturedAt=value['capturedAt'],partition=partition))
                except Exception:items.extend(v for v in static_pois.get('items',[]) if v.get('map')==region)
            body=point_response({'items':items,'sources':sources});mime='application/json'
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
        etag='"'+hashlib.sha256(body).hexdigest()+'"'
        if self.headers.get('If-None-Match')==etag:
            self.send_response(304);self.send_header('ETag',etag);self.send_header('Cache-Control','no-store');self.end_headers();return
        compressed=False
        if mime=='application/json' and len(body)>1024 and 'gzip' in self.headers.get('Accept-Encoding',''):
            with wire_lock:
                entry=wire_cache.get(url.path)
                if not entry or entry[0]!=etag:
                    entry=(etag,gzip.compress(body,compresslevel=3,mtime=0));wire_cache[url.path]=entry
                    if len(wire_cache)>80:wire_cache.pop(next(iter(wire_cache)))
                body=entry[1]
            compressed=True
        self.send_response(200);self.send_header('Content-Type',mime);self.send_header('Content-Length',str(len(body)));self.send_header('Cache-Control','no-store');self.send_header('ETag',etag);self.send_header('Vary','Accept-Encoding');self.send_header('X-Content-Type-Options','nosniff')
        if compressed:self.send_header('Content-Encoding','gzip')
        self.end_headers();self.wfile.write(body)
    def log_message(self,*args):pass

if __name__=='__main__':
    host_guard=atlas_lifecycle.from_environment()
    port=int(os.environ.get('DST_ATLAS_PORT','0'))
    if not 0<=port<=65535:raise ValueError('Invalid local atlas port')
    server=ThreadingHTTPServer(('127.0.0.1',port),Handler)
    if PARALLEL_MAPS:
        threading.Thread(target=startup_worker,daemon=True).start()
        threading.Thread(target=collection_worker,args=('actors',collect_actor_caches),daemon=True).start()
    for name,observer in [('db',collect_once),('native',collect_native_once),('positions',collect_worms_once),('haggaNative',lambda:collect_native_once('HaggaBasin')),('haggaPositions',lambda:collect_worms_once('HaggaBasin')),('polarNative',lambda:collect_native_once(POLAR)),('polarPositions',lambda:collect_worms_once(POLAR)),('bases',collect_base_models_once),('pois',collect_pois_once),('gathering',collect_gathering_once)]:
        threading.Thread(target=collection_worker,args=(name,observer),daemon=True).start()
    import os
    ready_path=Path(os.environ.get('DST_ATLAS_READY_FILE',ROOT/'ready.json'))
    ready_temp=ready_path.with_suffix('.tmp')
    ready_temp.write_text(json.dumps({'pid':os.getpid(),'url':f'http://127.0.0.1:{server.server_port}/?key='+KEY,'readOnly':True}),encoding='utf-8')
    ready_temp.replace(ready_path)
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

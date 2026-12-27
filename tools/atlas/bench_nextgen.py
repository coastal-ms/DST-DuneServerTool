"""Run from a disposable Linux copy of the two backend adapters and Atlas."""
import importlib.util,os,sys,json,threading,time,statistics,urllib.request,urllib.error
from pathlib import Path
def module(name,file):
    spec=importlib.util.spec_from_file_location(name,file)
    m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m);return m
lab=Path(__file__).resolve().parents[2]
assert lab.parent==Path('/tmp') and lab.name.startswith('atlas-lab-')
kubernetes=os.environ.get('BENCH_BACKEND')=='kubernetes'
import shutil
root=lab/'app/tools/DuneAtlas'
runtime=lab/'nextgen/runtime'
bin_dir=lab/'bin'
bin_dir.mkdir()
# Only the Podman inventory and game identity are simulated. Run the actual
# subprocess adapter and HTTP service in a disposable, networkless container.
podman=bin_dir/'podman'
podman.write_text('#!/bin/sh\necho ps >> ps-count\necho "'+'a'*64+'|test-game-1"\n')
podman.chmod(0o755)
adapter=bin_dir/'pwsh'
adapter.write_text("""#!/usr/bin/python3
import sys,os
sys.path.insert(0,'/tmp/atlas-lab/nextgen/runtime')
import atlas_adapter as a
class FakeGame:
    name='12345'
    def __truediv__(self,other):return self
    def read_text(self):return 'libpod-'+'a'*64+'.scope'
    def __fspath__(self):return 'fixture'
original=a.Path.iterdir
a.Path.iterdir=lambda self:[FakeGame()] if str(self)=='/proc' else original(self)
original_link=os.readlink
os.readlink=lambda f,*args,**kw:'DuneSandboxServer' if isinstance(f,FakeGame) else original_link(f,*args,**kw)
sys.exit(a.main(sys.argv[1:]))
""")
(lab/'run').mkdir()
source=runtime/'atlas_adapter.py'
source.write_text(source.read_text().replace('/run/dst-nextgen-atlas',str(lab/'run')))
adapter.write_text(adapter.read_text().replace("/tmp/atlas-lab",str(lab)))
if kubernetes:
    adapter.write_text((lab/'app/tools/VmMapHelper/local_pwsh.py').read_text())
adapter.chmod(0o755)
os.environ.update(DST_ATLAS_APP_ROOT=str(lab/'app'),DST_ATLAS_PREFERENCES_ROOT=str(lab/'prefs'),
    DST_ATLAS_GAME_PREFIX='test',DST_MAP_ROOT=str(root),DST_ATLAS_READERS=str(lab),PATH=str(bin_dir)+':'+os.environ['PATH'])
sys.path.insert(0,str(root))
s=module('bench_server',root/'server.py')
if not os.environ.get('BENCH_COLD_ADAPTER'):
    # Run the same adapter in-process with only game identity mocked.
    if kubernetes:
        transport=module('fixture_kube',lab/'app/tools/VmMapHelper/local_pwsh.py')
    else:
        transport=module('fixture_nextgen',source)
        def owned():
            return {'12345'} if transport.owned_games('test') else set()
        transport.game_processes=owned
    s.atlas_process.guest_adapter=lambda:transport
else:
    s.atlas_process.guest_adapter=lambda:None

s.state['refreshSeconds']=1
s.state['benchmarkPayload']=[dict(id=i,name='marker',x=i*1.3,y=i*2.8) for i in range(2000)]
time.sleep(2)
def start(server):
    threading.Thread(target=server.serve_forever,daemon=True).start()
s.Handler.log_message=lambda *args:None
web=s.ThreadingHTTPServer(('127.0.0.1',0),s.Handler)
start(web)
def call(i,path='/state',data=None,admin=False):
    url=f'http://127.0.0.1:{web.server_port}{path}?key={s.KEY}'
    headers={'X-DST-Atlas-Viewer':str(i).zfill(17),'X-DST-Atlas-User':'user-'+str(i).zfill(64),'X-DST-Atlas-Timing':'local' if admin else 'remote','Content-Type':'application/json'}
    with urllib.request.urlopen(urllib.request.Request(url,None if data is None else json.dumps(data).encode(),headers),timeout=4) as r:return json.load(r)
reads={}
errors=[]
def add(name,folder,part):

    cmd=folder/f'read-memory-{os.getpid()}.cmd';out=folder/'sample.txt'
    cmd.write_text('head -c 131072 /dev/zero | base64')
    reads[name]=[]
    def sample():
        if s.atlas_process.guest_adapter():
            r=s.atlas_process.read_batch('cat',bytes(131072),timeout=10)
            if r.returncode or len(r.stdout)!=131072:
                errors.append('Invalid raw sample');return
        else:
            r=s.atlas_process.run(['pwsh','-NoProfile','-File',str(folder/'remote.ps1'),'-CommandFile',str(cmd),'-OutputFile',str(out)],timeout=10,capture_output=True,text=True)
            if r.returncode or out.stat().st_size<131072:
                errors.append(r.stderr[:200]);return
        reads[name].append(time.monotonic())
    threading.Thread(target=s.collection_worker,args=(name,sample),daemon=True).start()
add('positions',root,'8')
add('haggaPositions',root/'hagga','1')
# Assume an already-discovered, running Polar partition in this synthetic world.
s.polar_ready=lambda: True
s.state['polarNative']={'fixture':True}
add('polarPositions',root/'polar','38')
def cpu():
    import resource
    return sum(sum(resource.getrusage(target)[:2]) for target in (resource.RUSAGE_SELF,resource.RUSAGE_CHILDREN))
def run(count,duration):
    if not s.state['mapsDisabled']:
        with s.control:
            for m in s.REGIONS.values():s.warm_finished[m.native]=(1,'fixture')
            s.control.notify_all()
    Path('ps-count').write_text('')
    for r in reads.values():r.clear()
    for i in range(count):
        s.atlas_preferences.save_user(s.PREFERENCES_ROOT,'user-'+str(i).zfill(64),
            dict(region=list(s.REGIONS)[i%3],layers=[],refreshSeconds=1))
    a=cpu();t=time.monotonic();tick=t
    while time.monotonic()-t<duration-.05:
        for i in range(count):
            assert call(i)['refreshSeconds']==1
        tick+=1;time.sleep(max(0,tick-time.monotonic()))
    used=(cpu()-a)/(time.monotonic()-t)*100
    print(count,round(used,2),'% core',round(used/len(os.sched_getaffinity(0)),3),'% host',[(k,len(r),round(statistics.mean(b-a for a,b in zip(r,r[1:])),3) if len(r)>1 else None) for k,r in reads.items()],flush=True)
    print("inventory calls",len(Path("ps-count").read_text().splitlines()),flush=True)
    assert not errors,errors[:1]
    if s.state.get('mapsDisabled'): assert not any(reads.values())
    elif 'mapsDisabled' in s.state:
        for name,r in reads.items():
            assert len(r)>=duration-1 and .9<statistics.mean(b-a for a,b in zip(r,r[1:]))<1.1
    for i in range(count):call(i,'/viewer',{'active':False})
    time.sleep(1.5)
for n in (0,1,5):run(n,4 if not n else int(os.environ.get('SECONDS_PER_CASE','15')))
if 'mapsDisabled' in s.state:
    call(0,'/live/stop',{'mapsDisabled':True},True)
    assert call(1)['mapsDisabled']
    for path,body in [('/live/start',{}),('/live/stop',{'mapsDisabled':False}),('/refresh',{})]:
        try:call(1,path,body)
        except urllib.error.HTTPError as e:assert e.code in (403,409)
        else:raise AssertionError(path)
    run(5,4)
    assert not any(reads.values())
    call(0,'/live/start',{'mapsDisabled':False},True)
    assert call(1)['live']
s.stop.set()
web.shutdown()

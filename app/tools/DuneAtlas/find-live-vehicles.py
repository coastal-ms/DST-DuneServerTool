import sys
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parent.parent if Path(__file__).resolve().parent.name=="hagga" else Path(__file__).resolve().parent))
import atlas_builds
import atlas_process
import os
"""Discover current vehicle actors with the verified world layout."""
from pathlib import Path
import json,struct,base64,re,subprocess,datetime
R=Path(os.environ.get('DST_ATLAS_WORLD_ROOT',str(Path(__file__).resolve().parent)));c=json.loads((R/'runtime-context.json').read_text());pid=int(c['pid']);start=int(c['startTime'])
def remote(command,output,input=None):
 (R/'vehicle-discovery.cmd').write_text(command)
 args=['pwsh','-NoProfile','-File',str(R/'remote.ps1'),'-CommandFile',str(R/'vehicle-discovery.cmd'),'-OutputFile',str(R/output)]
 if input:args+=['-InputFile',str(R/input),'-Timeout','100']
 result=atlas_process.run(args,capture_output=True,text=True,timeout=110 if input else 35)
 if result.returncode:raise RuntimeError('Vehicle discovery failed: '+result.stderr[-300:])
 return (R/output).read_text()
guard=f'test "$(cut -d " " -f22 /proc/{pid}/stat)" = "{start}" || exit 73\n'
# Use the same bounded world actor enumeration as the player reader. Select
# only vehicle classes present in the verified build. No player roster needed.
import atlas_players,importlib.util
names=['_ZTV16ADuneOrnithopter','_ZTV20ADuneSandbikeVehicle','_ZTV19ADuneWheeledVehicle','_ZTV21ADuneContainerVehicle',
       '_ZTV21ADuneHarvesterVehicle','_ZTV22ADuneTreadWheelVehicle','_ZTV16ADuneTankVehicle',
       '_ZTV12ADuneVehicle','_ZTV18ADuneFlyingVehicle','_ZTV23ADuneDroneFlyingVehicle']
symbols={s['name']:s['value'] for s in atlas_builds.symbol_rows(R,c['sha256'],'all-native-vtables.json')}
types={c['exeBase']+symbols[n]+16:n for n in names if n in symbols}
def current_actors():
 spec=importlib.util.spec_from_file_location('vehicle_memory',R/'inspect-reflection.py')
 m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
 native=json.loads((R/'native-snapshot-current.json').read_text())
 if not types or any(str(native[k])!=str(c[k]) for k in ('pid','startTime')):raise ValueError('Map changed')
 candidates=atlas_players.actor_candidates(m,native,R,list(types),4096)
 actors=[]
 for i in range(0,len(candidates),128):
  group=candidates[i:i+128]
  for a,h in zip(group,m.read_many([(a,576) for a in group])):
   t=atlas_players.u64(h);flags=struct.unpack_from('<I',h,8)[0]
   if t in types and not flags&0x18030 and atlas_players.u64(h,568):
    actors.append({'address':a,'type':types[t],'vtable':t,'flags':flags})
 return actors
try:
 actors=current_actors()
 bounded=True
except (OSError,ValueError,KeyError,RuntimeError,subprocess.TimeoutExpired):
 bounded=False
 # Legacy builds can lack a world anchor. Preserve the original four-class fallback.
 if len(types)<4:raise
 layout=remote(guard+f'sudo cat /proc/{pid}/maps','vehicle-process-layout.txt');needles=list(types)[:4];records=[]
 for line in layout.splitlines():
  match=re.match(r'([0-9a-f]+)-([0-9a-f]+) rw.p .*',line)
  if not match or '/home/dune/server/' in line:continue
  a,b=[int(x,16) for x in match.groups()]
  for p in range(a,b,8388608):records.append(struct.pack('<6Q',p,min(8388608,b-p),*needles))
 (R/'vehicle-discovery-input.b64').write_text(base64.b64encode(b''.join(records)).decode())
 raw=remote(guard+f'set -o pipefail; base64 -d | sudo nice -n 19 /var/lib/dst-atlas/readers/scan /proc/{pid}/mem 2>/tmp/dst-map-event-stats-01a148d9 | base64','vehicle-discovery-output.b64','vehicle-discovery-input.b64');payload=base64.b64decode(raw);off=0;actors=[]
 while off<len(payload):
  a,t,n=struct.unpack_from('<3Q',payload,off);off+=24;obj=payload[off:off+n];off+=n
  if n!=512:raise ValueError('Unexpected vehicle discovery record')
  flags=struct.unpack_from('<I',obj,8)[0]
  if flags&48:continue
  actors.append({'address':a,'type':types[t],'vtable':t,'flags':flags})
value={'bounded':bounded,'pid':pid,'startTime':str(start),'capturedAt':datetime.datetime.now(datetime.timezone.utc).isoformat(),'actors':actors};temp=R/'vehicle-actor-cache.tmp';temp.write_text(json.dumps(value,indent=2));temp.replace(R/'vehicle-actor-cache.json');print(json.dumps({'pid':pid,'actors':[{k:v for k,v in x.items() if k not in ['address','vtable']} for x in actors]}))

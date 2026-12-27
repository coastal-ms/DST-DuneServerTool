"""Atomic last-success observations; cached timestamps never become live reads."""
from pathlib import Path
import datetime, hashlib, json, os, threading, time

READERS=('inspect-reflection.py','worm-fast.py','snapshot-native.py','resource-field-id.py')
_lock=threading.RLock()
_written={}

def signature(root):
    root=Path(root)
    return {'readers':{n:hashlib.sha256((root/n).read_bytes()).hexdigest() for n in READERS},
            'scope':os.environ.get('DST_MAP_NAMESPACE','')+':'+hashlib.sha256((root/'remote.ps1').read_bytes()).hexdigest()}

# Revision 2 used identical observation layouts with file-based transport.
# Permit only this exact transition. Scope and every other reader must match.
PREVIOUS={'inspect-reflection.py': '4a26ad69f87f91c088e1f65783fac19ec18ef4146dd148cb91e4f41124194233', 'worm-fast.py': 'a3362a9493df02d1f5da2b75f26b4afc3c29b54d79aa65842ffe3cbbda64567f'}
PIPE_READERS={'inspect-reflection.py': '8f41f87eb7bcc718e70941b051bfd480544ed563ecbadb0dfad2e3f7f1b80645', 'worm-fast.py': 'f8196f0179a775d623c610f176f70c769a37a1027e3a7f1a2efc9dbef4e702ac'}
# The optional subsystem check changes no fields or cached addresses.
OPTIONAL_READERS={**PIPE_READERS,'worm-fast.py':'cf26aaed4c377a1179d1edf386c304233097336a0eb1a8ff340266ca63d38e6d'}
def compatible(saved,expected):
    if saved==expected:return True
    if not isinstance(saved,dict) or not isinstance(saved.get('readers'),dict):return False
    readers=expected['readers']
    current={k:readers.get(k) for k in PIPE_READERS}
    if current not in (PIPE_READERS,OPTIONAL_READERS):return False
    return any(saved=={**expected,'readers':{**readers,**prior}} for prior in (PREVIOUS,PIPE_READERS))

def read(path):
    path=Path(path)
    if path.stat().st_size>16777216:raise ValueError('Checkpoint too large')
    return json.loads(path.read_text(encoding='utf-8-sig'))

def stamp(value):
    value=datetime.datetime.fromisoformat(value['capturedAt'])
    if value.tzinfo is None or value>datetime.datetime.now(datetime.timezone.utc)+datetime.timedelta(seconds=5):raise ValueError('Invalid checkpoint time')
    return value

def same(value,context):
    return bool(context.get('startTime')) and value.get('pid',0)>0 and value.get('pid')==context.get('pid') and str(value.get('startTime'))==str(context.get('startTime'))

def save(snapshots,root,region,value,native=False):
    """Position writes are bounded to one small checkpoint per region per 5s."""
    root=Path(root);folder=root/{'DeepDesert':'','HaggaBasin':'hagga','PolarCap_1':'polar'}[region]
    key=(str(snapshots),region,native)
    with _lock:
        if not native and time.monotonic()-_written.get(key,float('-inf'))<5:return
        try:
            context=read(folder/'runtime-context.json')
            if not same(value,context):return
            stamp(value)
            record={'signature':signature(root),'context':context,'value':value}
            if native:record['hits']=read(folder/'native-hits-new.json')
            path=Path(snapshots)/('last-native-' if native else 'last-positions-')
            path=path.with_name(path.name+region+'.json')
            temp=path.with_suffix('.tmp')
            temp.write_text(json.dumps(record),encoding='utf-8');temp.replace(path)
            _written[key]=time.monotonic()
        except (OSError,ValueError,KeyError,TypeError):pass

def running_build(context,region,images):
    # A fresh bundle has only a bootstrap fingerprint. Verify the running
    # executable once per shared inode before carrying any addresses over.
    if os.name!='posix' or not os.environ.get('DST_MAP_ROOT'):return None
    pid=context.get('pid')
    if type(pid) is not int or pid<=0:return None
    process=Path('/proc')/str(pid)
    def started():
        return (process/'stat').read_text().rsplit(')',1)[1].split()[19]
    if started()!=str(context.get('startTime')):return None
    if {'HaggaBasin':b'Survival_1','DeepDesert':b'DeepDesert_1','PolarCap_1':b'PolarCap_1'}[region] not in (process/'cmdline').read_bytes():return None
    exe=process/'exe'
    if 'DuneSandboxServer' not in os.readlink(exe):return None
    info=exe.stat()
    key=(info.st_dev,info.st_ino,info.st_size,info.st_ctime_ns)
    if key not in images:
        digest=hashlib.sha256()
        with exe.open('rb') as source:
            for chunk in iter(lambda:source.read(1048576),b''):digest.update(chunk)
        images[key]=digest.hexdigest()
    return images[key] if started()==str(context.get('startTime')) else None

def restore(snapshots,root):
    images={}
    root=Path(root);result={}
    try:expected=signature(root)
    except OSError:return result
    for region,prefix,native_key,feed_key in (
        ('DeepDesert','','native','wormFeed'),
        ('HaggaBasin','hagga','haggaNative','haggaWormFeed'),
        ('PolarCap_1','polar','polarNative','polarFeed')):
        folder=root/prefix
        try:
            current=read(folder/'native-snapshot-current.json');context=read(folder/'runtime-context.json')
            if same(current,context) and isinstance(current.get('systems'),list):
                stamp(current);result[native_key]=current
        except (OSError,ValueError,KeyError,TypeError):pass
        try:
            record=read(Path(snapshots)/('last-native-'+region+'.json'))
            # Polar has no bootstrap file. Only the guest can validate a
            # first restore directly against its running map executable.
            context={} if region=='PolarCap_1' and os.environ.get('DST_MAP_ROOT') and os.name=='posix' and not (folder/'runtime-context.json').exists() else read(folder/'runtime-context.json')
            frame=record['value']
            if not compatible(record['signature'],expected) or not same(frame,record['context']):raise ValueError('Incompatible checkpoint')
            if os.environ.get('DST_MAP_ROOT') and os.name=='posix':
                actual=running_build(record['context'],region,images)
                if not actual or actual!=record['context'].get('sha256'):raise ValueError('Game changed')
            elif record['context'].get('sha256')!=context.get('sha256'):raise ValueError('Game changed')
            newest=stamp(frame)
            try:
                current=read(folder/'native-snapshot-current.json')
                if same(current,context) and stamp(current)>newest:raise ValueError('Current discovery is newer')
            except FileNotFoundError:pass
            for name,data in (('runtime-context.json',record['context']),('native-hits-new.json',record['hits']),('native-snapshot-current.json',frame)):
                temp=folder/(name+'.checkpoint.tmp');temp.write_text(json.dumps(data),encoding='utf-8');temp.replace(folder/name)
            result[native_key]=frame
        except (OSError,ValueError,KeyError,TypeError):pass
        try:
            context=read(folder/'runtime-context.json')
            positions=read(Path(snapshots)/('last-positions-'+region+'.json'))
            feed=positions['value']
            if native_key in result and positions['signature']==expected and positions['context'].get('sha256')==context.get('sha256') and same(feed,context) and same(result[native_key],context):
                stamp(feed);result[feed_key]=feed
        except (OSError,ValueError,KeyError,TypeError):pass
    return result

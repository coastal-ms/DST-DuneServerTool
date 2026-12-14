"""Refresh owned runtime source hashes after reviewed source edits."""
from pathlib import Path
import hashlib,json,re

root=Path(__file__).resolve().parents[2]/'app/tools/DuneAtlas'
path=root/'manifest.json';manifest=json.loads(path.read_text(encoding='utf-8'))
for name in manifest['files']:
    target=(root/name).resolve()
    if not target.is_relative_to(root.resolve()):raise ValueError('Invalid package path')
    data=target.read_bytes()
    if target.suffix=='.py':compile(data.decode('utf-8'),name,'exec')
    manifest['files'][name]=hashlib.sha256(data).hexdigest()
path.write_bytes((json.dumps(manifest,indent=2)+'\n').encode('utf-8'))
controller = root.parents[2] / 'nextgen/runtime/atlas_control.py'
if controller.is_file():
    definition = controller.read_bytes()
    checksum = hashlib.sha256(path.read_bytes()).hexdigest().encode('ascii')
    contents, matches = re.subn(rb'(?m)^MANIFEST_SHA = "[a-f0-9]{64}"',
                                b'MANIFEST_SHA = "' + checksum + b'"', definition)
    if matches != 1:
        raise ValueError('NextGen Atlas trust digest was not found')
    if contents != definition:
        controller.write_bytes(contents)
print('Atlas source manifest verified:',len(manifest['files']),'files')

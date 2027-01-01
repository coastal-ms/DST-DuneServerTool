"""Verify the live Atlas selector never draws another partition's saved markers."""
from pathlib import Path
import shutil
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[2] / "app/tools/DuneAtlas"


@unittest.skipUnless(shutil.which("node"), "Node.js is required for Atlas view tests")
class AtlasPartitionViewTests(unittest.TestCase):
    def test_saved_layers_and_friendly_names_follow_the_selected_partition(self):
        view = (ROOT / "index.html").read_text(encoding="utf-8")
        functions = view[view.index("const partitionSelector"):view.index("function regionReady")]
        counts = view[view.index("const loadedLayerCounts"):view.index("function spiceLayer")]
        fixture = """
const assert = require('node:assert/strict');
const region = {value:'DeepDesert'};
const currentMap = () => ({server:'DeepDesert_1', label:'Deep Desert', native:'native', feed:'positions'});
const attributes = {};
const nodes = {regionName:{},regionCoverage:{},wormsCount:{
  setAttribute:(key,value)=>attributes[key]=value,
  removeAttribute:key=>delete attributes[key],
  toggleAttribute:(key,value)=>{if(value)attributes[key]=true;else delete attributes[key]},
  classList:{toggle:(key,value)=>attributes[key]=value}
}};
const document = {querySelector: () => ({}), getElementById:id=>nodes[id]};
const mapReadsPaused = () => false;

let state = {native:{pid:80},positions:{pid:80},snapshot:{partitions:[
  {partition:8,server:'DeepDesert_1',dimension:0,label:'DeepDesert_0'},
  {partition:39,server:'DeepDesert_1',dimension:1,label:'Deep Desert PvP'},
  {partition:38,server:'PolarCap_1',dimension:0,label:'Polar Sink'}
]}};
"""
        checks = """
const rows = [
    {id:'pve',map:'DeepDesert',partition:8,dimension:0},
    {id:'pvp',map:'DeepDesert',partition:39,dimension:1},
    {id:'wrong-region',map:'PolarCap_1',partition:38,dimension:0},
    {id:'unknown-partition',map:'DeepDesert'},
    {id:'wrong-id',map:'DeepDesert',partition:40,dimension:1}
];
const visible = () => rows.filter(row=>onSelectedPartition(row,{scoped:true})).map(row=>row.id);
assert.deepEqual(visible(),['pve']);
assert.equal(partitionLabel(currentPartition()),'Deep Desert (partition 8)');
selectedPartitions.DeepDesert=39;
assert.deepEqual(visible(),['pvp']);
assert.equal(partitionLabel(currentPartition()),'Deep Desert PvP (partition 39)');
renderPartitionHeader();
assert.equal(nodes.regionName.textContent,'Deep Desert PvP (partition 39)');
assert.equal(nodes.regionCoverage.hidden,false);
state.live=true;
renderLayerCount('wormsCount',false,0,false);
assert.equal(attributes['initial-loading'],false);
assert.equal(attributes['aria-busy'],undefined);
assert.equal(attributes['aria-label'],'Unavailable for this partition');
assert.equal(regionFeed(),null);
assert.equal(regionNative(),null);
state.native={pid:80,partition:8};
state.positions={pid:80,partition:8};
assert.equal(regionNative(),null);
assert.equal(regionFeed(),null);
state.native={pid:139,partition:39};
state.positions={pid:139,partition:39};
assert.equal(regionNative().pid,139);
assert.equal(regionFeed().pid,139);
state.native={pid:80,partition:8};
state.positions={pid:80,partition:8};
assert.equal(onSelectedPartition({map:'DeepDesert',dimension:-1},{scoped:true,shared:true}),true);
assert.equal(onSelectedPartition({map:'DeepDesert',dimension:0},{scoped:true,shared:true}),false);
state.snapshot.partitions=[state.snapshot.partitions[0]];
assert.equal(currentPartition().partition,8);
assert.equal(regionFeed().pid,80);
"""
        subprocess.run(["node", "-"], input=fixture + functions + counts + checks, text=True, check=True)
        self.assertIn("filter(v=>onSelectedPartition(v,{scoped:true})", view)
        self.assertIn("partitionPlayers=(state?.snapshot?.players||[]).filter", view)


if __name__ == "__main__":
    unittest.main()

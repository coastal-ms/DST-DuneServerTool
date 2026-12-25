// Convert the renderer's standalone packs to shared, indexed host packs.
// Only byte-identical WebPs are shared. No resampling or re-encoding.
import { readFileSync, writeFileSync, mkdirSync } from 'node:fs'
import { createHash } from 'node:crypto'
import { join, resolve } from 'node:path'
import assert from 'node:assert/strict'

const [input,output]=process.argv.slice(2)
assert(input && output && resolve(input)!==resolve(output))
mkdirSync(output,{recursive:true})
const hash=bytes=>createHash('sha256').update(bytes).digest('hex')
const indexEnd=8+5461*8
const layouts=[], usage=new Map()
for(let seed=0;seed<12;seed++){
  const bytes=readFileSync(join(input,`dd-${seed}.dstmap`))
  assert.equal(bytes.toString('ascii',0,4),'DST1')
  assert.equal(bytes.readUInt32LE(4),seed)
  const tiles=[],seen=new Map()
  for(let i=8;i<indexEnd;i+=8){
    const offset=bytes.readUInt32LE(i), size=bytes.readUInt32LE(i+4)
    assert(offset>=indexEnd && offset+size<=bytes.length)
    if(!seen.has(offset)){
      const tile=Buffer.from(bytes.subarray(offset,offset+size))
      assert.equal(tile.toString('ascii',8,16),'WEBPVP8 ')
      assert.equal(tile.readUInt32LE(4)+8,size)
      assert.equal(tile.readUInt16LE(26),256)
      assert.equal(tile.readUInt16LE(28),256)
      const key=hash(tile)
      const record=usage.get(key)??{tile,count:0}
      record.count++
      usage.set(key,record)
      seen.set(offset,record)
    }
    assert.equal(seen.get(offset).tile.length,size)
    tiles.push(seen.get(offset))
  }
  layouts.push(tiles)
}
const files=[]
function save(file,parts){
  const bytes=Buffer.concat(parts)
  assert(bytes.length<0x40000000)
  writeFileSync(join(output,file),bytes)
  files.push({file,bytes:bytes.length,sha256:hash(bytes)})
}
const shared=[Buffer.from('DST2SHRD')]
let position=8
for(const record of usage.values()){
  if(record.count<2)continue
  record.shared=position+0x40000000
  position+=record.tile.length
  shared.push(record.tile)
}
save('shared.dstmap',shared)
for(const [seed,tiles] of layouts.entries()){
  const header=Buffer.alloc(indexEnd)
  header.write('DST2')
  header.writeUInt32LE(seed,4)
  const parts=[header], local=new Map()
  let offset=indexEnd
  for(const [i,record] of tiles.entries()){
    if(!record.shared && !local.has(record)){
      local.set(record,offset)
      offset+=record.tile.length
      parts.push(record.tile)
    }
    header.writeUInt32LE(record.shared??local.get(record),8+i*8)
    header.writeUInt32LE(record.tile.length,12+i*8)
  }
  save(`dd-${seed}.dstmap`,parts)
}
const manifest={
  source:'Local Dune: Awakening UIMap mesh export, BP_WorldMap_Meshes_DeepDesert_Layout_Base and layouts 0-11, T_Sand_Flat_5_D',
  copyright:'Game artwork © Funcom',gameBuild:'25936403',format:'DST2',size:16384,tileSize:256,maxLevel:6,files
}
writeFileSync(join(output,'manifest.json'),JSON.stringify(manifest,null,2)+'\n')
console.log(usage.size,'unique tiles,',files.reduce((sum,f)=>sum+f.bytes,0),'bytes')

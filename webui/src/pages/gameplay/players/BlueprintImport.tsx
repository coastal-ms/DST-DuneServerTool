import { useEffect, useId, useState } from 'react'
import { importBlueprint, type BlueprintFile, type Player } from '../../../api/gameplay'
import { Icon } from '../../../components/Icon'
import { BlueprintFileInput } from '../../../components/BlueprintFileInput'
import { parseBlueprintFile } from '../../../util/blueprintFile'

export function BlueprintImport({player,canWrite,onChanged,onRefresh}:{player:Player;canWrite:boolean;onChanged:()=>void;onRefresh?:()=>Promise<void>}) {
  const [blueprint,setBlueprint]=useState<BlueprintFile|null>(null)
  const [fileRevision,setFileRevision]=useState(0)
  const fileId=useId()
  const [fileName,setFileName]=useState('')
  const [message,setMessage]=useState('')
  const [error,setError]=useState('')
  const [busy,setBusy]=useState(false)
  const [refreshing,setRefreshing]=useState(false)
  useEffect(()=>{setBlueprint(null);setFileName('');setMessage('');setError('')},[player.id])
  const offline=(player.online_status || '').toLowerCase()==='offline'
  return <section className="card p-4 space-y-3" aria-label="Import blueprint">
    <div className="flex flex-wrap items-center justify-between gap-2">
      <h3 className="font-semibold">Import Blueprint</h3>
      {onRefresh && <button type="button" className="btn-secondary" disabled={busy || refreshing} onClick={async () => {
        setRefreshing(true);setError('')
        try { await onRefresh() } catch (e) { setError(e instanceof Error ? e.message : String(e)) }
        finally { setRefreshing(false) }
      }}>
        <Icon name="RefreshCw" size={14} className={refreshing ? 'animate-spin' : ''} /> Refresh
      </button>}
    </div>
    <p className="text-sm text-text-muted">Import a blueprint or downloaded map base layout into {player.name}'s backpack. The character must be offline.</p>
    <div className="space-y-2">
      <label htmlFor={fileId} className="block text-sm font-medium">Blueprint file (.json)</label>
      <BlueprintFileInput id={fileId} key={fileRevision} buttonLabel="Choose blueprint file"
        disabled={busy || !canWrite} onError={message => {
          setBlueprint(null);setFileName('');setMessage('');setError(message)
        }} onFile={async file => {
          setBlueprint(null);setError('');setMessage('');setFileName(file.name)
          try {setBlueprint(parseBlueprintFile(await file.text()))} catch(e){setError(e instanceof Error?e.message:String(e))}
        }} />
      <span className={fileName?"text-sm text-text break-all":"text-sm text-text-muted"}>{fileName || "No file selected"}</span>
    </div>
    {blueprint && <p>{blueprint.name || 'Blueprint'}: {blueprint.instances.length} pieces · {blueprint.placeables?.length || 0} placeables</p>}
    {!offline && <p className="text-warning">Log out of the game and wait for your character to be Offline before importing.</p>}
    <button className="btn-primary" disabled={busy || refreshing || !canWrite || !offline || !blueprint} onClick={async()=>{
      if(!blueprint)return
      setBusy(true);setMessage('');setError('')
      try {const result=await importBlueprint(player.id,blueprint);setMessage(result.message || 'Blueprint imported into your backpack.');setBlueprint(null);setFileName('');setFileRevision(revision => revision + 1);onChanged()}
      catch(e){setError(e instanceof Error?e.message:String(e))}finally{setBusy(false)}
    }}><Icon name={busy?'Loader2':'Upload'} size={15} className={busy?'animate-spin':''}/>{busy?'Importing…':'Import Blueprint'}</button>
    {message && <p role="status" className="text-success">{message}</p>}
    {error && <p role="alert" className="text-error">{error}</p>}
  </section>
}

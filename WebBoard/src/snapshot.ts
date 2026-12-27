import type { TLEditorSnapshot } from "tldraw"

// Both the session signal and individual tldraw records keep their references
// while unchanged. Avoid serializing base64 images for hover / menu changes.
export function unchanged(current:TLEditorSnapshot, last?:TLEditorSnapshot) {
  if(!last || current.session!==last.session) return false
  const a=current.document.store, b=last.document.store
  const records=Object.values(a)
  return records.length===Object.keys(b).length && records.every(record=>record===b[record.id])
}

// The live store keeps old assets for undo. Keep the native file compact while
// preserving assets referenced on other pages or by future custom shape types.
export function forDisk(snapshot:TLEditorSnapshot): TLEditorSnapshot {
  const records=Object.values(snapshot.document.store)
  const unused=new Set<string>()
  for(const record of records){
    if(record.typeName==="asset" && (record.type==="image" || record.type==="video")){
      unused.add(record.id)
    }
  }
  if(!unused.size) return snapshot
  function scan(item:unknown) {
    if(!unused.size) return
    if(typeof item==="string"){
      if(item.startsWith("asset:")) unused.delete(item)
    }else if(item && typeof item==="object"){
      for(const field of Object.values(item)) scan(field)
    }
  }
  for(const record of records){
    if(record.typeName==="asset") scan(record.meta)
    else scan(record)
    if(!unused.size) return snapshot
  }
  const store={...snapshot.document.store}
  for(const record of records) if(unused.has(record.id)) delete store[record.id]
  return {...snapshot,document:{...snapshot.document,store}}
}

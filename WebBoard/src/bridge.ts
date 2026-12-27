import {
  AssetRecordType, Box, Editor, createSessionStateSnapshotSignal, createShapeId, getSnapshot, loadSnapshot, react, toRichText,
  type TLEditorSnapshot, type TLImageAsset, type TLShape, type TLShapeId
} from "tldraw"
import { PencilTools } from "./pencil"
import { forDisk, unchanged } from "./snapshot"
import { type BoardLocation, locationAtCapture, revisit } from "./references"

type Picture = {type:"image"; id:string; name:string; dataURL:string; replace?:boolean}
type Clip = {type:"text"; id:string; text:string}
type Purpose = "ask" | "pencil" | "export"
type BoardSnapshot = TLEditorSnapshot & {locations?: Record<string,BoardLocation>}
type Command = Picture | Clip
  | {type:"load"; snapshot:BoardSnapshot | null}
  | {type:"theme"; dark:boolean}
  | {type:"focus"; id:string}
  | {type:"capture"; purpose:Purpose}
  | {type:"pencil"; action:"switchEraser"|"switchPrevious"|"palette"|"draw"|"select"}
  | {type:"flush"}

declare global {
  interface Window {
    board?: {receive: (command: Command) => void; archiveSnapshot: () => Promise<string>}
    webkit?: {messageHandlers?: {board?: {postMessage: (message: unknown) => void}}}
  }
}

export function native() {
  return window.webkit?.messageHandlers?.board
}

export function post(message: Record<string, unknown>){
  native()?.postMessage(message)
}

function findOrigin(editor:Editor, sourceID:string) {
  // Duplicating a shape also copies its metadata. Edit the selected copy first.
  const selected=editor.getSelectedShapes().find(shape=>shape.meta.sourceID===sourceID)
  if(selected) return selected
  for (const page of editor.getPages()) {
    for (const id of editor.getPageShapeIds(page)) {
      const shape = editor.getShape(id)
      if (shape?.meta.sourceID === sourceID) return shape
    }
  }
}

function reveal(editor:Editor,shape:TLShape){
  editor.complete().setCurrentTool("select")
  const page = editor.getAncestorPageId(shape)
  if(page && page !== editor.getCurrentPageId()) editor.setCurrentPage(page)
  editor.select(shape.id)
  const bounds = editor.getShapePageBounds(shape)
  if(bounds) editor.zoomToBounds(bounds,{inset:96,targetZoom:Math.max(editor.getZoomLevel(),1.4)})
}

async function imageAsset(cmd:Picture): Promise<TLImageAsset>{
  const mime = /^data:(image\/(?:png|jpeg|jpg|gif|webp|heic|avif));base64,/i.exec(cmd.dataURL)?.[1]
  if(!mime) throw new Error("请使用 PNG、JPEG 等有效图片。")
  const image = new Image()
  image.src = cmd.dataURL
  await image.decode()
  return {
    id:AssetRecordType.createId(), typeName:"asset", type:"image", meta:{},
    props:{
      name:cmd.name || "画布图片", src:cmd.dataURL, mimeType:mime,
      w:image.naturalWidth,h:image.naturalHeight, isAnimated:mime==="image/gif"
    }
  }
}

function put(editor:Editor,cmd:Picture|Clip,asset?:TLImageAsset){
  editor.complete().setCurrentTool("select")
  const old = findOrigin(editor,cmd.id)
  if (old) {
    if(cmd.type==="image" && cmd.replace && asset && old.type==="image") {
      if(editor.isShapeOrAncestorLocked(old)) throw new Error("请先解锁要替换的图片。")
      editor.markHistoryStoppingPoint("Replace annotation")
      editor.run(()=>{
        // A new asset avoids modifying the original file or its duplicates.
        editor.createAssets([asset])
        editor.updateShape({id:old.id,type:"image",props:{assetId:asset.id}})
      })
    }
    reveal(editor,old)
    return
  }
  const view = editor.getViewportPageBounds()
  const scale = editor.getZoomLevel()
  const maxW = Math.min(540,view.w*scale*0.64) / scale
  const maxH = view.h * 0.55
  const ratio = asset ? Math.min(maxW/asset.props.w, maxH/asset.props.h, 1/scale) : 1
  const w = asset ? asset.props.w*ratio : maxW
  const h = asset ? asset.props.h*ratio : 78
  const selected = editor.getSelectionPageBounds()
  const frame = new Box(view.center.x-w/2, view.center.y-h/2, w, h)
  if(selected?.collides(view)){
    frame.x = selected.maxX + 30/scale
    frame.y = selected.y
  } else {
    // Avoid landing directly over other images when inserting without a selection.
    const occupied = editor.getCurrentPageShapesSorted().filter(s=>s.type==="image")
      .map(s=>editor.getShapePageBounds(s)).filter(b=>b?.collides(view))
    for (const area of occupied.sort((a,b)=>a!.x-b!.x)) {
      if (frame.collides(area!)) frame.x=area!.maxX + 30/scale
    }
  }
  const id = createShapeId()
  const shared = {id,x:frame.x,y:frame.y,meta:{sourceID:cmd.id}}
  editor.markHistoryStoppingPoint("Insert from conversation")
  editor.run(()=>{
    if(asset){
      editor.createAssets([asset])
      editor.createShape({...shared,type:"image",props:{assetId:asset.id,w,h}})
    } else if(cmd.type==="text"){
      editor.createShape({...shared,type:"text",props:{richText:toRichText(cmd.text),w,autoSize:false,font:"sans",size:"s"}})
    }
    editor.select(id)
  })
  const added = editor.getShapePageBounds(id)
  if(!added) throw new Error("未能在画布上添加对象。")
  if(!view.contains(added) || selected) {
    const bounds = selected ? Box.Common([added,selected]) : added
    editor.zoomToBounds(bounds,{inset:100,targetZoom:scale})
  }
}

async function capture(editor:Editor,purpose:Purpose,remember:(location:BoardLocation)=>string) {
  editor.complete()
  const selected = editor.getSelectedShapes()
  const selection = selected.length > 0
  const only = selected.length === 1 ? selected[0] : undefined
  const raw = only?.type==="image" && purpose==="pencil"
    && !only.props.crop && !only.props.flipX && !only.props.flipY
    && !editor.getShapePageTransform(only).rotation() && only.opacity===1
  if(raw && only?.type==="image" && only.props.assetId) {
    const src = editor.getAsset(only.props.assetId)?.props.src
    if (typeof src === "string" && /^data:image\/(jpeg|png|jpg);base64,/i.test(src)) {
      post({type:"capture",purpose,selection,dataURL:src,
        ...(typeof only.meta.sourceID==="string" ? {id:only.meta.sourceID}: {})})
      return
    }
  }
  const view = editor.getViewportPageBounds()
  const bounds = (editor.getSelectionPageBounds() || view).clone()
  if (selection) bounds.expandBy(10/editor.getZoomLevel())
  // Asking about a hand-drawn circle must include the photograph under the ink.
  const ids: TLShapeId[] = selection && purpose !== "ask"
    ? selected.map(s=>s.id)
    : editor.getCurrentPageShapesSorted().filter(s=>{
        const b=editor.getShapeMaskedPageBounds(s)
        return !editor.isShapeHidden(s) && b && b.collides(bounds)
      }).map(s=>s.id)
  if(!ids.length) throw new Error("这里还是空白。请先画几笔、贴入图片或选中画布上的内容。")
  const location=locationAtCapture(editor,bounds)
  const limit = purpose==="ask"?2048:3072
  const {url} = await editor.toImageDataUrl(ids,{
    bounds, background:true, padding:0, format:"png", pixelRatio:1,
    scale:Math.min(2*editor.getZoomLevel(),limit/Math.max(bounds.w,bounds.h,1))
  })
  const source=only?.meta.sourceID
  const id=purpose==="ask" ? (typeof source==="string" ? source : remember(location)) : undefined
  post({type:"capture",purpose,selection,dataURL:url,...(id ? {id}: {})})
}

export function mount(editor:Editor) {
  const blank=getSnapshot(editor.store)
  const session=createSessionStateSnapshotSignal(editor.store)
  let valid = false
  let delay: number | undefined
  let lastPosted:TLEditorSnapshot | undefined
  let locations=new Map<string,BoardLocation>()
  let dirtySince: number | undefined
  let pending: Promise<void> = Promise.resolve()
  function flush() {
    clearTimeout(delay)
    delay=undefined
    dirtySince=undefined
    if(!valid || !native()) return
    const snapshot=getSnapshot(editor.store)
    if(unchanged(snapshot,lastPosted)) return
    const file:BoardSnapshot=forDisk(snapshot)
    post({type:"snapshot",snapshot:locations.size ? {...file,locations:Object.fromEntries(locations)} : file})
    lastPosted=snapshot
  }
  function remember(location:BoardLocation) {
    const id=crypto.randomUUID().toUpperCase()
    locations.set(id,location)
    lastPosted=undefined
    flush()
    return id
  }
  function saveWhenIdle(){
    if(editor.inputs.getIsPointing()){
      delay=window.setTimeout(saveWhenIdle,150)
      return
    }
    flush()
  }
  function persist(){
    if(!valid) return
    const now=performance.now()
    dirtySince??=now
    if(delay!==undefined && now-dirtySince>=3000) return
    clearTimeout(delay)
    // Frequent keystrokes and pens shouldn't postpone persistence indefinitely.
    delay=window.setTimeout(saveWhenIdle,Math.min(400,Math.max(0,dirtySince+3000-now)))
  }
  const stopDocument=editor.store.listen(persist,{scope:"document"})
  const stopSession=react("Save board view",()=>{if(session.get()) persist()})
  const pencil=new PencilTools(editor, post)
  async function dispatch(command:Command){
    switch(command.type){
      case "load":
        valid=false
        clearTimeout(delay)
        dirtySince=undefined
        lastPosted=undefined
        editor.complete().setCurrentTool("select")
        if(command.snapshot && !command.snapshot.document?.store) throw new Error("画布数据格式不正确，已停止自动保存。")
        loadSnapshot(editor.store,command.snapshot ?? blank,{forceOverwriteSessionState:true})
        locations=new Map(Object.entries(command.snapshot?.locations ?? {}))
        editor.clearHistory()
        valid=true
        return
      case "theme":
        editor.user.updateUserPreferences({colorScheme:command.dark?"dark":"light"})
        document.documentElement.style.colorScheme=command.dark?"dark":"light"
        return
      case "flush":
        // An explicit native save can retry a failed file write.
        lastPosted=undefined
        return flush()
    }
    if(!valid) throw new Error("请等待画布加载完成。")
    switch(command.type){
      case "image": put(editor,command,await imageAsset(command)); break
      case "text": put(editor,command); break
      case "focus": {
        const location=locations.get(command.id)
        if(location){
          revisit(editor,location)
          break
        }
        const item = findOrigin(editor,command.id)
        if (!item) throw new Error("没有找到对应的画布对象，可能已经被移除。")
        reveal(editor,item)
        break
      }
      case "capture": await capture(editor,command.purpose,remember); return
      case "pencil": pencil.change(command.action); return
    }
    flush()
  }
  function receive(command:Command){
    pending=pending.then(()=>dispatch(command)).catch(error=>{
      console.error("Board command failed",command.type,error)
      post({type:"error",message: error instanceof Error ? error.message : "无法完成画布操作。"})
    })
  }
  const pageHide=()=>{if(document.hidden)flush()}
  window.addEventListener("pagehide",flush)
  document.addEventListener("visibilitychange",pageHide)
  async function archiveSnapshot() {
    await pending
    if (!valid) throw new Error("画布尚未成功载入，无法备份。")
    editor.complete()
    const snapshot = forDisk(getSnapshot(editor.store))
    return JSON.stringify({...snapshot,locations:Object.fromEntries(locations)})
  }
  window.board = {receive,archiveSnapshot}
  if(native()) post({type:"ready"})
  else receive({type:"load",snapshot:null})
  return ()=>{
    flush()
    stopDocument()
    stopSession()
    pencil.dispose()
    window.removeEventListener("pagehide",flush)
    document.removeEventListener("visibilitychange",pageHide)
    delete window.board
  }
}

import {test} from "node:test"
import assert from "node:assert/strict"
import {forDisk, unchanged} from "./src/snapshot.ts"
import {createTLStore, getSnapshot, loadSnapshot, AssetRecordType, createShapeId} from "tldraw"

const records=[
  {typeName:"asset",type:"image",id:"asset:photo",props:{src:"data:image/png;base64,AA=="}},
  {typeName:"asset",type:"image",id:"asset:old",props:{src:"data:image/png;base64,AA=="}},
  {typeName:"asset",type:"video",id:"asset:clip",props:{}},
  {typeName:"shape",id:"shape:picture",props:{assetId:"asset:photo"},parentId:"page:A"},
  {typeName:"shape",id:"shape:custom",meta:{clips:[{key:"asset:clip"}]},parentId:"page:B"},
]
const session={pageStates:[{camera:{x:1,y:2,z:3}}]}
const original={document:{schema:{version:1},store:Object.fromEntries(records.map(r=>[r.id,r]))},session}

test("prune superseded images without changing live undo records",()=>{
  const compact=forDisk(original)
  assert.equal(Object.keys(compact.document.store).length,4)
  assert.equal(original.document.store["asset:old"],records[1])
  assert.equal(compact.document.store["asset:old"],undefined)
  assert.equal(compact.document.store["asset:photo"],records[0])
  assert.equal(compact.document.store["asset:clip"],records[2])
  assert.equal(compact.session,original.session)
  assert.equal(compact.document.schema,original.document.schema)
  assert.equal(forDisk(compact),compact)
})
test("detect camera and document edits, skip repeated snapshots",()=>{
  const clone={document:{store:{...original.document.store}},session}
  assert.ok(unchanged(clone,original))
  assert.ok(!unchanged({...clone,session:{pageStates:[{camera:{x:10,y:10,z:2}}]}},original))
  clone.document.store["shape:picture"]={...records[3],x:25}
  assert.ok(!unchanged(clone,original))
  assert.ok(!unchanged(forDisk(original),original))
  assert.ok(!unchanged(clone))
})
test("restore a real SDK store from a JSON round trip, including photo, source and view",()=>{
  const store=createTLStore()
  store.ensureStoreIsUsable()
  const image=AssetRecordType.create({
    id:AssetRecordType.createId(),type:"image",meta:{},
    props:{name:"画面",src:"data:image/png;base64,AA==",w:120,h:90,mimeType:"image/png",isAnimated:false}
  })
  const shape=store.schema.types.shape.create({
    id:createShapeId(),type:"image",parentId:"page:page",index:"a1",meta:{sourceID:"photo-1"},
    props:{assetId:image.id,w:120,h:90,playing:true,url:"",crop:null,flipX:false,flipY:false,altText:""}
  })
  store.put([image,shape,{...image,id:AssetRecordType.createId()}])
  const before=getSnapshot(store)
  assert.ok(unchanged(before,getSnapshot(store)))
  const file=JSON.parse(JSON.stringify(forDisk(before)))
  const state=file.session.pageStates[0]
  state.camera={x:36,y:100,z:1.5}
  state.selectedShapeIds=[shape.id]
  const restored=createTLStore()
  restored.ensureStoreIsUsable()
  loadSnapshot(restored,file,{forceOverwriteSessionState:true})
  const after=getSnapshot(restored)
  assert.deepEqual(after.session.pageStates[0],state)
  assert.equal(after.document.store[shape.id].meta.sourceID,"photo-1")
  assert.equal(after.document.store[image.id].props.src,image.props.src)
  assert.equal(Object.values(after.document.store).filter(r=>r.typeName==="asset").length,1)
  store.dispose()
  restored.dispose()
})

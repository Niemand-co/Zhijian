// The same public API and JSON serialization as the Swift WebKit message receiver.
const results=document.createElement("pre")
results.style="position:fixed;top:16%;left:10px;max-width:calc(100vw - 20px);padding:12px;font:13px monospace;white-space:pre-wrap;background:#161616;color:white;z-index:99999;pointer-events:none"
document.body.append(results)
const trace=message=>{results.textContent+=message+"\n"}
const send=message=>window.board.receive(JSON.parse(JSON.stringify(message)))
let stage="init"
let saved,locationID
const pic=document.createElement("canvas")
pic.width=150;pic.height=100
const ctx=pic.getContext("2d")
ctx.fillStyle="green";ctx.fillRect(0,0,150,100)
const dataURL=pic.toDataURL()
function assert(ok,message){if(!ok) throw new Error(message);trace("✓ "+message)}
window.addEventListener("error",event=>trace("✗ "+event.message))
window.addEventListener("unhandledrejection",event=>trace("✗ "+event.reason))
window.webkit={messageHandlers:{board:{postMessage(message){
  const {type,snapshot,id,selection,purpose}=JSON.parse(JSON.stringify(message))
  if(type==="error")trace("✗ "+message.message)
  if(type==="ready"){
    trace("✓ ready")
    send({type:"load",snapshot:null})
    send({type:"theme",dark:false})
    stage="add"
    send({type:"image",id:"photo-1",name:"图片",dataURL})
  }
  if(type==="snapshot"){
    const records=Object.values(snapshot.document.store)
    const shapes=records.filter(r=>r.typeName==="shape")
    if(stage==="add"){
      assert(records.some(r=>r.typeName==="asset"&&r.props.src===dataURL),"inline image")
      assert(shapes.some(r=>r.meta.sourceID==="photo-1"),"source ID")
      stage="pencil"
      send({type:"capture",purpose:"pencil"})
    }else if(stage==="replace"){
      assert(shapes.length===1,"replace by origin")
      assert(records.filter(r=>r.typeName==="asset").length===1,"remove orphaned photo from file")
      stage="text"
      send({type:"text",id:"text-1",text:"落地前 · 右侧脚跟\nA short note"})
    }else if(stage==="text"){
      assert(shapes.length===2&&shapes.some(r=>r.meta.sourceID==="text-1"),"text")
      stage="reset"
      send({type:"load",snapshot:null})
      send({type:"flush"})
      send({type:"load",snapshot})
      send({type:"flush"})
    }else if(stage==="reset"){
      assert(shapes.length===0,"clear")
      stage="restore"
    }else if(stage==="restore"){
      assert(shapes.length===2&&snapshot.session.pageStates[0].camera,"restore")
      stage="focus"
      send({type:"focus",id:"photo-1"})
    }else if(stage==="focus"){
      const img=shapes.find(r=>r.meta.sourceID==="photo-1")
      assert(snapshot.session.pageStates[0].selectedShapeIds[0]===img.id,"focus")
      saved=snapshot
      stage="ask"
      send({type:"capture",purpose:"ask"})
    }else if(stage==="viewport" && snapshot.locations){
      saved=snapshot
    }else if(stage==="return"){
      assert(snapshot.locations?.[locationID],"restore viewport reference")
      stage="export"
      send({type:"focus",id:"text-1"})
      send({type:"capture",purpose:"export"})
    }
  }
  if(type==="capture"){
    if(stage==="pencil"){
      assert(selection&&purpose==="pencil"&&id==="photo-1"&&message.dataURL===dataURL,"native edit")
      stage="replace"
      send({type:"image",replace:true,id:"photo-1",name:"批注",dataURL})
    }else if(stage==="ask"){
      assert(selection&&purpose==="ask"&&id==="photo-1"&&message.dataURL.startsWith("data:image/png"),"selection PNG")
      stage="viewport"
      saved.session.pageStates[0].selectedShapeIds=[]
      send({type:"load",snapshot:saved})
      send({type:"capture",purpose:"ask"})
    }else if(stage==="viewport"){
      assert(!selection&&id&&saved.locations?.[id],"viewport reference")
      locationID=id
      stage="return"
      send({type:"load",snapshot:saved})
      send({type:"focus",id:locationID})
    }else if(stage==="export"){
      assert(selection&&purpose==="export"&&message.dataURL.startsWith("data:image/png"),"text PNG")
      stage="complete"
      send({type:"pencil",action:"draw"})
      send({type:"pencil",action:"switchEraser"})
      send({type:"pencil",action:"switchPrevious"})
      send({type:"pencil",action:"palette"})
      document.fonts.ready.then(()=>trace("✓ fonts "+[...document.fonts].filter(f=>f.status==="loaded").length))
      trace("✓ finished")
    }
  }
}}}}

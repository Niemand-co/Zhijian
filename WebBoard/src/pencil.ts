import { DefaultColorStyle, DefaultSizeStyle, Editor, react, type TLShapeId } from "tldraw"

const colors={black:"currentColor", red:"#e54d45", orange:"#ec8b3a",green:"#269b55",blue:"#246bfb",violet:"#8a57d8"} as const
const tools={draw:"画笔",highlight:"荧光",eraser:"橡皮",select:"选择",text:"文字"} as const

export class PencilTools {
  private previous = "draw"
  private current = "select"
  private palette = document.createElement("dialog")
  private ask = document.createElement("button")
  private hideTimer?: number
  private stop: ()=>void
  private stopChanges: ()=>void
  private lastPulse = -Infinity
  private snapped = false

  constructor(private editor:Editor, private post:(event:Record<string,unknown>)=>void) {
    this.palette.className="quick-palette"
    this.palette.setAttribute("aria-label","画笔工具盘")
    this.palette.onclick=event=>{if(event.target===this.palette)this.palette.close()}
    document.body.append(this.palette)
    this.ask.className="ask-region"
    this.ask.textContent="问这一区域"
    document.addEventListener("pointerdown",this.hideAsk,true)
    window.addEventListener("resize",this.hideAsk)
    this.stop = react("Pencil tools",()=>{
      const tool = editor.getCurrentToolId()
      if(tool !== this.current){
        this.previous = this.current
        this.current = tool
        this.hideAsk()
      }
      const snapped = editor.snaps.getIndicators().length>0
      if (snapped && !this.snapped) this.pulse("alignment")
      this.snapped=snapped
    })
    this.stopChanges=editor.sideEffects.registerAfterChangeHandler("shape",(before,after)=>{
      if(editor.getCurrentToolId()==="draw" && before.type==="draw" && after.type==="draw" && after.props.isClosed && after.props.isComplete && !before.props.isComplete){
        this.pulse("path")
        if(window.webkit?.messageHandlers?.board) this.offerRegion(after.id)
      }
    })
  }

  private hideAsk=(event?:Event)=>{
    if(event?.target===this.ask) return
    clearTimeout(this.hideTimer)
    this.ask.remove()
    this.ask.onclick=null
  }

  private offerRegion(id:TLShapeId){
    this.hideAsk()
    const bounds=this.editor.getShapePageBounds(id)
    if(!bounds || Math.min(bounds.w,bounds.h)*this.editor.getZoomLevel()<38) return
    const top=this.editor.pageToScreen({x:bounds.center.x,y:bounds.minY})
    const bottom=this.editor.pageToScreen({x:bounds.center.x,y:bounds.maxY})
    const y=bottom.y+60<innerHeight-76 ? bottom.y+8 : top.y-52
    if(y<56 || y+44>innerHeight-76) return
    this.ask.style.left=Math.max(8,Math.min(innerWidth-120,bottom.x-56))+"px"
    this.ask.style.top=y+"px"
    this.ask.onclick=()=>{
      this.hideAsk()
      if(!this.editor.getShape(id)) return
      this.editor.complete().setCurrentTool("select").select(id)
      window.board?.receive({type:"capture",purpose:"ask"})
    }
    document.body.append(this.ask)
    this.hideTimer=window.setTimeout(this.hideAsk,6000)
  }

  private pulse(kind:"path"|"alignment"){
    if(!this.editor.inputs.getIsPen() || performance.now()-this.lastPulse<150) return
    const {x,y}=this.editor.inputs.getCurrentScreenPoint()
    this.lastPulse=performance.now()
    this.post({type:"haptic",kind,x,y})
  }

  change(action:string) {
    if(action==="palette") return this.showPalette()
    this.palette.close()
    const target = action==="switchEraser"
      ? (this.current==="eraser"?this.previous:"eraser")
      : action==="switchPrevious"?this.previous:action
    this.editor.complete().setCurrentTool(target)
  }

  private showPalette(){
    const dlg=this.palette,editor=this.editor
    if(dlg.open) return dlg.close()
    dlg.replaceChildren()
    const row=()=>{
      const section=document.createElement("section")
      dlg.append(section)
      return (label:string,action:()=>void,pressed=false,color?:string)=>{
        const button=document.createElement("button")
        button.setAttribute("aria-label",label)
        button.setAttribute("aria-pressed",String(pressed))
        if(color){
          const swatch=document.createElement("span")
          swatch.style.backgroundColor=color
          button.append(swatch)
        }else button.textContent=label
        button.onclick=()=>{dlg.close();action()}
        section.append(button)
      }
    }
    const tool=row()
    for(const [id,name] of Object.entries(tools)) tool(name,()=>this.change(id),id===this.current)
    const ink=row()
    const labels=["黑色","红色","橙色","绿色","蓝色","紫色"]
    Object.keys(colors).forEach((key,i)=>{
      const color=key as keyof typeof colors
      ink(labels[i],()=>{
        if(this.current!=="highlight") this.change("draw")
        editor.setStyleForNextShapes(DefaultColorStyle,color)
      },editor.getStyleForNextShape(DefaultColorStyle)===color,colors[color])
    })
    const width=row()
    const names={s:"细",m:"中",l:"粗",xl:"加粗"}
    for(const key of Object.keys(names) as Array<keyof typeof names>){
      width(names[key],()=>{
        if(this.current!=="highlight") this.change("draw")
        editor.setStyleForNextShapes(DefaultSizeStyle,key)
      },editor.getStyleForNextShape(DefaultSizeStyle)===key)
    }
    width("撤销",()=>editor.undo())
    width("重做",()=>editor.redo())
    dlg.showModal()
    const {x,y}=editor.inputs.getCurrentScreenPoint()
    const left=x>0?x-dlg.offsetWidth/2:(innerWidth-dlg.offsetWidth)/2
    const top=y>dlg.offsetHeight+28?y-dlg.offsetHeight-24:y+24
    dlg.style.left=Math.max(4,Math.min(innerWidth-dlg.offsetWidth-4,left))+"px"
    dlg.style.top=Math.max(4,Math.min(innerHeight-dlg.offsetHeight-4,top))+"px"
  }
  dispose(){
    this.stop()
    this.stopChanges()
    this.hideAsk()
    document.removeEventListener("pointerdown",this.hideAsk,true)
    window.removeEventListener("resize",this.hideAsk)
    this.palette.remove()
  }
}

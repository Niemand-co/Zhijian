import { createRoot } from "react-dom/client"
import { inlineBase64AssetStore, Tldraw, type TLUiAssetUrlOverrides, type TLUiOverrides } from "tldraw"
import {mount, native, post} from "./bridge"
import "tldraw/tldraw.css"
import "./board.css"

declare const BOARD_ASSETS: TLUiAssetUrlOverrides
declare const BOARD_LICENSE: string

const insertPhoto=()=>post({type:"insertPhoto"})
const overrides: TLUiOverrides = {
  actions(_editor,actions) {
    if(!native()) return actions
    return {
      ...actions,
      "insert-media":{...actions["insert-media"], onSelect:insertPhoto},
      "export-as-png":{...actions["export-as-png"], onSelect:()=>window.board?.receive({type:"capture",purpose:"export"})},
    }
  },
  tools(_editor,tools){
    return native()? {...tools,asset:{...tools.asset,onSelect:insertPhoto}} : tools
  }
}

createRoot(document.getElementById("app")!).render(
  <Tldraw
    locale="zh-cn" assetUrls={BOARD_ASSETS} licenseKey={BOARD_LICENSE || undefined}
    assets={inlineBase64AssetStore} overrides={overrides} onMount={mount}
    maxImageDimension={4096} maxAssetSize={24*1024*1024}
  />
)

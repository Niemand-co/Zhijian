import { Box, Editor, type TLPageId, type TLShapeId } from "tldraw"

export type BoardLocation = {
  page: TLPageId
  shapes: TLShapeId[]
  bounds: {x:number; y:number; w:number; h:number}
}

export function locationAtCapture(editor:Editor,bounds:Box):BoardLocation {
  const {x,y,w,h}=bounds
  return {
    page:editor.getCurrentPageId(),
    shapes:[...editor.getSelectedShapeIds()],
    bounds:{x,y,w,h}
  }
}

export function revisit(editor:Editor,location:BoardLocation) {
  editor.complete().setCurrentTool("select")
  // Prefer living objects if a user has moved or resized the selection.
  const items=location.shapes.filter(id=>editor.getShape(id))
  const page=items.length ? editor.getAncestorPageId(items[0]) : location.page
  if(!page || !editor.getPage(page)) throw new Error("原画布页面已移除，提问时的图片仍保存在对话中。")
  if(page!==editor.getCurrentPageId()) editor.setCurrentPage(page)
  editor.setSelectedShapes(items.filter(id=>editor.getAncestorPageId(id)===page))
  const {x,y,w,h}=location.bounds
  const live=editor.getSelectionPageBounds()
  editor.zoomToBounds(live || new Box(x,y,w,h), {inset:live ? 96 : 0})
}

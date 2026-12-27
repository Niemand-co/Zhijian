import SwiftUI
import UniformTypeIdentifiers

struct BoardPane: View {
    let work: Workspace
    let isCompact: Bool
    let canSwipe: Bool
    let setBoardOpen: (Bool) -> Void
    @State private var importFiles = false
    @State private var dropActive = false
    @State private var confirmBackup = false
    @AppStorage("feedback") private var feedback = true
    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:0) {
                if isCompact || work.focusBoard {
                    RoundAction(title:"返回对话",icon:"sidebar.left") {
                        work.compactChat = true
                        work.focusBoard = false
                    }
                }
                HStack(spacing:0) {
                    Text("画布").font(.headline).padding(.leading,8).lineLimit(1)
                        .accessibilityIdentifier("boardTitle")
                        .accessibilityHint("在标题栏向右滑动可收起画布")
                    if work.transferringBoard { ProgressView().controlSize(.small) }
                    Spacer(minLength:2)
                }
                .frame(minHeight:58)
                .workspaceSwipes(in:.boardTitle,enabled:canSwipe,setBoardOpen:setBoardOpen)
                RoundAction(title:"插入图片",icon:"photo.badge.plus",id:"boardInsertPhoto") { work.pickPhoto(toChat:false) }
                RoundAction(title:"原生手写",icon:"pencil.tip.crop.circle",id:"beginSketch") { work.pencil = PencilPageRequest() }
                Button { work.board.request("ask") } label: {
                    ViewThatFits(in:.horizontal) {
                        Label("提问",systemImage:"bubble.left.and.text.bubble.right").fixedSize()
                        Image(systemName:"bubble.left.and.text.bubble.right")
                    }.font(.subheadline.weight(.medium)).padding(.horizontal,8).frame(minHeight:36)
                }
                .buttonStyle(.glass).tint(.blue).accessibilityLabel("引用选区提问").accessibilityIdentifier("boardAsk")
                .disabled(!work.board.ready)
                Menu {
                    Button("批注选区或当前画面",systemImage:"pencil.and.scribble") { work.board.request("pencil") }
                    if !work.room.pages.isEmpty {
                        Menu("继续编辑手写页",systemImage:"doc.on.doc") {
                            ForEach(work.room.pages) { item in
                                Button(item.label) { work.edit(item) }
                            }
                        }
                    }
                    Button("从文件插入图片",systemImage:"folder") { importFiles = true }
                    Button("粘贴图片",systemImage:"doc.on.clipboard") { work.pastePhoto(toChat:false) }
                    Button("导出选区或当前画面",systemImage:"square.and.arrow.up") { work.board.request("export") }
                    if work.room.route == .codex && work.host?.isDirect == false && work.room.hostKey == work.host?.identity {
                        Section("仅当前 Codex 任务") {
                            Button("保存画布到工作站",systemImage:"square.and.arrow.up.on.square") {
                                confirmBackup = true
                            }.disabled(work.transferringBoard || work.running || !work.board.ready)
                            Button("载入工作站画布副本",systemImage:"square.and.arrow.down") {
                                work.transferBoard(upload:false)
                            }.disabled(work.transferringBoard || work.running)
                        }
                    }
                    Button("显示画笔工具盘",systemImage:"paintpalette") {
                        work.board.send(["type":"pencil","action":"palette"])
                    }
                    Toggle("画布触觉反馈",systemImage:"hand.tap",isOn:$feedback)
                    Button("收起画布",systemImage:"xmark") { work.showBoard(false) }
                } label: {
                    Image(systemName:"ellipsis").frame(width:44,height:44).contentShape(Rectangle())
                }.foregroundStyle(.primary).accessibilityLabel("画布操作").accessibilityIdentifier("boardMenu")
                .confirmationDialog("保存画布到工作站？",isPresented:$confirmBackup,titleVisibility:.visible) {
                    Button("保存当前版本") { work.transferBoard(upload:true) }
                } message: {
                    Text("本次会把整张画布、手写原稿和本任务的引用图保存到配对电脑，包含已放上画布的文字与图片。不会上传草稿或对话正文。每次修改后请重新保存。")
                }
                if !isCompact {
                    RoundAction(title:work.focusBoard ? "退出全屏" : "全屏画布",
                                icon:work.focusBoard ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                                id:"boardFocus") { work.focusBoard.toggle() }
                }
            }
            .padding(.horizontal,8).frame(minHeight:58)
            Divider()
            ZStack {
                EmbeddedBoard(engine:work.board).id(work.board.id)
                if !work.board.ready {
                    if let error = work.board.error {
                        ContentUnavailableView {
                            Label("画布未加载",systemImage:"square.dashed")
                        } description: { Text(error) } actions: { Button("重新加载") { work.board.reload() } }
                    } else { ProgressView("正在打开画布…") }
                }
                if dropActive { RoundedRectangle(cornerRadius:16).stroke(.blue,lineWidth:3).padding(4).allowsHitTesting(false) }
            }
            .overlay(alignment:.top) {
                if work.board.ready, let error = work.board.error {
                    Button { work.board.error = nil } label: {
                        Label(error,systemImage:"xmark.circle.fill").font(.callout).padding(12)
                    }.background(.regularMaterial,in:RoundedRectangle(cornerRadius:16)).padding()
                }
            }
            .onDrop(of:[.image],isTargeted:$dropActive) { providers in
                for provider in providers.prefix(6) where provider.canLoadObject(ofClass: UIImage.self) {
                    let target = work.room.id
                    _ = provider.loadObject(ofClass:UIImage.self) { object, _ in
                        if let image = object as? UIImage {
                            Task { @MainActor in if target == work.room.id { work.accept(image,toChat:false) } }
                        }
                    }
                }
                return true
            }
        }
        .fileImporter(isPresented:$importFiles,allowedContentTypes:[.image],allowsMultipleSelection:true) { result in
            do {
                for url in try result.get().prefix(6) {
                    let permission = url.startAccessingSecurityScopedResource()
                    defer { if permission { url.stopAccessingSecurityScopedResource() } }
                    guard let image = UIImage(data:try Data(contentsOf:url)) else { throw AppIssue("无法读取图片。") }
                    work.accept(image,toChat:false,name:url.lastPathComponent)
                }
            } catch { work.warning = error.localizedDescription }
        }
    }
}

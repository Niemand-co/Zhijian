import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

@main struct CanvasApp: App {
    @State private var workspace = Workspace()
    var body: some Scene {
        WindowGroup { Studio(work:workspace) }
    }
}

struct Studio: View {
    @Bindable var work: Workspace
    @Environment(\.scenePhase) private var scene
    @State private var selection: [PhotosPickerItem] = []
    @State private var dragStart: Double?
    @State private var drawerDrag: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var transition: Animation? { reduceMotion ? nil : .snappy(duration:0.25) }
    private func hideKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to:nil, from:nil, for:nil)
    }

    var body: some View {
        GeometryReader { geo in
            let split = geo.size.width >= 710
            let board = work.room.boardOpen && (split || !work.compactChat)
            let chat = !board || (split && !work.focusBoard)
            let dual = board && chat
            let canSwipe = !work.historyOpen && work.panel == nil && work.pencil == nil && work.voice.mode == .idle
            let changeBoard: (Bool) -> Void = { open in
                guard !work.historyOpen, open != board else { return }
                hideKeyboard()
                withAnimation(transition) { work.showBoard(open) }
            }
            let width = geo.size.width
            let drawerWidth = min(374, width * 0.88)
            let chatWidth: CGFloat = !dual ? (chat ? width : 0) :
                min(max(314, width * work.room.split), width - 373)
            HStack(spacing:0) {
                ChatPane(work:work, wide:!dual, compact:!split)
                    .frame(width:chat ? chatWidth : max(314,width * work.room.split))
                    .frame(width:chatWidth)
                    .clipped().opacity(chat ? 1 : 0)
                    .accessibilityHidden(!chat).allowsHitTesting(chat)
                    .workspaceSwipes(in:dual ? .splitChat : .chat, enabled:chat && canSwipe,
                        onSlide:{ distance in drawerDrag = min(drawerWidth, distance) },
                        onRelease:{ open in
                            withAnimation(transition) {
                                if open && !board { work.historyOpen = true }
                                drawerDrag = 0
                            }
                        },
                        dismissKeyboard:hideKeyboard,
                        setBoardOpen:changeBoard)
                if dual {
                    Rectangle().fill(Color(uiColor:.separator)).frame(width:0.5)
                        .overlay {
                            Capsule().fill(.secondary.opacity(dragStart == nil ? 0.44 : 1))
                                .frame(width:5,height:45).frame(width:26,height:142)
                                .contentShape(Rectangle())
                                .gesture(DragGesture(minimumDistance:1, coordinateSpace:.global)
                                    .onChanged { value in
                                        let start = dragStart ?? chatWidth
                                        dragStart = start
                                        work.room.split = min(max(314,start+value.translation.width),width-373)/width
                                    }
                                    .onEnded { _ in dragStart = nil; work.save() })
                                .onTapGesture(count:2) { work.room.split = 0.36; work.save() }
                                .accessibilityLabel("调整对话与画布宽度")
                                .accessibilityAdjustableAction { direction in
                                    work.room.split = min(0.68,max(0.28,work.room.split + (direction == .increment ? 0.05 : -0.05)))
                                    work.save()
                                }
                        }.zIndex(2)
                }
                // BoardEngine retains its WKWebView, undo stack and camera. Detach the
                // entire pane when closed so VoiceOver cannot enter a hidden editor.
                if board {
                    BoardPane(work:work,isCompact:!split,canSwipe:canSwipe,setBoardOpen:changeBoard)
                        .frame(width:width-chatWidth-(dual ? 0.5 : 0))
                        .clipped()
                }
            }
            .frame(width:geo.size.width,height:geo.size.height,alignment:.leading)
            .background(Color(uiColor:.systemBackground))
            .accessibilityHidden(work.historyOpen)
            .allowsHitTesting(!work.historyOpen)
            .overlay(alignment:.leading) {
                if work.historyOpen || drawerDrag > 0 {
                    HistoryDrawer(work:work, width:drawerWidth, distance:drawerDrag)
                        .transition(.opacity)
                        .allowsHitTesting(work.historyOpen)
                }
            }
            .animation(transition, value:work.historyOpen)
            .onChange(of:board) { drawerDrag = 0 }
            .onChange(of:chat) { if !chat { hideKeyboard(); drawerDrag = 0 } }
            .onChange(of:work.historyOpen) {
                hideKeyboard()
                if work.historyOpen { work.voice.end(in:work,keepInput:true) }
            }
        }
        .sheet(item:$work.panel) { page in
            switch page {
            case .settings: SettingsView(work:work)
            case .remote: RemoteView(work:work)
            case .handoff: HandoffView(work:work)
            }
        }
        .fullScreenCover(isPresented:Binding(get:{ work.voice.mode == .conversation },set:{ if !$0 { work.voice.end(in:work) } }),onDismiss:{
            if work.voiceSetup { work.voiceSetup = false; work.panel = .settings }
        }) {
            VoiceConversation(work:work)
        }
        .fullScreenCover(item:$work.pencil) { page in
            PencilEditor(background:page.base,drawingData:page.drawing) { image, data in
                work.commit(page,rendered:image,drawing:data)
            }
        }
        .sheet(item:$work.share) { item in ShareImage(image:item.image) }
        .photosPicker(isPresented:$work.showPhotos,selection:$selection,maxSelectionCount:6,selectionBehavior:.ordered,matching:.images)
        .onChange(of:selection) {
            guard !selection.isEmpty else { return }
            let items = selection, target = work.photoToChat, original = work.room.id
            selection = []
            Task {
                for item in items {
                    guard let data = try? await item.loadTransferable(type:Data.self), let image = UIImage(data:data)
                    else { work.warning = "这张照片无法读取。"; continue }
                    guard work.room.id == original else { break }
                    work.accept(image,toChat:target)
                }
            }
        }
        .alert("提示",isPresented:Binding(get:{ work.warning != nil && work.panel == nil },set:{ if !$0 { work.warning = nil } })) {
            Button("好",role:.cancel) {}
        } message: { Text(work.warning ?? "") }
        .onChange(of:scene) {
            if scene == .background { work.voice.end(in:work,keepInput:true) }
            if scene != .active { work.persist() }
        }
        .onChange(of:work.panel) { if work.panel != nil { work.voice.end(in:work,keepInput:true) } }
        .onChange(of:work.pencil?.id) { if work.pencil != nil { work.voice.end(in:work,keepInput:true) } }
        .onChange(of:work.showPhotos) { if work.showPhotos { work.voice.end(in:work,keepInput:true) } }
        .onChange(of:work.room.draft) { work.saveSoon() }
        .overlay(alignment:.top) {
            if let toast = work.toast {
                Text(toast).font(.callout).padding(.horizontal,18).padding(.vertical,10)
                    .background(.regularMaterial,in:Capsule()).padding(.top,55).allowsHitTesting(false)
            }
        }
    }
}

private struct HistoryDrawer: View {
    let work: Workspace
    let width: CGFloat
    let distance: CGFloat
    @GestureState private var closing: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let position = max(0,(work.historyOpen ? width : distance) - closing)
        let close = DragGesture(minimumDistance:14,coordinateSpace:.global)
            .updating($closing) { value, current, _ in
                if -value.translation.width > abs(value.translation.height) * 1.3 {
                    current = min(width,-value.translation.width)
                }
            }
            .onEnded { value in
                let dx = -value.translation.width
                if dx > abs(value.translation.height) * 1.3 && (dx > width * 0.28 || (dx > 24 && -value.predictedEndTranslation.width > width * 0.5)) {
                    work.historyOpen = false
                }
            }
        ZStack(alignment:.leading) {
            Color.black.opacity(0.24 * position / width)
                .ignoresSafeArea()
                .onTapGesture { work.historyOpen = false }
                .accessibilityHidden(true)
            HistoryView(work:work)
                .frame(width:width)
                .background(Color(uiColor:.systemGroupedBackground).ignoresSafeArea())
                .shadow(color:.black.opacity(0.12),radius:16,x:6)
                .offset(x:position-width)
                .transition(reduceMotion ? .opacity : .move(edge:.leading))
                .accessibilityAction(.escape) { work.historyOpen = false }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(close)
    }
}

struct RoundAction: View {
    let title: String
    let icon: String
    var id = ""
    let action: () -> Void
    var body: some View {
        Button(action:action) {
            Image(systemName:icon).font(.system(size:18,weight:.medium))
                .frame(width:44,height:44).contentShape(Circle())
        }.buttonStyle(.plain).accessibilityLabel(title).accessibilityIdentifier(id).help(title)
    }
}

struct ShareImage: UIViewControllerRepresentable {
    let image: UIImage
    func makeUIViewController(context:Context) -> UIActivityViewController {
        UIActivityViewController(activityItems:[image], applicationActivities:nil)
    }
    func updateUIViewController(_ controller:UIActivityViewController, context:Context) {}
}

struct BrandMark: View {
    var body: some View {
        Image(systemName:"bubble.left.fill").font(.system(size:58,weight:.medium))
            .foregroundStyle(.blue.gradient)
            .overlay { Image(systemName:"scribble").font(.system(size:27,weight:.semibold)).foregroundStyle(.white).offset(y:-3) }
            .accessibilityHidden(true)
    }
}

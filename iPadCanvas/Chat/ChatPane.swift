import SwiftUI

struct ChatPane: View {
    let work: Workspace
    let wide: Bool
    let compact: Bool
    var body: some View {
        VStack(spacing:0) {
            ChatHeader(work:work,wide:wide,compact:compact)
            if work.room.lines.isEmpty {
                Welcome(work:work,wide:wide)
            } else {
                Transcript(work:work).id(work.room.id)
            }
            if let question = work.approvals.first {
                ApprovalBar(work:work, approval:question)
            }
            Composer(work:work)
                .frame(maxWidth:800)
                .padding(.horizontal,wide ? 24 : 13)
                .padding(.bottom,12)
        }
    }
}

private struct ChatHeader: View {
    let work: Workspace
    let wide: Bool
    let compact: Bool
    var body: some View {
        HStack(spacing:0) {
            RoundAction(title:"历史记录",icon:"sidebar.left",id:"history") { work.historyOpen = true }
            Menu {
                ForEach(ModelRoute.allCases) { route in
                    Button {
                        work.select(route)
                    } label: {
                        Label(route.title + (route == .api ? " · 独立计费" : ""),
                              systemImage: route == work.room.route ? "checkmark" : route.icon)
                    }
                }
                Divider()
                Button("打开远端任务",systemImage:"list.bullet.rectangle") { work.panel = .remote }
                Button("连接设置",systemImage:"gearshape") { work.panel = .settings }
            } label: {
                HStack(spacing:5) {
                    Text(work.room.route.title).font(.headline).lineLimit(1).minimumScaleFactor(0.8)
                    Image(systemName:"chevron.down").font(.caption2.bold()).foregroundStyle(.secondary)
                }.padding(.horizontal,6).frame(height:44)
            }.foregroundStyle(.primary).disabled(work.running)
            Spacer(minLength:0)
            if wide && !compact {
                RoundAction(title:"连接设置",icon:"gearshape",id:"settings") { work.panel = .settings }
            }
            RoundAction(title:"新对话",icon:"square.and.pencil",id:"newChat") { work.newChat() }
                .disabled(work.running).keyboardShortcut("n")
            RoundAction(title:work.room.boardOpen && (!compact || !work.compactChat) ? "收起画布" : "打开画布",
                        icon:work.room.boardOpen ? "rectangle.righthalf.inset.filled" : "rectangle.split.2x1",id:"toggleBoard") {
                work.showBoard(!work.room.boardOpen || (compact && work.compactChat))
            }
            .foregroundStyle(work.room.boardOpen ? Color.accentColor : Color.primary)
            .keyboardShortcut("b",modifiers:[.command,.shift])
        }
        .padding(.horizontal,wide ? 12 : 5).frame(minHeight:58)
    }
}

private struct Welcome: View {
    let work: Workspace
    let wide: Bool
    var body: some View {
        ViewThatFits(in:.vertical) {
            VStack(spacing:22) {
                BrandMark()
                Text(work.room.route == .codex ? "今天要做什么？" : "想先聊点什么？")
                    .font(wide ? .largeTitle.bold() : .title2.bold()).multilineTextAlignment(.center)
                ViewThatFits(in:.horizontal) {
                    HStack(spacing:10) { QuickActions(work:work) }.fixedSize()
                    VStack(spacing:10) { QuickActions(work:work) }
                }
                .buttonStyle(.glass)
                .controlSize(.large)
                .font(.callout)
            }
            .padding(12)
            Text("开始新对话").font(.title3.bold())
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }
}

private struct QuickActions: View {
    let work: Workspace
    var body: some View {
        if !work.room.boardOpen {
            Button { work.showBoard() } label: { Label("打开画布",systemImage:"square.on.square") }
            Button { work.pencil = PencilPageRequest() } label: { Label("手写草图",systemImage:"pencil.tip.crop.circle") }
                .accessibilityIdentifier("beginSketch")
        } else {
            Button { work.board.request("ask") } label: { Label("引用画面",systemImage:"viewfinder") }
                .disabled(!work.board.ready)
        }
        Button { work.panel = .remote } label: { Label("远端 Codex",systemImage:"terminal") }.accessibilityIdentifier("openCodex")
    }
}

private struct Transcript: View {
    let work: Workspace
    @State private var follow = true
    @State private var userScroll = false
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment:.leading,spacing:24) {
                    ForEach(work.room.lines) { line in
                        LineView(work:work,line:line)
                    }
                    if !work.status.isEmpty {
                        HStack { ProgressView().controlSize(.small); Text(work.status).lineLimit(3) }
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Color.clear.frame(height:1).id("end")
                }
                .frame(maxWidth:780,alignment:.leading).frame(maxWidth:.infinity)
                .padding(.horizontal,20).padding(.top,14)
            }
            .scrollDismissesKeyboard(.interactively)
            .onScrollPhaseChange { _, phase in
                userScroll = phase == .interacting || phase == .decelerating
            }
            .onScrollGeometryChange(for:Bool.self) { metrics in
                metrics.contentSize.height - metrics.visibleRect.maxY < 75
            } action: { _, atBottom in if userScroll || atBottom { follow = atBottom } }
            .onAppear { proxy.scrollTo("end",anchor:.bottom) }
            .onChange(of:work.jump) { follow = true; proxy.scrollTo("end",anchor:.bottom) }
            .onChange(of:work.room.lines.last?.text.count) {
                if follow && !userScroll { proxy.scrollTo("end",anchor:.bottom) }
            }
            .overlay(alignment:.bottom) {
                if !follow {
                    Button { follow = true; proxy.scrollTo("end",anchor:.bottom) } label: {
                        Image(systemName:"arrow.down").padding(5)
                    }.buttonStyle(.glass).buttonBorderShape(.circle).padding(6).accessibilityLabel("回到底部")
                }
            }
        }
    }
}

private struct LineView: View {
    let work: Workspace
    let line: ChatLine
    var body: some View {
        let fromUser = line.role == "user"
        VStack(alignment:fromUser ? .trailing : .leading,spacing:8) {
            if !fromUser, let route = line.route, route != work.room.route {
                Label(route.title,systemImage:route.icon).font(.caption).foregroundStyle(.secondary)
            }
            if !line.pictures.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(line.pictures) { pic in
                            Button { work.locate(pic) } label: {
                                VStack(alignment:.leading,spacing:4) {
                                    Thumbnail(picture:pic, width:116,height:78)
                                    Label(pic.label,systemImage:"arrow.up.right").font(.caption)
                                }
                            }
                            .contextMenu {
                                Button("放到画布",systemImage:"square.on.square") { work.put(pic) }
                                Button("引用图片",systemImage:"quote.bubble") { work.attach(pic) }
                                Button("分享图片",systemImage:"square.and.arrow.up") {
                                    if let image = pic.image { work.share = ExportedImage(image:image) }
                                }
                            }
                        }
                    }
                }.scrollIndicators(.hidden)
            }
            if !line.text.isEmpty {
                if fromUser {
                    Text(line.text).padding(.horizontal,15).padding(.vertical,11)
                        .background(Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:20))
                        .textSelection(.enabled)
                } else if line.failed {
                    Text(line.text).foregroundStyle(.secondary).textSelection(.enabled)
                } else {
                    RichAnswer(text:line.text)
                }
                HStack(spacing:18) {
                    Button { UIPasteboard.general.string = line.text; work.notify("已复制") } label: { Image(systemName:"doc.on.doc") }
                        .accessibilityLabel("复制")
                    Button { work.putText(line) } label: { Image(systemName:"square.on.square") }
                        .accessibilityLabel("放到画布")
                    if fromUser {
                        Button {
                            work.room.draft = line.text
                            work.room.attachments = line.pictures
                            work.compose = UUID()
                        } label: { Image(systemName:"pencil") }
                        .accessibilityLabel("重新编辑").disabled(work.running)
                    } else if line.failed {
                        Button("重新编辑") {
                            if let previous = work.room.lines.prefix(while:{$0.id != line.id}).last(where:{$0.role == "user"}) {
                                work.room.draft = previous.text
                                work.room.attachments = previous.pictures
                                work.compose = UUID()
                            }
                        }
                    }
                }.font(.footnote).foregroundStyle(.secondary).buttonStyle(.plain).frame(minHeight:28)
            }
            if let notice = line.notice {
                Label(notice,systemImage:"exclamationmark.triangle").font(.footnote).foregroundStyle(.secondary)
            }
        }.frame(maxWidth:.infinity,alignment:fromUser ? .trailing : .leading)
    }
}

private struct RichAnswer: View {
    let text: String
    var body: some View {
        let chunks = text.components(separatedBy:"\u{60}\u{60}\u{60}")
        VStack(alignment:.leading,spacing:12) {
            ForEach(Array(chunks.enumerated()),id:\.offset) { n, part in
                if n.isMultiple(of:2) {
                    let md = try? AttributedString(markdown:part.trimmingCharacters(in:.newlines),
                                                   options:.init(interpretedSyntax:.inlineOnlyPreservingWhitespace))
                    Text(md ?? AttributedString(part)).lineSpacing(5).textSelection(.enabled)
                } else {
                    let parts = part.split(separator:"\n",maxSplits:1,omittingEmptySubsequences:false)
                    let code = String(parts.last ?? "")
                    VStack(alignment:.leading) {
                        HStack {
                            Text(parts.count > 1 ? String(parts[0]) : "代码")
                            Spacer()
                            Button("复制代码") { UIPasteboard.general.string = code }
                        }.font(.caption)
                        ScrollView(.horizontal) { Text(code).font(.system(.footnote,design:.monospaced)).textSelection(.enabled) }
                    }.padding(13).background(Color(uiColor:.secondarySystemBackground),in:RoundedRectangle(cornerRadius:14))
                }
            }
        }
    }
}

struct Thumbnail: View {
    let picture: Picture
    let width:CGFloat
    let height:CGFloat
    @State private var image: UIImage?
    var body: some View {
        ZStack {
            Color(uiColor:.tertiarySystemFill)
            if let image { Image(uiImage:image).resizable().scaledToFit() }
        }.frame(width:width,height:height).clipShape(RoundedRectangle(cornerRadius:10))
            .task(id:picture.id) { image = await picture.image?.byPreparingThumbnail(ofSize:CGSize(width:width*2,height:height*2)) }
    }
}

struct ApprovalBar: View {
    let work: Workspace
    let approval: Approval
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            Label("远端操作需要确认",systemImage:"lock.shield").font(.headline)
            ScrollView { Text(approval.prompt).font(.system(.caption,design:.monospaced)).textSelection(.enabled) }
                .frame(maxHeight:160)
            HStack {
                Button("拒绝",role:.destructive) { work.answer(approval,allow:false) }
                Spacer()
                Button("仅允许这次") { work.answer(approval,allow:true) }.buttonStyle(.borderedProminent)
            }
        }.padding().background(.regularMaterial,in:RoundedRectangle(cornerRadius:18)).padding()
    }
}

private struct Composer: View {
    @Bindable var work: Workspace
    @FocusState private var focused: Bool
    var body: some View {
        VStack(alignment:.leading,spacing:7) {
            VStack(spacing:4) {
                if !work.room.attachments.isEmpty {
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(work.room.attachments) { pic in
                                VStack(alignment:.leading,spacing:4) {
                                    Thumbnail(picture:pic,width:94,height:62)
                                    Text(pic.label).font(.caption2).foregroundStyle(.secondary)
                                }
                                .overlay(alignment:.topTrailing) {
                                    Button { work.room.attachments.removeAll { $0.id == pic.id }; work.saveSoon() } label: {
                                        Image(systemName:"xmark.circle.fill").symbolRenderingMode(.palette)
                                            .foregroundStyle(.white,.black.opacity(0.72)).padding(4)
                                    }.accessibilityLabel("移除附件").accessibilityIdentifier("composerAttachment")
                                }
                            }
                        }.padding(.horizontal,8)
                    }.scrollIndicators(.hidden)
                }
                if work.voice.mode == .dictation {
                    DictationBar(work:work)
                } else {
                HStack(alignment:.bottom,spacing:3) {
                    Menu {
                        Button("添加照片",systemImage:"photo") { work.pickPhoto(toChat:true) }
                        Button("粘贴图片",systemImage:"doc.on.clipboard") { work.pastePhoto(toChat:true) }
                        Button("新建手写页",systemImage:"pencil.tip") { work.pencil = PencilPageRequest() }
                        Button("引用画布",systemImage:"viewfinder") {
                            work.showBoard()
                            work.board.request("ask")
                        }
                        Button("打开远端任务",systemImage:"terminal") { work.panel = .remote }
                    } label: {
                        Image(systemName:"plus").font(.title3).frame(width:42,height:44)
                    }.foregroundStyle(.primary).accessibilityLabel("添加")
                    TextField("输入消息",text:$work.room.draft,axis:.vertical)
                        .lineLimit(1...7).padding(.vertical,11).focused($focused).accessibilityIdentifier("composer")
                    if !work.running {
                        RoundAction(title:"语音输入",icon:"mic",id:"dictate") {
                            focused = false
                            work.voice.begin(.dictation,in:work)
                        }
                    }
                    if !work.running && work.room.attachments.isEmpty && work.room.draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                        Button {
                            focused = false
                            work.voice.begin(.conversation,in:work)
                        } label: {
                            Image(systemName:"waveform").font(.system(size:18,weight:.semibold))
                                .foregroundStyle(Color(uiColor:.systemBackground))
                                .frame(width:37,height:37).background(Color.primary,in:Circle()).frame(width:44,height:44)
                        }.accessibilityLabel("语音聊天").accessibilityIdentifier("voiceChat")
                    } else {
                    Button {
                        if work.running { work.stop() }
                        else { work.send(); focused = false }
                    } label: {
                        Image(systemName: work.running ? "stop.fill" : "arrow.up")
                            .font(.system(size:work.running ? 14 : 19,weight:.bold))
                            .foregroundStyle(Color(uiColor:.systemBackground))
                            .frame(width:37,height:37).background(Color.primary,in:Circle()).frame(width:44,height:44)
                    }
                    .accessibilityLabel(work.running ? "停止生成" : "发送")
                    .accessibilityIdentifier("send")
                    .keyboardShortcut(.return,modifiers:.command)
                    .disabled(!work.running && work.room.draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && work.room.attachments.isEmpty)
                    }
                }
                }
            }.padding(6).background(Color(uiColor:.systemBackground),in:RoundedRectangle(cornerRadius:28))
                .overlay(RoundedRectangle(cornerRadius:28).stroke(Color.secondary.opacity(0.25),lineWidth:0.75))
                .shadow(color:.black.opacity(0.07),radius:12,y:3)
            Button { work.panel = work.room.route == .codex ? .remote : .settings } label: {
                Label(caption,systemImage:work.room.route == .local ? "ipad" : (work.host == nil ? "link" : "desktopcomputer"))
                    .font(.caption).lineLimit(1).foregroundStyle(.secondary)
            }.frame(maxWidth:.infinity)
        }
        .onChange(of:work.compose) { focused = true }
        .onChange(of:work.room.route) { if work.voice.mode == .dictation { work.voice.end(in:work,keepInput:true) } }
    }
    private var caption:String {
        switch work.room.route {
        case .local: return work.voice.localAvailable ? "Apple 设备端模型 · 不使用订阅额度" : "Apple 设备端模型暂不可用 · 查看设置"
        case .api: return "OpenAI API · 独立计费"
        case .chat: return work.host == nil ? "连接工作站以开始对话" : work.account?.displayName ?? "Codex 主机 · 查看账号与用量"
        case .codex:
            guard let host = work.host, host.identity == work.room.hostKey else { return "重新选择 Codex 电脑与项目" }
            return host.isDirect ? host.destination + " · 只读" : host.displayName + " · " + (work.health?.project ?? "工作站")
        }
    }
}

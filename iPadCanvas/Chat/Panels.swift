import SwiftUI
import FoundationModels

struct HistoryView: View {
    let work: Workspace
    @State private var search = ""
    @State private var rename: UUID?
    @State private var title = ""
    @State private var deleting: UUID?
    var body: some View {
        let rooms = ([work.room]+work.other).filter { item in
            search.isEmpty || item.title.localizedCaseInsensitiveContains(search) || item.lines.contains { $0.text.localizedCaseInsensitiveContains(search) }
        }.sorted { a,b in a.pinned == b.pinned ? a.edited > b.edited : a.pinned }
        NavigationStack {
            List {
                Section {
                    Button("新对话",systemImage:"square.and.pencil") { work.newChat() }.disabled(work.running)
                    Button("远端 Codex 任务",systemImage:"terminal") { work.panel = .remote }.accessibilityIdentifier("deviceDirectory")
                        .disabled(work.running)
                    Button("设置",systemImage:"gearshape") { work.panel = .settings }.accessibilityIdentifier("settings")
                }
                Section("本机记录") {
                    ForEach(rooms) { item in
                        Button { work.openRoom(item) } label: {
                            HStack(spacing:14) {
                                Image(systemName:item.pinned ? "pin.fill" : item.route.icon)
                                    .foregroundStyle(item.pinned ? Color.accentColor : .secondary)
                                VStack(alignment:.leading,spacing:4) {
                                    Text(item.title).lineLimit(1)
                                    if item.route == .codex, let machine = item.computerName {
                                        Text([machine,item.remoteProjectName].compactMap { $0 }.joined(separator:" · "))
                                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Text(item.edited,format:.dateTime.month().day().hour().minute()).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if item.id == work.room.id { Image(systemName:"checkmark").foregroundStyle(.blue) }
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .disabled(work.running && item.id != work.room.id)
                            .contextMenu {
                                Button(item.pinned ? "取消置顶" : "置顶",systemImage:"pin") { work.pin(item.id) }
                                Button("重命名",systemImage:"pencil") { rename = item.id; title = item.title }
                                Button("移除记录",systemImage:"trash",role:.destructive) { deleting = item.id }.disabled(work.running)
                            }
                            .swipeActions(edge:.leading,allowsFullSwipe:false) {
                                Button(item.pinned ? "取消置顶" : "置顶") { work.pin(item.id) }.tint(.blue)
                                Button("移除",role:.destructive) { deleting = item.id }.disabled(work.running)
                            }
                    }
                }
            }
            .navigationTitle("对话")
            .searchable(text:$search,prompt:"搜索标题或消息")
            .toolbar {
                ToolbarItem(placement:.confirmationAction) {
                    Button("完成") { work.historyOpen = false }.accessibilityIdentifier("historyClose")
                }
            }
            .alert("重命名",isPresented:Binding(get:{rename != nil},set:{if !$0 { rename = nil }}), presenting:rename) { id in
                TextField("标题",text:$title)
                Button("取消",role:.cancel) {}
                Button("保存") { work.rename(id,to:title) }
            }
            .confirmationDialog("从本机列表移除对话？画布文件仍会保留，远端任务不受影响。",
                                isPresented:Binding(get:{deleting != nil},set:{if !$0 { deleting = nil }}),titleVisibility:.visible,presenting:deleting) { id in
                Button("移除记录",role:.destructive) { work.remove(id) }
            }
        }
    }
}

struct SettingsView: View {
    let work: Workspace
    @AppStorage("voiceLocale") private var voiceLocale = "zh-CN"
    @AppStorage("feedback") private var haptic = true
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("对话和画布",value:"本机文件")
                    DisclosureGroup {
                        Text("登录需要在系统浏览器授权，通过已登记的 HTTPS 链接回到纸间，再由客户端验证身份。当前开发版尚未开通登录。")
                        Text("ChatGPT 账号登录、使用套餐和授权远程控制是独立权限。你仍可使用电脑上已登录的 Codex。")
                        Link("查看官方移动端登录说明",destination:URL(string:"https://developers.openai.com/siwc/native-mobile")!)
                    } label: {
                        LabeledContent("ChatGPT 独立登录",value:ChatGPTRegistration.current == nil ? "待配置" : "待验证")
                    }.accessibilityIdentifier("accountReadiness")
                    LabeledContent("Apple 设备端模型",value:SystemLanguageModel.default.availability == .available ? "可用" : "暂不可用")
                    if work.room.route != .local {
                        Button("使用设备端文字模式") { work.room.route = .local; work.save(); dismiss() }.disabled(work.running)
                    }
                } header: { Text("此 iPad") } footer: {
                    Text("Apple 设备端对话不使用 ChatGPT 套餐。纸间没有同步到 ChatGPT 历史。Codex 直连任务的画布也留在此 iPad。")
                }
                Section {
                    Button {
                        work.panel = .remote
                    } label: {
                        HStack {
                            Label("管理电脑和项目",systemImage:"desktopcomputer")
                            Spacer()
                            Text("\(work.computers.count)").foregroundStyle(.secondary)
                            Image(systemName:"chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }
                    }.accessibilityIdentifier("manageComputers")
                    if let host = work.host { LabeledContent("当前电脑",value:host.displayName) }
                } header: { Text("远端 Codex") }
                ConnectionSection(work:work)
                AccountSection(work:work)
                Section {
                    Picker("语音语言",selection:$voiceLocale) {
                        ForEach(VoiceSession.languages,id:\.0) { language in
                            Text(language.1).tag(language.0)
                        }
                    }
                } header: { Text("语音") } footer: {
                    Text("轻点麦克风转写到草稿。输入框为空时点波形进入语音聊天。优先使用设备端识别，不支持时可能将音频发送给 Apple。纸间不保存录音。")
                }
                Section {
                    Toggle("白板触觉反馈",isOn:$haptic)
                } header: { Text("画布") } footer: {
                    Text("Apple Pencil 快捷操作遵循系统设置。离线白板和手写无需配对。")
                }
                Section {
                    LabeledContent("纸间",value:"0.3 · 开发版")
                    Link("tldraw 许可说明",destination:URL(string:"https://tldraw.dev/community/license")!)
                }
            }
            .navigationTitle("设置").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.confirmationAction) {
                    Button("完成") { dismiss() }.accessibilityIdentifier("settingsClose")
                }
            }
        }
    }
}

struct HandoffView: View {
    let work: Workspace
    @State private var summary = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section("工作站") { Text(work.host?.destination ?? "") }
                Section {
                    TextEditor(text:$summary).frame(minHeight:220)
                    if !work.room.attachments.isEmpty {
                        Text("输入框中已有 \(work.room.attachments.count) 张图片。")
                    }
                } header: { Text("准备交给 Codex 的上下文") } footer: {
                    Text("确认后会把以上文字放进输入框。点发送时才会交给主机，不会附带整张画布。")
                }
            }
            .navigationTitle("交给 Codex").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement:.confirmationAction) {
                    Button("准备任务") {
                        work.confirmHandoff(summary)
                        dismiss()
                    }
                }
            }
            .onAppear {
                summary = work.room.lines.suffix(4).map {
                    ($0.role == "user" ? "我：" : "助手：") + String($0.text.prefix(600))
                }.joined(separator:"\n")
            }
        }
    }
}

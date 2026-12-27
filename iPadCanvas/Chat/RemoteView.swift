import SwiftUI

@MainActor @Observable
private final class ProjectDirectory {
    var listings: [String:[CodexProject]] = [:]
    var errors: [String:String] = [:]
    var refreshing = Set<String>()
    private var attempts: [String:UUID] = [:]

    func reload(_ computer: Host) async {
        let key = computer.id, requestID = UUID()
        attempts[key] = requestID
        refreshing.insert(key)
        defer {
            if attempts[key] == requestID {
                refreshing.remove(key)
                attempts[key] = nil
            }
        }
        do {
            let value = try await BridgeClient(computer).projects()
            guard !Task.isCancelled, attempts[key] == requestID else { return }
            listings[key] = value
            errors[key] = nil
        } catch {
            guard !Task.isCancelled, attempts[key] == requestID else { return }
            errors[key] = error.localizedDescription
            listings[key] = nil
        }
    }

    func refresh(_ computers: [Host]) async {
        await withTaskGroup(of:Void.self) { group in
            for computer in computers {
                group.addTask { await self.reload(computer) }
            }
        }
    }
}

private enum RemotePage: Hashable {
    case projects(String)
    case tasks(String,CodexProject)
}

struct RemoteView: View {
    let work: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var directory = ProjectDirectory()
    @State private var path: [RemotePage] = []
    @State private var adding = false
    @State private var pairedID: String?
    @State private var removing: Host?
    @State private var problem: String?

    var body: some View {
        NavigationStack(path:$path) {
            List {
                if work.computers.isEmpty {
                    Section {
                        ContentUnavailableView("连接你的电脑",systemImage:"desktopcomputer",
                            description:Text("添加 Mac 或 Windows 电脑，查看上面的 Codex 项目和任务。"))
                            .listRowBackground(Color.clear)
                    }
                } else {
                    Section("我的电脑") {
                        ForEach(work.computers) { computer in
                            NavigationLink(value:RemotePage.projects(computer.id)) {
                                row(computer)
                            }.accessibilityIdentifier("computer-" + computer.displayName)
                            .swipeActions {
                                Button("移除",role:.destructive) { removing = computer }
                                    .disabled(!work.canSwitchComputer)
                            }
                            .contextMenu {
                                Button("刷新项目",systemImage:"arrow.clockwise") {
                                    Task { await directory.reload(computer) }
                                }
                                Button("移除此电脑",systemImage:"trash",role:.destructive) {
                                    removing = computer
                                }.disabled(!work.canSwitchComputer)
                            }
                        }
                    }
                }
                Section {
                    Button("添加电脑",systemImage:"plus.circle.fill") { adding = true }
                        .disabled(!work.canSwitchComputer).accessibilityIdentifier("addComputer")
                    if let problem { Text(problem).font(.callout).foregroundStyle(.secondary) }
                } footer: {
                    Text("每台电脑独立连接。项目与历史来自该电脑上的 Codex，画布默认保存在此 iPad。")
                }
            }
            .navigationTitle("远端 Codex")
            .toolbar {
                ToolbarItem(placement:.confirmationAction) {
                    Button("完成") { dismiss() }.accessibilityIdentifier("remoteClose")
                }
            }
            .navigationDestination(for:RemotePage.self) { page in
                switch page {
                case .projects(let key):
                    if let computer = work.computers.first(where: { $0.id == key }) {
                        ComputerProjects(work:work,computer:computer,directory:directory)
                    }
                case .tasks(let key, let project):
                    if let computer = work.computers.first(where: { $0.id == key }) {
                        ProjectTasks(work:work,computer:computer,project:project)
                    }
                }
            }
            .refreshable { await directory.refresh(work.computers) }
        }
        .task(id:work.computers.map(\.id)) { await directory.refresh(work.computers) }
        .sheet(isPresented:$adding,onDismiss:{
            if let pairedID { path = [.projects(pairedID)]; self.pairedID = nil }
        }) {
            NavigationStack {
                Form {
                    ConnectionSection(work:work) { computer in
                        pairedID = computer.id
                        adding = false
                    }
                    Section("在电脑上准备") {
                        Label("Mac 上打开「启动 Codex 直连.command」。",systemImage:"laptopcomputer")
                        Label("Windows 在 Codex 中打开纸间连接面板，选择局域网或公网试用。",systemImage:"desktopcomputer")
                        Text("公网试用允许 iPad 使用蜂窝网络。扫码后请在电脑上核对并批准这台 iPad。").font(.footnote).foregroundStyle(.secondary)
                        Text("在电脑上确认开启连接，然后扫码。已配置安全 WebSocket 的 Codex App Server 也可手动添加。")
                        Text("官方 ChatGPT 远程控制码只能在官方客户端完成授权。直连凭据可访问本机 Codex，请勿分享。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .navigationTitle("添加电脑").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.cancellationAction) { Button("取消") { adding = false } } }
            }
        }
        .confirmationDialog("从此 iPad 移除电脑？",isPresented:Binding(get:{ removing != nil },set:{ if !$0 { removing = nil } }),
                            titleVisibility:.visible,presenting:removing) { computer in
            Button("移除「\(computer.displayName)」",role:.destructive) {
                do { try work.removeComputer(computer) }
                catch { problem = error.localizedDescription }
            }
        } message: { _ in Text("仅删除本机配对。历史、画布和电脑上的 Codex 数据都将保留。") }
    }

    private func row(_ computer:Host) -> some View {
        let count = directory.listings[computer.id]?.count
        let loading = directory.refreshing.contains(computer.id)
        let subtitle = computer.isRelay ? "公网 · 加密中继" : (computer.isDirect ? "Codex 直连" : "单工程工作站")
        return HStack(spacing:14) {
            Image(systemName:"desktopcomputer").font(.title2).foregroundStyle(.blue)
                .frame(width:44,height:44).background(.blue.opacity(0.09),in:RoundedRectangle(cornerRadius:12))
            VStack(alignment:.leading,spacing:4) {
                Text(computer.displayName).font(.headline).lineLimit(1)
                Text(subtitle + " · " + (URL(string:computer.url)?.host ?? computer.url))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if loading { ProgressView().controlSize(.small) }
            else if let count {
                HStack(spacing:6) {
                    Circle().fill(.green).frame(width:7,height:7)
                    Text("\(count) 个项目").font(.subheadline).foregroundStyle(.secondary)
                }.accessibilityLabel("已连接，\(count) 个项目")
            } else if directory.errors[computer.id] != nil {
                Text("未连接").foregroundStyle(.secondary).font(.subheadline)
            }
        }.padding(.vertical,5)
    }
}

private struct ComputerProjects: View {
    let work: Workspace
    let computer: Host
    let directory: ProjectDirectory
    @State private var search = ""
    @State private var problem: String?
    var body: some View {
        List {
            Section {
                if let items = directory.listings[computer.id] {
                    let visible = items.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
                    if items.isEmpty {
                        ContentUnavailableView("此电脑暂无项目",systemImage:"folder",
                            description:Text("在这台电脑的 Codex 中添加本地项目后下拉刷新。"))
                    } else if visible.isEmpty { ContentUnavailableView.search(text:search) }
                    ForEach(visible) { project in
                        NavigationLink(value:RemotePage.tasks(computer.id,project)) {
                            HStack(spacing:14) {
                                Image(systemName:"folder.fill").font(.title2).foregroundStyle(.blue.gradient)
                                VStack(alignment:.leading,spacing:4) {
                                    Text(project.name).font(.body.weight(.medium))
                                    if let path = project.roots.first {
                                        Text(project.roots.count > 1 ? "\(project.roots.count) 个工作目录" : path)
                                            .lineLimit(1).truncationMode(.middle).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }.padding(.vertical,5)
                        }.accessibilityIdentifier("project-" + project.name)
                    }
                } else if let error = directory.errors[computer.id] {
                    ContentUnavailableView("无法连接电脑",systemImage:"wifi.exclamationmark",
                        description:Text(error))
                    Button("重新连接",systemImage:"arrow.clockwise") { Task { await directory.reload(computer) } }
                } else { ProgressView("正在读取项目…") }
            } header: {
                Text(computer.isDirect ? "Codex 项目" : "工作站项目")
            } footer: {
                if computer.isDirect { Text("这里列出这台电脑提供的本地项目。云项目可能不会显示。") }
            }
            if !computer.isDirect {
                Section {
                    Button("设为工作站对话的电脑") {
                        do { try work.activate(computer); work.panel = nil }
                        catch { problem = error.localizedDescription }
                    }.disabled(!work.canSwitchComputer)
                    if let problem { Text(problem).foregroundStyle(.secondary) }
                }
            }
        }
        .navigationTitle(computer.displayName)
        .searchable(text:$search,prompt:"搜索项目")
        .refreshable { await directory.reload(computer) }
        .task {
            if directory.listings[computer.id] == nil && !directory.refreshing.contains(computer.id) {
                await directory.reload(computer)
            }
        }
    }
}

private struct ProjectTasks: View {
    let work: Workspace
    let computer: Host
    let project: CodexProject
    @State private var tasks: [RemoteThread] = []
    @State private var error: String?
    @State private var search = ""
    @State private var loading = false
    @State private var opening: String?
    @State private var openTask: Task<Void,Never>?
    @State private var root: String?
    @State private var refreshID = UUID()

    private var canStart: Bool {
        !loading && opening == nil && work.canSwitchComputer &&
        (!computer.isDirect || (!project.roots.isEmpty && (project.roots.count == 1 || root != nil)))
    }
    private func newTask(handoff:Bool) {
        var roots = project.roots
        if let root { roots = [root] + roots.filter { $0 != root } }
        do {
            try work.startTask(on:computer.selecting(CodexProject(id:project.id,name:project.name,roots:roots)),handoff:handoff)
        } catch { self.error = error.localizedDescription }
    }
    var body: some View {
        List {
            Section {
                if project.roots.count > 1 {
                    Picker("新任务目录",selection:$root) {
                        Text("选择目录").tag(nil as String?)
                        ForEach(project.roots,id:\.self) { path in Text(path).tag(Optional(path)) }
                    }
                }
                Button("新建工程任务",systemImage:"plus.circle.fill") { newTask(handoff:false) }
                    .disabled(!canStart).accessibilityIdentifier("newRemoteTask")
                if work.room.thread == nil && work.room.route != .codex &&
                    (!work.room.lines.isEmpty || !work.room.draft.isEmpty || !work.room.attachments.isEmpty) {
                    Button("将当前对话交给 Codex",systemImage:"arrow.right.circle") { newTask(handoff:true) }
                        .disabled(!canStart)
                }
            } header: { Text(computer.displayName) } footer: {
                if computer.isDirect {
                    Text(project.roots.isEmpty ? "此项目没有工作目录，可以查看已有任务。" : "直连任务默认只读。画布在此 iPad 上保存。")
                }
            }
            Section("项目会话") {
                if let error {
                    Text(error).font(.callout).foregroundStyle(.secondary)
                    Button("重试") { refreshID = UUID() }
                }
                if loading { ProgressView("正在读取任务…") }
                if tasks.isEmpty && !loading && error == nil { Text("暂无任务").foregroundStyle(.secondary) }
                ForEach(tasks.filter{ search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) }) { thread in
                    Button { open(thread) } label: {
                        HStack(spacing:12) {
                            Image(systemName:"bubble.left").foregroundStyle(.secondary)
                            Text(thread.title).lineLimit(2).foregroundStyle(.primary)
                            Spacer()
                            if opening == thread.id { ProgressView() }
                            else if thread.active == true { Text("运行中").font(.caption).foregroundStyle(.secondary) }
                        }.padding(.vertical,4)
                    }
                    .accessibilityIdentifier("thread-" + thread.id)
                    .disabled(thread.active == true || loading || opening != nil || !work.canSwitchComputer)
                }
            }
        }
        .navigationTitle(project.name)
        .searchable(text:$search,prompt:"搜索会话")
        .task(id:refreshID) { await refresh() }
        .refreshable { await refresh() }
        .onDisappear { openTask?.cancel() }
    }

    private func open(_ thread: RemoteThread) {
        let target = computer.selecting(project)
        opening = thread.id
        error = nil
        openTask = Task {
            defer { opening = nil }
            do {
                let lines = try await BridgeClient(target).history(thread.id)
                try Task.checkCancellation()
                guard work.panel == .remote else { return }
                try work.activate(target)
                work.openTask(thread,history:lines,host:target)
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func refresh() async {
        guard !loading && opening == nil else { return }
        loading = true; error = nil
        defer { loading = false }
        do {
            let list = try await BridgeClient(computer.selecting(project)).threads()
            if !Task.isCancelled { tasks = list }
        } catch {
            if !Task.isCancelled { tasks = []; self.error = error.localizedDescription }
        }
    }
}

import SwiftUI
import FoundationModels

enum Panel: String, Identifiable {
    case settings, remote, handoff
    var id: String { rawValue }
}
struct ExportedImage: Identifiable {
    let id = UUID()
    let image: UIImage
}
struct Approval: Identifiable {
    let id: String
    let prompt: String
}

@MainActor @Observable final class Workspace {
    private(set) var other: [Conversation] = []
    var room: Conversation
    var board: BoardEngine
    var host: Host?
    private(set) var computers: [Host] = []
    private var hostsReadable = true
    var health: HostHealth?
    let voice = VoiceSession()
    var voiceSetup = false
    var account: HostAccount?
    var transferringBoard = false
    var historyOpen = false
    var panel: Panel? {
        didSet { if panel != nil { historyOpen = false } }
    }
    var pencil: PencilPageRequest?
    var share: ExportedImage?
    var warning: String?
    var focusBoard = false
    var compactChat = false
    var showPhotos = false
    var photoToChat = false
    var status = ""
    var approvals: [Approval] = []
    var activeID: String?
    var running: Bool { activeID != nil }
    var jump = UUID()
    var compose = UUID()
    var toast: String?
    @ObservationIgnored private var pendingSave: Task<Void,Never>?
    @ObservationIgnored private var streamTask: Task<Void,Never>?
    @ObservationIgnored private var client: BridgeClient?
    @ObservationIgnored private var toastTask: Task<Void,Never>?
    @ObservationIgnored private var canWrite = true

    init() {
        var loaded: [Conversation] = []
        do { loaded = try Shelf.read() }
        catch {
            canWrite = false
            warning = "无法读取本机记录，为保护原文件已暂停会话写入。"
        }
        var devices: [Host] = []
        if !Self.isTesting {
            do { devices = try Host.savedHosts() }
            catch {
                hostsReadable = false
                warning = "钥匙串中的连接暂时无法读取。请解锁后重新打开，原配对没有改动。"
            }
        }
        computers = devices
        let pairedHost = devices.first
        host = pairedHost
        var initial = loaded.first ?? Conversation(route: .local)
        if initial.route == .chat && initial.lines.isEmpty && initial.draft.isEmpty &&
            initial.attachments.isEmpty && pairedHost == nil { initial.route = .local }
        room = initial
        other = Array(loaded.dropFirst())
        board = BoardEngine(id: initial.id)
        restoreDestination(for:initial)
        bindBoard()
        #if DEBUG
        #if targetEnvironment(simulator)
        if Self.isTesting, let fixture = ProcessInfo.processInfo.environment["ZH_TEST_COMPUTERS"],
           let samples = try? Host.decodeList(Data(fixture.utf8)),
           samples.allSatisfy({ $0.isDirect && URL(string:$0.url)?.host == "127.0.0.1" }) {
            computers = samples
        }
        #endif
        if ProcessInfo.processInfo.arguments.contains("-ShowBoard") { room.boardOpen = true }
        #endif
    }

    static var isTesting: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-canvasUITesting")
        #else
        return false
        #endif
    }

    var canSwitchComputer: Bool { !running && !transferringBoard && voice.mode == .idle }

    private func replaceComputers(_ list: [Host]) throws {
        guard hostsReadable else { throw AppIssue("无法读取钥匙串，已暂停覆盖配对。") }
        if !Self.isTesting { try Host.saveHosts(list) }
        computers = list
    }

    func remember(_ candidate:Host, sameComputer:Bool) throws {
        guard canSwitchComputer else { throw AppIssue("请先结束当前任务或画布传输。") }
        let old = computers.first { $0.pairingKey == candidate.pairingKey }
        let computer = candidate.paired(replacing:old,sameComputer:sameComputer)
        var list = computers.filter { $0.pairingKey != computer.pairingKey }
        list.insert(computer, at:0)
        try replaceComputers(list)
        // Pairing another computer must not reroute the active conversation.
        if host == nil || host?.pairingKey == computer.pairingKey || room.route == .local {
            use(computer)
            restoreDestination(for:room)
        }
    }

    func removeComputer(_ computer:Host) throws {
        guard canSwitchComputer else { throw AppIssue("请先结束当前任务或画布传输。") }
        try replaceComputers(computers.filter { $0.id != computer.id })
        if host?.id == computer.id { use(nil) }
    }

    private func use(_ value:Host?) {
        if host != value { account = nil; health = nil }
        host = value
    }

    func activate(_ value:Host) throws {
        guard canSwitchComputer, computers.contains(where: { $0.id == value.id && $0.token == value.token }) else {
            throw AppIssue("连接已经改变，请重新选择电脑。")
        }
        try replaceComputers([value] + computers.filter { $0.id != value.id })
        use(value)
    }

    private func restoreDestination(for item:Conversation) {
        guard item.route == .codex, let key = item.hostKey else { return }
        var project: CodexProject?
        if let pid = item.remoteProjectID, let name = item.remoteProjectName {
            project = CodexProject(id:pid,name:name,roots:item.remoteRoots ?? [])
        }
        let destination = computers.lazy.map { $0.selecting(project) }.first { $0.identity == key }
        use(destination)
    }

    func bindDestination(_ item:inout Conversation, to value:Host) {
        item.hostKey = value.identity
        item.computerName = value.displayName
        item.remoteProjectID = value.projectID
        item.remoteProjectName = value.project?.name
        item.remoteRoots = value.project?.roots
    }

    func startTask(on destination:Host, handoff:Bool = false) throws {
        guard panel == .remote else { return }
        try activate(destination)
        if handoff { panel = .handoff; return }
        var next = Conversation(route:.codex)
        bindDestination(&next,to:destination)
        openRoom(next)
    }
    func confirmHandoff(_ summary:String) {
        guard let host, room.thread == nil else { return }
        room.route = .codex
        bindDestination(&room,to:host)
        room.draft = [summary,room.draft].filter { !$0.isEmpty }.joined(separator:"\n\n")
        save()
    }

    private func bindBoard() {
        board.capture = { [weak self] purpose, photo, id, selection in
            guard let self else { return }
            switch purpose {
            case "ask":
                do {
                    let ref = try Shelf.store(photo, label: selection ? "画布选区" : "画布视口", source:id)
                    attach(ref)
                } catch { warning = error.localizedDescription }
            case "pencil":
                if let id, let existing = room.pages.first(where: { $0.id == id }) { edit(existing) }
                else { pencil = PencilPageRequest(base:photo) }
            default: share = ExportedImage(image:photo)
            }
        }
        board.insert = { [weak self] in self?.pickPhoto(toChat:false) }
    }
    func notify(_ message: String) {
        toast = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for:.seconds(2))
            if !Task.isCancelled { self?.toast = nil }
        }
    }
    func saveSoon() {
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for:.milliseconds(350))
            if !Task.isCancelled { self?.save() }
        }
    }
    func save() {
        guard canWrite else { return }
        do { try Shelf.save([room] + other) } catch { warning = "保存失败。" + error.localizedDescription }
    }
    func persist() { save(); board.flush() }
    func showBoard(_ open: Bool = true) {
        if !open { board.flush() }
        room.boardOpen = open
        focusBoard = false
        compactChat = false
        saveSoon()
    }
    func openRoom(_ next: Conversation) {
        guard !running else { warning = "请先停止当前回复，或等待任务结束。"; return }
        historyOpen = false
        voice.end(in:self, keepInput:true)
        guard room.id != next.id else { panel = nil; return }
        let previous = board
        previous.flush()
        previous.capture = nil
        previous.insert = nil
        Task { try? await Task.sleep(for:.seconds(2)); _ = previous.id }
        other.removeAll { $0.id == next.id }
        if room.boardOpen || !room.lines.isEmpty || !room.draft.isEmpty || !room.attachments.isEmpty ||
            !room.pages.isEmpty || room.thread != nil || room.pinned || previous.saved || FileManager.default.fileExists(atPath:Shelf.boardFile(room.id).path) {
            other.insert(room, at:0)
        }
        room = next
        restoreDestination(for:next)
        board = BoardEngine(id: next.id)
        bindBoard()
        focusBoard = false
        compactChat = false
        panel = nil
        persist()
    }
    func newChat() { openRoom(Conversation(route: .local)) }
    func remove(_ id: UUID) {
        guard !running else { return }
        if id == room.id { openRoom(Conversation(route: .local)) }
        other.removeAll { $0.id == id }
        save()
    }
    func pin(_ id: UUID) {
        if room.id == id { room.pinned.toggle() }
        else if let i = other.firstIndex(where: { $0.id == id }) { other[i].pinned.toggle() }
        save()
    }
    func rename(_ id: UUID, to name:String) {
        let name = name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if room.id == id { room.title = name }
        else if let i = other.firstIndex(where: { $0.id == id }) { other[i].title = name }
        save()
    }
    func attach(_ picture: Picture) {
        guard !room.attachments.contains(where: { $0.id == picture.id }) else { notify("这张图片已经添加"); return }
        guard room.attachments.count < 6 else { warning = "每轮最多发送六张图片。"; return }
        room.attachments.append(picture)
        focusBoard = false
        compactChat = true
        save()
        compose = UUID()
    }

    func pickPhoto(toChat:Bool) { photoToChat = toChat; showPhotos = true }
    func pastePhoto(toChat:Bool) {
        guard let image = UIPasteboard.general.image else {
            notify("剪贴板中没有可用的图片")
            return
        }
        accept(image, toChat:toChat, name:"粘贴的图片")
    }
    func accept(_ photo: UIImage, toChat:Bool, name:String? = nil) {
        do {
            let picture = try Shelf.store(photo.scaledToFit(3200), label:name ?? "图片")
            if toChat { attach(picture) }
            else { put(picture) }
        } catch { warning = error.localizedDescription }
    }
    func put(_ picture: Picture) {
        showBoard()
        board.put(picture)
    }
    func putText(_ line: ChatLine) {
        showBoard()
        board.send(["type":"text", "id":line.id.uuidString, "text":line.text])
    }
    func locate(_ picture: Picture) {
        if let source = picture.sourceID {
            showBoard(); board.send(["type":"focus","id":source])
        } else if picture.label.hasPrefix("图 ") {
            showBoard(); board.send(["type":"focus","id":picture.id])
        } else if let image = picture.image { share = ExportedImage(image:image) }
    }

    func edit(_ picture: Picture) {
        let strokes = try? Data(contentsOf:Shelf.url(picture.id+".drawing"))
        pencil = PencilPageRequest(id:picture.id, base:Shelf.image(picture.id+".base"), drawing:strokes, replacing:true)
    }
    func commit(_ page:PencilPageRequest, rendered:UIImage, drawing:Data) {
        do {
            if !page.replacing, let base = page.base { _ = try Shelf.store(base, label:"底图", id:page.id+".base") }
            try drawing.write(to:Shelf.url(page.id+".drawing"),options:.atomic)
            let title = room.pages.first(where: { $0.id == page.id })?.label ?? "手写 \(room.pages.count + 1)"
            let picture = try Shelf.store(rendered, label:title, id:page.id)
            if !page.replacing { room.pages.append(picture) }
            showBoard()
            board.put(picture, replace:page.replacing)
            save()
        } catch { warning = error.localizedDescription }
    }
    func select(_ route: ModelRoute) {
        if route == .codex {
            if room.hostKey != nil {
                restoreDestination(for:room)
                if let host, host.identity == room.hostKey { room.route = .codex; save(); return }
            }
            panel = .remote
            return
        }
        if route != .local && (host == nil || host?.isDirect == true) {
            panel = .settings
            return
        }
        room.route = route; save()
        if host == nil && route != .local { panel = .settings }
    }
    func openTask(_ thread:RemoteThread, history:[WireLine], host:Host) {
        guard !running, self.host == host, panel == .remote else { return }
        var next = ([room]+other).filter { $0.thread == thread.id && $0.hostKey == host.identity }.max(by:{ $0.edited < $1.edited })
            ?? Conversation(title:thread.title,route:.codex,thread:thread.id,hostKey:host.identity)
        next.route = .codex
        bindDestination(&next,to:host)
        // The host returns a sliding window. Keep older turns and local artifacts.
        let known = Set(next.lines.compactMap(\.turnId))
        for item in history {
            if let turn = item.turnId {
                if known.contains(turn) { continue }
                if let last = next.lines.last, last.turnId == turn, last.role == item.role {
                    next.lines[next.lines.count-1].text += "\n\n" + item.text
                    continue
                }
            } else if next.lines.contains(where: { $0.role == item.role && $0.text == item.text && $0.route == .codex }) {
                continue
            }
            next.lines.append(ChatLine(role:item.role,text:item.text,route:.codex,origin:host.identity,turnId:item.turnId))
        }
        if next.id == room.id { room = next; panel = nil; jump = UUID(); save() }
        else { openRoom(next) }
    }
    func transferBoard(upload:Bool) {
        guard !running, !transferringBoard, canWrite, room.route == .codex, let thread = room.thread,
              let host, !host.isDirect, host.identity == room.hostKey else {
            warning = "请先从已配对的工作站打开对应任务，并等待回复完成。"; return
        }
        transferringBoard = true
        let original = room.id, engine = board
        Task {
            defer { transferringBoard = false }
            @MainActor func stillHere() -> Bool {
                self.room.id == original && self.room.thread == thread && self.host == host && self.room.route == .codex
            }
            do {
                let bridge = BridgeClient(host)
                if upload {
                    try await engine.prepareBackup()
                    guard stillHere(), !running else { throw AppIssue("任务已切换，未发送画布。") }
                    let data = try BoardArchive.pack(room)
                    let tag = try await bridge.uploadBoard(data,thread:thread,version:room.boardVersion)
                    if room.id == original {
                        room.boardVersion = tag; room.boardBackupDate = Date()
                    } else if let index = other.firstIndex(where: { $0.id == original }) {
                        other[index].boardVersion = tag; other[index].boardBackupDate = Date()
                    }
                    save()
                    notify("画布副本已保存到工作站")
                } else {
                    guard let (data,tag) = try await bridge.downloadBoard(thread) else {
                        notify("这个任务还没有工作站画布"); return
                    }
                    guard stillHere(), !running, panel == nil, pencil == nil, voice.mode == .idle else {
                        throw AppIssue("当前任务或编辑状态已变，未载入画布。")
                    }
                    var copy = room
                    copy.id = UUID()
                    copy.pages = []
                    copy.title = room.title + " · 工作站副本"
                    copy.draft = ""; copy.attachments = []
                    copy.lines = room.lines.filter { $0.route == .codex && $0.origin == host.identity }
                        .map { line in var new = line; new.pictures = []; return new }
                    copy.boardOpen = true; copy.edited = Date(); copy.boardVersion = tag
                    copy.boardBackupDate = nil
                    let restored = try BoardArchive.restore(data,into:copy)
                    openRoom(restored)
                    notify("已打开工作站副本，原对话保留在历史中")
                }
            } catch { warning = error.localizedDescription }
        }
    }
    func send(voiceText:String? = nil) {
        let text = (voiceText ?? room.draft).trimmingCharacters(in:.whitespacesAndNewlines)
        let pictures = voiceText == nil ? room.attachments : []
        guard !running, !text.isEmpty || !pictures.isEmpty else { return }
        let route = room.route
        if route == .local {
            guard pictures.isEmpty else { warning = "设备端模式只接收文字。请切换到已配对的主机来讨论图片。"; return }
            guard SystemLanguageModel.default.availability == .available else {
                warning = "设备端模型暂不可用，请检查 Apple 智能是否已启用并完成模型下载，或改用工作站。"; return
            }
        } else {
            guard let host else { panel = route == .codex ? .remote : .settings; return }
            if host.isDirect && route != .codex { panel = .settings; return }
            if route == .codex && (room.hostKey != host.identity || (host.isDirect && host.projectID == nil)) {
                panel = .remote; return
            }
            if route == .api && health?.api == false { panel = .settings; return }
        }
        let origin = route == .local ? nil : host?.identity
        let history = room.lines.filter { !$0.failed && !$0.text.isEmpty && $0.route == route && $0.origin == origin }
            .suffix(32).map { WireLine(role:$0.role,text:$0.text) }
        let user = ChatLine(role:"user", text:text, pictures:pictures, route:route,origin:origin)
        if room.lines.isEmpty && room.title == "新对话" {
            room.title = text.isEmpty ? user.pictures.first?.label ?? "图片" : String(text.prefix(28))
        }
        room.lines.append(user)
        room.lines.append(ChatLine(role:"assistant",text:"",route:route,origin:origin))
        if voiceText == nil { room.draft = ""; room.attachments = [] }
        room.edited = Date()
        let taskID = UUID().uuidString
        activeID = taskID
        status = "正在准备…"
        jump = UUID()
        save()
        let remote = route == .local ? nil : host.map(BridgeClient.init)
        client = remote
        let thread = route == .codex ? room.thread : nil
        streamTask = Task { [weak self] in
            guard let self else { return }
            defer { if activeID == taskID { finish() } }
            do {
                if let remote {
                    let images = user.pictures.compactMap { $0.image?.forInference }
                    guard images.count == user.pictures.count else { throw AppIssue("无法读取附件，请重新添加后发送。") }
                    let turn = TurnRequest(id:taskID,mode:route.rawValue,threadId:thread,text:text,images:images,history:route == .codex ? [] : history)
                    try await remote.stream(turn) { [weak self] event in
                        guard let self, self.activeID == taskID else { return }
                        self.receive(event)
                    }
                } else {
                    let session = LanguageModelSession(instructions:"你是一个简洁、可靠的助手。使用用户的语言回答。")
                    let prior = history.suffix(6).map { ($0.role == "user" ? "用户" : "助手") + "：" + String($0.text.prefix(300)) }.joined(separator:"\n")
                    let prompt = prior.isEmpty ? text : prior + "\n用户：" + text
                    for try await update in session.streamResponse(to:prompt) {
                        try Task.checkCancellation()
                        guard activeID == taskID else { return }
                        room.lines[room.lines.count-1].text = update.content
                        status = ""
                    }
                }
            } catch {
                if activeID == taskID && !Task.isCancelled { markFailed(error.localizedDescription) }
            }
        }
    }

    private func receive(_ e: HostEvent) {
        let index = room.lines.count-1
        switch e.type {
        case "thread": room.thread = e.threadId; room.hostKey = client?.host.identity; save()
        case "turn":
            room.lines[index].turnId = e.turnId
            if index > 0 { room.lines[index-1].turnId = e.turnId }
            save()
        case "delta": status = ""; room.lines[index].text += e.text ?? ""; saveSoon()
        case "status": status = e.text ?? ""
        case "warning":
            if let message = e.text { room.lines[index].notice = [room.lines[index].notice, message].compactMap { $0 }.joined(separator:"\n") }
        case "approvalExpired": approvals.removeAll { $0.id == e.approvalId }
        case "approval":
            if let id = e.approvalId { approvals.append(Approval(id:id,prompt:e.text ?? "远端请求执行操作")) }
            if focusBoard { focusBoard = false }; compactChat = true
        case "image":
            guard let data = e.image, let image = UIImage.fromDataURL(data) else { warning = "无法解析远端图片。"; return }
            do {
                room.number += 1
                let pic = try Shelf.store(image, label:String(format:"图 %02d",room.number))
                room.lines[index].pictures.append(pic)
                put(pic)
                save()
            } catch { warning = error.localizedDescription }
        default: break
        }
    }
    private func markFailed(_ message:String) {
        let index = room.lines.count-1
        if !room.lines[index].text.isEmpty { room.lines[index].text += "\n\n" }
        room.lines[index].text += message
        room.lines[index].failed = true
        if index > 0 { room.lines[index - 1].failed = true }
    }
    func answer(_ approval: Approval, allow:Bool) {
        guard let client, let activeID else { return }
        Task {
            do {
                try await client.approve(activeID, approval.id, allow:allow)
                approvals.removeAll { $0.id == approval.id }
            } catch { warning = error.localizedDescription }
        }
    }
    func stop() {
        guard let activeID else { return }
        let remote = client
        streamTask?.cancel()
        markFailed("已停止生成")
        finish()
        if let remote {
            Task {
                do { try await remote.stop(activeID) }
                catch { warning = "客户端已停止接收，未确认远端是否停止。请检查任务状态。" }
            }
        }
    }
    private func finish() {
        let finished = activeID
        activeID = nil
        client = nil
        streamTask = nil
        status = ""
        approvals.removeAll()
        save()
        if let finished { voice.didFinish(finished, in:self) }
    }
}

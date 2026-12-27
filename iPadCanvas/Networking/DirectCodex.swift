import Foundation

private typealias JSONMap = [String: Any]
private extension Dictionary where Key == String, Value == Any {
    func string(_ key: String) -> String? {
        guard let value = self[key] as? String, !value.isEmpty else { return nil }
        return value
    }
    func map(_ key: String) -> JSONMap { self[key] as? JSONMap ?? [:] }
    func rows(_ key: String) -> [JSONMap] { self[key] as? [JSONMap] ?? [] }
}

// A separate socket for each operation prevents a project refresh from
// consuming the events of an in-flight turn.
actor DirectCodex {
    private let host: Host
    private let session: URLSession

    init(_ host: Host, session: URLSession) {
        self.host = host
        self.session = session
    }

    private final class Channel {
        let socket: URLSessionWebSocketTask
        let relay: RelayPipe?
        var sequence = 0
        var early: [JSONMap] = []
        init(_ socket: URLSessionWebSocketTask, relay:RelayPipe?) { self.socket = socket; self.relay = relay }
        func close() { socket.cancel(with: .goingAway, reason: nil); relay?.close() }
        func deadline(_ seconds: Int) -> Task<Void, Never> {
            Task { [socket] in
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                socket.cancel()
            }
        }
    }

    private func connect() async throws -> Channel {
        let endpoint = try host.normalized()
        guard endpoint.isDirect, let url = URL(string: endpoint.url) else {
            throw AppIssue("请使用 Codex App Server 的安全地址。")
        }
        let relay: RelayPipe?
        let inner: URL
        if let admission = endpoint.admission {
            var outer = url.appendingPathComponent("v1/bridge")
            #if ZH_RELAY_TEST && os(macOS)
            if outer.host == "127.0.0.1" {
                outer = URL(string:outer.absoluteString.replacingOccurrences(of:"wss://",with:"ws://"))!
            }
            #endif
            do {
                let pipe = try await RelayPipe.open(url:outer, admission:admission)
                guard let tunnel = URL(string:"wss://127.0.0.1:\(pipe.port)") else {
                    pipe.close(); throw AppIssue("未能准备本机连接。")
                }
                relay = pipe
                inner = tunnel
            } catch {
                if Task.isCancelled { throw CancellationError() }
                throw AppIssue("公网中继不可用。请确认电脑在线，若重启过服务请重新扫码。")
            }
        } else {
            relay = nil
            inner = url
        }
        var request = URLRequest(url:inner, timeoutInterval:relay == nil ? 18 : 52)
        if relay != nil, let proof = endpoint.deviceProof {
            request.setValue(proof, forHTTPHeaderField:"X-Zhijian-Device")
        }
        request.setValue("Bearer " + endpoint.token, forHTTPHeaderField:"Authorization")
        let socket = session.webSocketTask(with:request)
        socket.maximumMessageSize = 32 * 1024 * 1024
        let channel = Channel(socket,relay:relay)
        socket.resume()
        do {
            _ = try await call(channel, "initialize", [
                "clientInfo":["name":"zhijian_ipad","version":"0.4.0"],
                "capabilities":["experimentalApi":true]
            ])
            try await write(channel, ["method":"initialized"])
            return channel
        } catch {
            channel.close()
            if Task.isCancelled { throw CancellationError() }
            throw AppIssue(endpoint.isRelay ? "公网配对未完成。请检查电脑上的核对码和配对时限，或重新开启连接。" : "无法连接 Codex。请检查电脑是否在线、连接码和证书指纹是否仍有效。")
        }
    }

    private func write(_ channel: Channel, _ object: JSONMap) async throws {
        let data = try JSONSerialization.data(withJSONObject:object)
        try await channel.socket.send(.string(String(decoding:data, as:UTF8.self)))
    }

    private func read(_ channel: Channel) async throws -> JSONMap {
        let data: Data
        switch try await channel.socket.receive() {
        case .string(let string): data = Data(string.utf8)
        case .data(let bytes): data = bytes
        @unknown default: throw AppIssue("未知的 Codex 消息类型。")
        }
        guard let message = try JSONSerialization.jsonObject(with:data) as? JSONMap else {
            throw AppIssue("无法读取 Codex 消息。")
        }
        guard let method = message.string("method"), let id = message["id"] else { return message }
        var response: JSONMap = ["id":id]
        switch method {
        case "item/permissions/requestApproval":
            response["result"] = ["permissions":JSONMap(), "scope":"turn"] as JSONMap
        case "item/commandExecution/requestApproval", "item/fileChange/requestApproval":
            response["result"] = ["decision":"decline"]
        default:
            response["error"] = ["code":-32601, "message":"Unsupported request"] as JSONMap
        }
        try await write(channel, response)
        return ["method":"zhijian/refused", "params":message.map("params")]
    }

    private func call(_ channel: Channel, _ method: String, _ params: JSONMap? = nil) async throws -> JSONMap {
        try Task.checkCancellation()
        channel.sequence += 1
        let id = channel.sequence
        var request: JSONMap = ["method":method, "id":id]
        request["params"] = params
        let timeout = channel.deadline(method == "initialize" && channel.relay != nil ? 52 : (method == "thread/resume" ? 40 : 18))
        defer { timeout.cancel() }
        return try await withTaskCancellationHandler {
            try await write(channel, request)
            while true {
                let message = try await read(channel)
                if message["id"] as? Int != id {
                    // Delay early notifications until we know our actual turn ID.
                    if method == "turn/start", let kind = message.string("method"),
                       message.map("params").string("threadId") == params?.string("threadId"),
                       kind.hasPrefix("item/") || kind == "turn/started" || kind == "turn/completed" || kind == "error" || kind == "zhijian/refused" {
                        guard channel.early.count < 4096 else { throw AppIssue("Codex 返回事件过多。") }
                        channel.early.append(message)
                    }
                    continue
                }
                guard let result = message["result"] as? JSONMap else {
                    let code = message.map("error")["code"] as? Int
                    if code == -32601 || code == -32602 {
                        throw AppIssue("Codex 未支持 \(method) 或参数不兼容，请检查主机 CLI 版本。")
                    }
                    throw AppIssue("Codex 未能完成 \(method)，请检查电脑上的项目和账号状态。")
                }
                return result
            }
        } onCancel: { [socket = channel.socket] in socket.cancel() }
    }

    private func pages(_ channel: Channel, _ method: String, _ params: JSONMap,
                       process: (JSONMap) throws -> Void) async throws {
        var args = params, visited = Set<String>()
        while true {
            let page = try await call(channel, method, args)
            guard let rows = page["data"] as? [JSONMap] else { throw AppIssue("Codex 返回的列表不完整。") }
            for item in rows { try process(item) }
            guard let next = page.string("nextCursor") else { return }
            guard visited.insert(next).inserted, visited.count < 1000 else {
                throw AppIssue("Codex 分页异常，请刷新后重试。")
            }
            args["cursor"] = next
        }
    }

    func projects() async throws -> [CodexProject] {
        let channel = try await connect()
        defer { channel.close() }
        var projects: [CodexProject] = [], ids = Set<String>()
        try await pages(channel, "project/list", ["limit":100]) { item in
            guard let id = item.string("id"), ids.insert(id).inserted else { return }
            let roots = item.rows("roots").compactMap { $0.string("path") }
            projects.append(CodexProject(id:id, name:item.string("name") ?? "未命名项目", roots:roots))
        }
        return projects
    }

    private func project() throws -> CodexProject {
        guard let project = host.project, !project.id.isEmpty else { throw AppIssue("请先选择电脑上的 Codex 项目。") }
        return project
    }

    private func list(_ channel: Channel, id: String? = nil) async throws -> [RemoteThread] {
        let project = try project()
        var params: JSONMap = ["projectId":project.id, "currentAccountOnly":true, "limit":100,
                               "sortKey":"updated_at", "sourceKinds":["cli","vscode","exec","appServer"]]
        if let id { params["includedThreadIds"] = [id] }
        var threads: [RemoteThread] = [], ids = Set<String>()
        try await pages(channel, "thread/list", params) { item in
            guard item.string("projectId") == project.id, item["ephemeral"] as? Bool == false,
                  let key = item.string("id"), id == nil || key == id, ids.insert(key).inserted else { return }
            let title = item.string("name") ?? item.string("preview") ?? "未命名任务"
            let active = item.map("status").string("type") == "active" || item["canAcceptDirectInput"] as? Bool == false
            threads.append(RemoteThread(id:key, title:String(title.prefix(100)), active:active))
        }
        return threads
    }

    func threads() async throws -> [RemoteThread] {
        let channel = try await connect()
        defer { channel.close() }
        return try await list(channel)
    }

    private func check(_ channel: Channel, _ id: String, idle: Bool) async throws {
        guard !id.isEmpty, let thread = try await list(channel, id:id).first else {
            throw AppIssue("当前账号或项目无法访问此任务，请刷新列表。")
        }
        if idle && thread.active == true { throw AppIssue("任务仍在运行，请在原客户端确认。") }
    }

    func history(_ id: String) async throws -> [WireLine] {
        let channel = try await connect()
        defer { channel.close() }
        try await check(channel, id, idle:false)
        var lines: [WireLine] = [], ids = Set<String>()
        try await pages(channel, "thread/turns/list", [
            "threadId":id, "itemsView":"full", "deferImages":true, "sortDirection":"asc", "limit":25
        ]) { turn in
            guard let turnID = turn.string("id"), ids.insert(turnID).inserted else { return }
            for item in turn.rows("items") {
                if item.string("type") == "userMessage" {
                    let text = item.rows("content").map {
                        $0.string("type") == "text" ? ($0.string("text") ?? "") : "[附件]"
                    }.joined(separator:"\n")
                    if !text.isEmpty { lines.append(WireLine(role:"user", text:text, turnId:turnID)) }
                } else if item.string("type") == "agentMessage", let text = item.string("text") {
                    lines.append(WireLine(role:"assistant", text:text, turnId:turnID))
                }
            }
        }
        return lines
    }

    func account() async throws -> HostAccount {
        let channel = try await connect()
        defer { channel.close() }
        let info = try await call(channel, "account/read", ["refreshToken":false])
        let account = info.map("account"), auth = account.string("type") ?? "none"
        guard auth == "chatgpt" else {
            return HostAccount(auth:["none","apiKey"].contains(auth) ? auth : "unknown", plan:nil, emailHint:nil, windows:[])
        }
        var hint: String?
        let email = account.string("email")?.split(separator:"@") ?? []
        if email.count == 2, let local = email[0].first, let domain = email[1].first,
           local.isLetter || local.isNumber, domain.isLetter || domain.isNumber {
            hint = "\(local)•••@\(domain)•••"
        }
        let limits = try? await call(channel, "account/rateLimits/read")
        try Task.checkCancellation()
        let bucket = limits?.map("rateLimitsByLimitId")["codex"] as? JSONMap ?? limits?.map("rateLimits") ?? [:]
        let snapshot = (bucket.string("limitId") ?? "codex") == "codex" ? bucket : [:]
        let windows = ["primary","secondary"].compactMap { key -> HostAccount.Window? in
            let item = snapshot.map(key)
            guard let percent = item["usedPercent"] as? Double, (0...100).contains(percent) else { return nil }
            let minutes = (item["windowDurationMins"] as? Int).flatMap { $0 > 0 ? $0 : nil }
            let resets = (item["resetsAt"] as? Double).flatMap { $0 > 0 ? $0 : nil }
            return HostAccount.Window(usedPercent:percent, windowDurationMins:minutes, resetsAt:resets)
        }
        let plan = (account.string("planType") ?? snapshot.string("planType")).flatMap {
            $0.count <= 40 && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0 == "_") } ? $0 : nil
        }
        return HostAccount(auth:auth, plan:plan, emailHint:hint, windows:windows)
    }

    private func prepare(_ channel: Channel, _ threadID: String?) async throws -> String {
        let project = try project()
        guard let first = project.roots.first else { throw AppIssue("此项目没有工作目录，请在电脑上添加后重试。") }
        let current = try await call(channel, "project/read", ["projectId":project.id]).map("project")
        let roots = current.rows("roots").compactMap { $0.string("path") }
        guard current.string("id") == project.id else { throw AppIssue("这个项目不再可用。") }
        var params: JSONMap = ["sandbox":"read-only", "approvalsReviewer":"user", "approvalPolicy":"untrusted"]
        var cwd = first
        if let threadID {
            try await check(channel, threadID, idle:true)
            let thread = try await call(channel, "thread/read", ["threadId":threadID, "includeTurns":false]).map("thread")
            guard thread.string("projectId") == project.id, thread.string("id") == threadID,
                  let original = thread.string("cwd"), thread.map("status").string("type") != "active" else {
                throw AppIssue("任务归属或状态发生变化，请刷新项目。")
            }
            cwd = original
            params["threadId"] = threadID
            params["excludeTurns"] = true
        } else {
            params["projectId"] = project.id
        }
        // Use exact server paths, including Windows drive and UNC paths. Never
        // move a resumed task to a different root selected for new threads.
        guard !cwd.isEmpty, project.roots.contains(cwd), roots.contains(cwd) else {
            throw AppIssue("任务目录不在当前项目根目录列表中，请在电脑上确认。")
        }
        params["cwd"] = cwd
        let started = try await call(channel, threadID == nil ? "thread/start" : "thread/resume", params)
        let thread = started.map("thread"), sandbox = started.map("sandbox")
        guard let key = thread.string("id"), threadID == nil || threadID == key,
              thread.string("projectId") == project.id, thread["ephemeral"] as? Bool == false,
              thread.map("status").string("type") != "active", thread["canAcceptDirectInput"] as? Bool != false,
              thread.string("cwd") == cwd, started.string("cwd") == cwd,
              let runtimeRoots = started["runtimeWorkspaceRoots"] as? [String],
              runtimeRoots.allSatisfy({ roots.contains($0) && project.roots.contains($0) }),
              sandbox.string("type") == "readOnly", sandbox["networkAccess"] as? Bool == false,
              started.string("approvalPolicy") == "untrusted", started.string("approvalsReviewer") == "user" else {
            throw AppIssue("项目、任务或只读权限与请求不符，未发送消息。")
        }
        return key
    }

    private final class Turn {
        let id: String
        let channel: Channel
        let events = AsyncStream<HostEvent>.makeStream()
        var threadID: String?
        var turnID: String?
        var submitted = false
        var started = false
        var stopping = false
        var interrupted = false
        var watchdog: Task<Void, Never>?
        var worker: Task<Void, Error>?
        init(id: String, channel: Channel) { self.id = id; self.channel = channel }

        func emit(_ type: String, _ text: String? = nil) {
            guard !stopping else { return }
            events.continuation.yield(HostEvent(type:type, threadId:threadID, turnId:turnID,
                                               text:text, image:nil, approvalId:nil))
        }
    }

    private var active: Turn?

    func stream(_ turn: TurnRequest, receive: @MainActor (HostEvent) -> Void) async throws {
        guard turn.mode == "codex", active == nil else { throw AppIssue("请先结束当前 Codex 任务。") }
        let channel = try await connect()
        defer { channel.close() }
        try Task.checkCancellation()
        guard active == nil else { throw AppIssue("请先结束当前 Codex 任务。") }
        let live = Turn(id:turn.id, channel:channel)
        active = live
        defer { active = nil; live.worker = nil; live.watchdog?.cancel() }
        // Keep reading after the UI cancels. Only turn/completed can establish
        // whether the remote turn stopped, even if interrupt was acknowledged.
        let worker = Task {
            defer { live.events.continuation.finish() }
            try await run(live, turn)
        }
        live.worker = worker
        try await withTaskCancellationHandler {
            for await event in live.events.stream {
                if Task.isCancelled { break }
                await receive(event)
            }
            try await worker.value
            try Task.checkCancellation()
        } onCancel: { Task { try? await self.stop(turn.id) } }
    }

    func stop(_ id: String) async throws {
        guard let live = active, live.id == id else { return }
        if !live.submitted {
            live.stopping = true
            live.worker?.cancel()
            live.channel.close()
            return
        }
        if !live.stopping {
            live.stopping = true
            live.watchdog = live.channel.deadline(5)
            try await interrupt(live)
        }
        try await live.worker?.value
    }

    private func interrupt(_ live: Turn) async throws {
        // turn/start acknowledges the queued request before the App Server
        // has an active turn. An interrupt at that point is rejected.
        guard live.started, !live.interrupted, let thread = live.threadID, let turn = live.turnID else { return }
        live.interrupted = true
        try await write(live.channel, ["id":"stop", "method":"turn/interrupt",
                                       "params":["threadId":thread, "turnId":turn]])
    }

    func approve(_ id: String, _ approvalID: String, allow: Bool) async throws {
        throw AppIssue("直连仅支持只读任务，未授予额外权限。")
    }

    private func run(_ live: Turn, _ request: TurnRequest) async throws {
        let channel = live.channel
        let thread = try await prepare(channel, request.threadId)
        try Task.checkCancellation()
        guard !live.stopping else { return }
        live.threadID = thread
        live.emit("thread")
        var input: [JSONMap] = [["type":"text", "text":request.text, "text_elements":[]]]
        for url in request.images {
            guard url.hasPrefix("data:image/") else { throw AppIssue("附件格式不受支持。") }
            input.append(["type":"image","url":url])
        }
        live.submitted = true
        let start = try await call(channel, "turn/start", [
            "threadId":thread, "input":input, "approvalPolicy":"untrusted", "approvalsReviewer":"user",
            "sandboxPolicy":["type":"readOnly","networkAccess":false] as JSONMap
        ]).map("turn")
        guard let turn = start.string("id") else { throw AppIssue("未收到有效的 Codex 轮次，请检查远端状态。") }
        live.turnID = turn
        live.emit("turn")

        var partial: [String:String] = [:], finished = Set<String>()
        func append(_ id: String, _ text: String) {
            guard !text.isEmpty else { return }
            if !partial.isEmpty && partial[id] == nil { live.emit("delta", "\n\n") }
            partial[id,default:""] += text
            live.emit("delta", text)
        }
        func complete(_ item: JSONMap) {
            guard item.string("type") == "agentMessage", let id = item.string("id"),
                  let text = item.string("text"), finished.insert(id).inserted else { return }
            let previous = partial[id] ?? ""
            if text.hasPrefix(previous) { append(id, String(text.dropFirst(previous.count))) }
        }
        let timeout = channel.deadline(1800)
        defer { timeout.cancel() }
        var buffered = channel.early.makeIterator()
        while true {
            let message: JSONMap
            if let next = buffered.next() { message = next }
            else { message = try await read(channel) }
            let params = message.map("params"), info = params.map("turn")
            guard params.string("threadId") == thread, (params.string("turnId") ?? info.string("id")) == turn else { continue }
            switch message.string("method") {
            case "turn/started":
                live.started = true
                if live.stopping { try await interrupt(live) }
            case "item/agentMessage/delta":
                if let id = params.string("itemId"), !finished.contains(id), let piece = params.string("delta") {
                    append(id, piece)
                }
            case "item/started":
                if params.map("item").string("type") == "commandExecution" { live.emit("status","正在读取项目") }
            case "item/completed": complete(params.map("item"))
            case "zhijian/refused": live.emit("warning","直连为只读模式，已拒绝远端额外权限请求。")
            case "error":
                if params["willRetry"] as? Bool != true && !live.stopping { throw AppIssue("Codex 返回错误，请在电脑上查看任务状态。") }
            case "turn/completed":
                for item in info.rows("items") { complete(item) }
                if info.string("status") == "completed" || (live.stopping && info.string("status") == "interrupted") { return }
                throw AppIssue("远端任务失败或被中断。")
            default: break
            }
        }
    }
}

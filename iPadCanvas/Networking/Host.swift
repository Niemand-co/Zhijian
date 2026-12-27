import Foundation
import Security
import CryptoKit

struct CodexProject: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let roots: [String]
}

struct Host: Codable, Hashable, Identifiable, Sendable {
    var url = ""
    var token = ""
    var pin = ""
    var name: String?
    var project: CodexProject?
    // Local conversation namespace only. Transport always verifies the current pin.
    var originalPin: String?
    // The public route can rotate independently of the computer. Only the
    // outer websocket sees admission. The Codex bearer stays inside pinned TLS.
    var admission: String?
    var relayID: String?
    // Generated locally after scanning, never accepted from the QR itself.
    var deviceProof: String?
    var isRelay: Bool { admission != nil }
    var approvalCode: String? {
        guard let deviceProof, isRelay else { return nil }
        return SHA256.hash(data:Data(deviceProof.utf8)).prefix(5).map { String(format:"%02X",$0) }.joined()
    }
    mutating func createProof() {
        var generator = SystemRandomNumberGenerator()
        deviceProof = Data((0..<32).map { _ in UInt8.random(in:0...255,using:&generator) }).base64EncodedString()
            .replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
    }
    var pairingKey: String { relayID.map { "relay/" + $0 } ?? url }
    var pinnedHost: String? { isRelay ? "127.0.0.1" : URL(string:url)?.host?.lowercased() }
    var projectID: String? { project?.id }
    var projectPath: String? { project?.roots.first }
    var isDirect: Bool { url.lowercased().hasPrefix("wss://") }
    var displayName: String { name ?? URL(string:url)?.host ?? url }
    // Preserve the old bridge identity. Direct conversations additionally belong
    // to one project and must never follow a change of the selected computer.
    var id: String { url + "|" + pin }
    var identity: String { isDirect ? pairingKey + "|" + (originalPin ?? pin) + "|" + (projectID ?? "") : id }
    var destination: String {
        if let project { return displayName + " · " + project.name }
        return displayName
    }
    func selecting(_ value: CodexProject?) -> Host {
        var result = self
        result.project = isDirect ? value : nil
        return result
    }
    func paired(replacing previous:Host?, sameComputer:Bool) -> Host {
        var result = selecting(nil)
        result.originalPin = nil
        if isDirect, let previous, previous.isDirect, previous.pairingKey == pairingKey,
           previous.pin == pin || sameComputer {
            result.originalPin = previous.originalPin ?? previous.pin
        }
        return result
    }
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: Bundle.main.object(forInfoDictionaryKey: "ZhijianPairingService") as? String ?? "org.example.Zhijian.pairing",
        kSecAttrAccount as String: "primary"
    ]

    func normalized() throws -> Host {
        let trim = CharacterSet.whitespacesAndNewlines
        let address = url.trimmingCharacters(in: trim)
        guard let parts = URLComponents(string: address), let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.fragment == nil, parts.query == nil,
              ["", "/"].contains(parts.path), let base = parts.url else {
            throw AppIssue("请输入包含协议和端口的主机地址。")
        }
        let loopback = ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host.lowercased())
        let direct = parts.scheme?.lowercased() == "wss"
        guard direct || parts.scheme == "https" || (parts.scheme == "http" && loopback) else {
            throw AppIssue("请使用 Codex 的 wss:// 安全地址，或兼容工作站的 https:// 地址。")
        }
        let digest = pin.lowercased().filter { !$0.isWhitespace && $0 != ":" }
        guard digest.isEmpty || (digest.count == 64 && digest.allSatisfy({ $0.isASCII && $0.isHexDigit })) else {
            throw AppIssue("证书指纹应为 64 位十六进制字符。")
        }
        let code = token.trimmingCharacters(in: trim)
        guard !code.isEmpty, code.utf8.allSatisfy({ (33...126).contains($0) }) else { throw AppIssue("缺少有效的配对码。") }
        guard !direct || (24...512).contains(code.utf8.count) else { throw AppIssue("请输入此电脑为 Codex App Server 生成的专用连接码。") }
        let publicTunnel = host.lowercased().hasSuffix(".trycloudflare.com")
        if isRelay || relayID != nil || publicTunnel {
            func valid(_ value:String,_ count:Int) -> Bool {
                value.count == count && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
            }
            guard direct, let admission, let relayID, let deviceProof, valid(deviceProof,43),
                  deviceProof != admission, deviceProof != code, valid(admission,43), valid(relayID,22),
                  valid(code,43), admission != code, digest.count == 64 else {
                throw AppIssue("公网配对信息不完整。请用纸间扫描电脑上的新二维码。")
            }
        }
        let label = (name ?? "").trimmingCharacters(in:trim)
        guard label.count <= 80, label.rangeOfCharacter(from:.controlCharacters) == nil else {
            throw AppIssue("请使用不超过 80 个字的单行电脑名称。")
        }
        return Host(url: base.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
                    token:code, pin:digest, name:label.isEmpty ? nil : label, project:direct ? project : nil,
                    originalPin:direct ? originalPin : nil, admission:admission, relayID:relayID,
                    deviceProof:isRelay ? deviceProof : nil)
    }

    static func decodeList(_ data:Data) throws -> [Host] {
        let decoder = JSONDecoder()
        if let hosts = try? decoder.decode([Host].self,from:data) { return try hosts.map { try $0.normalized() } }
        // 0.2.1 stored a single Host in this same Keychain item.
        return [try decoder.decode(Host.self,from:data).normalized()]
    }
    static func savedHosts() throws -> [Host] {
        var spec = query
        spec[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(spec as CFDictionary, &item)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let data = item as? Data else { throw AppIssue("无法读取已保存的电脑，请解锁后重试。") }
        return try decodeList(data)
    }

    static func saveHosts(_ hosts:[Host]) throws {
        if hosts.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw AppIssue("无法从钥匙串移除电脑。") }
            return
        }
        let values: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(hosts),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var result = SecItemUpdate(Self.query as CFDictionary, values as CFDictionary)
        if result == errSecItemNotFound {
            result = SecItemAdd(Self.query.merging(values) { _, new in new } as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw AppIssue("无法安全保存配对信息。") }
    }
}

private final class ConnectionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let endpoint: Host
    init(_ endpoint: Host) { self.endpoint = endpoint }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard !endpoint.pin.isEmpty && challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
        else { completionHandler(.performDefaultHandling, nil); return }
        guard let trust = challenge.protectionSpace.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let cert = chain.first,
              challenge.protectionSpace.host.lowercased() == endpoint.pinnedHost else {
            completionHandler(.cancelAuthenticationChallenge, nil); return
        }
        let fingerprint = SHA256.hash(data: SecCertificateCopyData(cert) as Data).map { String(format: "%02x", $0) }.joined()
        guard fingerprint == endpoint.pin else { completionHandler(.cancelAuthenticationChallenge, nil); return }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}

struct HostHealth: Decodable { let ok: Bool; let project: String; let api: Bool; let codex: Bool }
struct HostAccount: Decodable {
    struct Window: Decodable {
        let usedPercent: Double
        let windowDurationMins: Int?
        let resetsAt: Double?
        var label: String {
            guard let mins = windowDurationMins, mins > 0 else { return "当前周期" }
            if mins == 10080 { return "每周" }
            if mins.isMultiple(of:1440) { return "\(mins / 1440) 天" }
            return mins.isMultiple(of:60) ? "\(mins / 60) 小时" : "\(mins) 分钟"
        }
    }
    let auth: String
    let plan: String?
    let emailHint: String?
    let windows: [Window]?
    var displayName: String {
        switch auth {
        case "chatgpt": return ["ChatGPT",plan == "promax" ? "Pro Max" : plan?.capitalized,"· Codex 用量"].compactMap { $0 }.joined(separator:" ")
        case "apiKey": return "Codex · 主机 API 密钥计费"
        case "none": return "主机 Codex 尚未登录"
        default: return "Codex · 登录方式未知"
        }
    }
}

enum PairingCode {
    case workstation(Host)
    case chatGPT(URL?)
    case unsupported

    static func parse(_ payload: String) -> Self {
        let raw = payload.trimmingCharacters(in:.whitespacesAndNewlines)
        guard raw.utf8.count <= 8192 else { return .unsupported }
        if let parts = URLComponents(string:raw), let scheme = parts.scheme?.lowercased() {
            if scheme == "chatgpt" { return .chatGPT(nil) }
            if scheme == "https", parts.user == nil, parts.password == nil, parts.port == nil,
               ["chatgpt.com","www.chatgpt.com","chat.openai.com"].contains(parts.host?.lowercased()) {
                return .chatGPT(parts.url)
            }
        }
        let data = Data(raw.utf8)
        guard let json = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              var candidate = try? JSONDecoder().decode(Host.self,from:data) else { return .unsupported }
        candidate.deviceProof = nil
        if candidate.isRelay { candidate.createProof() }
        guard let host = try? candidate.normalized(), host.pin.count == 64, (24...128).contains(host.token.count)
        else { return .unsupported }
        if host.isDirect {
            guard json["type"] as? String == (host.isRelay ? "zhijian-relay-v1" : "zhijian-codex-v1") else { return .unsupported }
        } else {
            guard host.url.hasPrefix("https://"), json["type"] == nil || json["type"] as? String == "zhijian-pairing-v1" else { return .unsupported }
        }
        return .workstation(host.paired(replacing:nil,sameComputer:false))
    }
}
struct RemoteThread: Identifiable, Decodable { let id: String; let title: String; let active: Bool? }
struct WireLine: Codable { let role: String; let text: String; var turnId: String? }
struct TurnRequest: Encodable {
    let id: String
    let mode: String
    let threadId: String?
    let text: String
    let images: [String]
    let history: [WireLine]
}
struct HostEvent: Decodable {
    let type: String
    let threadId: String?
    let turnId: String?
    let text: String?
    let image: String?
    let approvalId: String?
}
private struct ThreadList: Decodable { var threads: [RemoteThread] }
private struct ThreadBody: Decodable { var messages: [WireLine] }
private struct Rejection: Decodable { var error: String }

final class BridgeClient: Sendable {
    let host: Host
    private let session: URLSession
    private let direct: DirectCodex?
    init(_ host: Host) {
        self.host = host
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 300
        session = URLSession(configuration: config, delegate: ConnectionDelegate(host), delegateQueue: nil)
        direct = host.isDirect ? DirectCodex(host,session:session) : nil
    }
    deinit { session.finishTasksAndInvalidate() }
    private func request(_ path: String, body: Data? = nil) throws -> URLRequest {
        guard !host.isDirect else { throw AppIssue("Codex 连接不能用于工作站请求。") }
        guard let url = URL(string: host.url + path) else { throw AppIssue("主机地址无效。") }
        var req = URLRequest(url: url)
        req.setValue("Bearer " + host.token, forHTTPHeaderField: "Authorization")
        req.timeoutInterval = path == "/chat" ? 600 : 18
        if let body {
            req.httpMethod = "POST"
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return req
    }
    private func failure(_ data: Data) -> AppIssue {
        AppIssue((try? JSONDecoder().decode(Rejection.self, from: data))?.error ?? "主机拒绝了请求，请检查配对或工程权限。")
    }
    private func call(_ path: String, body: Data? = nil) async throws -> Data {
        let (data, response) = try await session.data(for: request(path, body: body))
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw failure(data) }
        return data
    }
    func projects() async throws -> [CodexProject] {
        if let direct { return try await direct.projects() }
        let health = try await health()
        guard health.ok, health.codex else { throw AppIssue("此工作站尚未启用 Codex。") }
        return [CodexProject(id:"legacy",name:health.project,roots:[])]
    }
    func health() async throws -> HostHealth {
        if let direct {
            let count = try await direct.projects().count
            return HostHealth(ok:true,project:host.project?.name ?? "\(count) 个项目",api:false,codex:true)
        }
        return try JSONDecoder().decode(HostHealth.self, from: await call("/health"))
    }
    func account() async throws -> HostAccount {
        if let direct { return try await direct.account() }
        return try JSONDecoder().decode(HostAccount.self, from: await call("/account"))
    }
    func threads() async throws -> [RemoteThread] {
        if let direct { return try await direct.threads() }
        return try JSONDecoder().decode(ThreadList.self, from: await call("/threads")).threads
    }
    func history(_ id: String) async throws -> [WireLine] {
        if let direct { return try await direct.history(id) }
        guard !id.isEmpty, id.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { throw AppIssue("任务标识无效。") }
        return try JSONDecoder().decode(ThreadBody.self, from: await call("/threads/" + id)).messages
    }
    private func boardRequest(_ id:String) throws -> URLRequest {
        guard direct == nil else { throw AppIssue("Codex 直连时画布保存在此 iPad。") }
        guard !id.isEmpty, id.count <= 128,
              id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        else { throw AppIssue("任务标识无效。") }
        var req = try request("/threads/" + id + "/board")
        req.timeoutInterval = 90
        return req
    }
    func uploadBoard(_ data:Data, thread:String, version:String?) async throws -> String {
        guard !data.isEmpty, data.count <= 64 * 1024 * 1024 else { throw AppIssue("单份画布限 64 MiB。") }
        var req = try boardRequest(thread)
        req.httpMethod = "PUT"
        req.setValue("application/octet-stream",forHTTPHeaderField:"Content-Type")
        req.setValue(version ?? "*",forHTTPHeaderField:version == nil ? "If-None-Match" : "If-Match")
        let (reply,response) = try await session.upload(for:req,from:data)
        guard let http = response as? HTTPURLResponse else { throw AppIssue("工作站未响应。") }
        if http.statusCode == 412 { throw AppIssue("工作站上已有不同版本，已保留两边的数据。请先从工作站载入为新副本。") }
        guard http.statusCode == 200, let tag = http.value(forHTTPHeaderField:"ETag") else { throw failure(reply) }
        return tag
    }
    func downloadBoard(_ thread:String) async throws -> (Data,String)? {
        let (file,response) = try await session.download(for:boardRequest(thread))
        defer { try? FileManager.default.removeItem(at:file) }
        guard let http = response as? HTTPURLResponse else { throw AppIssue("工作站未响应。") }
        if http.statusCode == 204 { return nil }
        let size = try file.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0
        guard size <= 64 * 1024 * 1024 else { throw AppIssue("单份画布限 64 MiB。") }
        guard http.statusCode == 200, let tag = http.value(forHTTPHeaderField:"ETag"),
              http.mimeType == "application/octet-stream" else { throw failure(try Data(contentsOf:file)) }
        return (try Data(contentsOf:file,options:.mappedIfSafe),tag)
    }
    func stop(_ id: String) async throws {
        if let direct { return try await direct.stop(id) }
        _ = try await call("/stop", body: JSONEncoder().encode(["id":id]))
    }
    func approve(_ id: String, _ approvalID: String, allow: Bool) async throws {
        if let direct { return try await direct.approve(id,approvalID,allow:allow) }
        let body = try JSONSerialization.data(withJSONObject: ["id":id,"approvalId":approvalID,"allow":allow] as [String:Any])
        _ = try await call("/approve", body: body)
    }
    func stream(_ turn: TurnRequest, receive: @MainActor (HostEvent) -> Void) async throws {
        if let direct {
            guard turn.mode == "codex" else { throw AppIssue("直连电脑仅支持 Codex 工程任务。") }
            return try await direct.stream(turn,receive:receive)
        }
        let req = try request("/chat", body: JSONEncoder().encode(turn))
        let (bytes, response) = try await session.bytes(for: req)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            var body = Data()
            for try await byte in bytes { body.append(byte); if body.count > 4096 { break } }
            throw failure(body)
        }
        let decoder = JSONDecoder()
        for try await line in bytes.lines where !line.isEmpty {
            try Task.checkCancellation()
            let event = try decoder.decode(HostEvent.self, from: Data(line.utf8))
            if event.type == "error" { throw AppIssue(event.text ?? "主机返回错误。") }
            await receive(event)
            if event.type == "done" { return }
        }
        throw AppIssue("连接中断，已保留收到的内容。请先检查远端任务状态。")
    }
}

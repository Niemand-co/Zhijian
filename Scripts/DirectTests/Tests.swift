import Foundation

struct AppIssue: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

@main struct DirectTests {
    @MainActor static func run() async throws {
        let payload = FileHandle.standardInput.readDataToEndOfFile()
        guard let records = try JSONSerialization.jsonObject(with:payload) as? [[String:Any]], records.count == 2
        else { throw AppIssue("expected two loopback fixtures") }
        func scan(_ record:[String:Any]) throws -> Host {
            let value = String(decoding:try JSONSerialization.data(withJSONObject:record),as:UTF8.self)
            guard case .workstation(let host) = PairingCode.parse(value) else { throw AppIssue("invalid test QR") }
            return host
        }
        let a = try scan(records[0]), b = try scan(records[1])
        precondition(a.identity != b.identity)
        for host in [a,b] {
            precondition(URL(string:host.url)?.host == "127.0.0.1" && host.isDirect)
            #if ZH_RELAY_TEST && os(macOS)
            precondition(host.isRelay && host.deviceProof?.count == 43 && host.approvalCode?.count == 10)
            #else
            precondition(!host.isRelay && host.deviceProof == nil)
            #endif
        }
        let legacy = try Host.decodeList(Data(#"{"url":"https://127.0.0.1:8787","token":"synthetic-legacy","pin":""}"#.utf8))
        precondition(legacy.count == 1 && !legacy[0].isDirect && legacy[0].identity == "https://127.0.0.1:8787|")
        let saved = try Host.decodeList(JSONEncoder().encode([a,b]))
        precondition(saved == [a,b])
        let project = CodexProject(id:"test",name:"项目",roots:["local"])
        var replacement = a.selecting(project)
        replacement.pin = String(repeating:"a",count:64)
        replacement.originalPin = b.pin
        var qr = try JSONSerialization.jsonObject(with:JSONEncoder().encode(replacement)) as! [String:Any]
        func parse() throws -> PairingCode {
            PairingCode.parse(String(decoding:try JSONSerialization.data(withJSONObject:qr),as:UTF8.self))
        }
        qr["type"] = "zhijian-pairing-v1"
        guard case .unsupported = try parse() else { fatalError("wrong QR type") }
        qr["type"] = a.isRelay ? "zhijian-relay-v1" : "zhijian-codex-v1"
        guard case .workstation(let next) = try parse() else { fatalError("direct QR") }
        precondition(next.name == a.name && next.project == nil && next.originalPin == nil)
        if a.isRelay { precondition(next.deviceProof != a.deviceProof) }
        let linked = next.paired(replacing:a,sameComputer:true)
        precondition(linked.pin == next.pin && linked.id != a.id && linked.identity == a.identity)
        precondition(next.paired(replacing:a,sameComputer:false).identity != a.identity)
        precondition(next.paired(replacing:b,sameComputer:true).originalPin == nil)
        let restored = try Host.decodeList(JSONEncoder().encode([linked]))
        precondition(restored[0].selecting(project).identity == a.selecting(project).identity)
        precondition(next.paired(replacing:restored[0],sameComputer:false).identity == a.identity)
        print("PASS legacy pairing, QR isolation, confirmed certificate rotation")
        func reject(_ host:Host, _ reason:String) async throws {
            // Reject real wrong values on the wire, not a locally malformed URL or token.
            let validShape = try host.normalized()
            do { _ = try await BridgeClient(validShape).projects() }
            catch { return }
            throw AppIssue("unexpected access: " + reason)
        }
        func changed(_ code:String) -> String {
            (code.first == "a" ? "b" : "a") + code.dropFirst()
        }
        var invalid = a
        invalid.pin = String(repeating:"0", count:64)
        try await reject(invalid,"pin")
        invalid = a
        invalid.token = changed(a.token)
        try await reject(invalid,"token")
        print("PASS TLS pin and bearer")
        if let admission = a.admission {
            invalid = a
            invalid.admission = changed(admission)
            try await reject(invalid,"outer admission")
            print("PASS relay admission")
        }
        async let left = BridgeClient(a).projects()
        async let right = BridgeClient(b).projects()
        let (projects, other) = try await (left,right)
        precondition(projects.count == 2 && other.count == 1)
        precondition(other.first?.name == "Other")
        let one = projects.first { $0.name == "纸间 A" }!
        let two = projects.first { $0.name == "B" }!
        precondition(one.roots.count == 2)
        print("PASS independent computer lists, multi-root")
        if a.isRelay {
            let secondDevice = try scan(records[0])
            precondition(secondDevice.deviceProof != a.deviceProof && secondDevice.token == a.token &&
                         secondDevice.pin == a.pin && secondDevice.admission == a.admission)
            try await reject(secondDevice,"second device using same QR")
            let reopened = try await BridgeClient(saved[0]).projects()
            precondition(Set(reopened) == Set(projects))
            print("PASS second device rejected, approved iPad reconnected with saved proof")
        }
        let client = BridgeClient(a.selecting(one))
        let account = try await client.account()
        precondition(account.auth == "none")
        let initial = try await client.threads()
        precondition(initial.isEmpty)
        func request(_ id: String, _ thread: String? = nil) -> TurnRequest {
            let prompt = ["turn","delta"].contains(id) ? "stop-test-" + id : "本地测试"
            return TurnRequest(id:id,mode:"codex",threadId:thread,text:prompt,images:[],history:[])
        }
        for roots in [[], ["not-a-root"]] {
            let stale = BridgeClient(a.selecting(CodexProject(id:one.id,name:one.name,roots:roots)))
            do { try await stale.stream(request("bad-root")) { _ in }; fatalError("invalid root") } catch {}
        }
        print("PASS absent and stale root rejected")
        var output = "", threadID: String?, turnID: String?
        try await client.stream(request("first")) { event in
            if event.type == "thread" { threadID = event.threadId }
            if event.type == "turn" { turnID = event.turnId }
            if event.type == "delta" { output += event.text ?? "" }
        }
        guard let threadID, let turnID, output == "模拟回复" else { fatalError("empty turn") }
        print("PASS thread/start + turn/start and deltas")
        let owned = try await client.threads()
        precondition(owned.map(\.id) == [threadID])
        let second = BridgeClient(a.selecting(two))
        let others = try await second.threads()
        precondition(others.isEmpty)
        do { _ = try await second.history(threadID); fatalError("cross-project history") } catch {}
        do { try await second.stream(request("wrong",threadID)) { _ in }; fatalError("cross-project resume") } catch {}
        let lines = try await client.history(threadID)
        precondition(lines.map(\.text) == ["本地测试","模拟回复"] && lines.last?.turnId == turnID)
        print("PASS project scope, matching turn history")
        let reordered = CodexProject(id:one.id,name:one.name,roots:Array(one.roots.reversed()))
        let resuming = BridgeClient(a.selecting(reordered))
        output = ""
        try await resuming.stream(request("resume",threadID)) { event in
            if event.type == "delta" { output += event.text ?? "" }
        }
        let latest = try await resuming.history(threadID)
        precondition(output == "模拟回复" && latest.map(\.text) == ["本地测试","模拟回复","本地测试","模拟回复"])
        print("PASS thread/read + resume after root reorder")
        for signal in ["turn", "delta"] {
            let begun = AsyncStream<Void>.makeStream()
            let pending = Task {
                defer { begun.continuation.finish() }
                try await client.stream(request(signal,threadID)) { event in
                    if event.type == signal { begun.continuation.yield(()) }
                }
            }
            var iterator = begun.stream.makeAsyncIterator()
            guard await iterator.next() != nil else {
                try await pending.value
                fatalError("missing signal")
            }
            if signal == "turn" { pending.cancel() }
            try await client.stop(signal)
            do { try await pending.value; precondition(signal == "delta") }
            catch is CancellationError { precondition(signal == "turn") }
            let stopped = try await client.threads()
            precondition(stopped.first?.active == false)
            print("PASS stop after " + signal)
        }
    }

    static func main() async {
        do { try await run() }
        catch { print("FAIL", error.localizedDescription); exit(1) }
    }
}

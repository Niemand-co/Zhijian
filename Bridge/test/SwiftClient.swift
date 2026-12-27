// Compile alongside the real app transport. Only runs against the local fixture.
import Foundation

struct AppIssue: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

@main
struct SwiftClient {
    @MainActor static func main() async throws {
        let input = FileHandle.standardInput.readDataToEndOfFile()
        let host = try JSONDecoder().decode(Host.self, from:input).normalized()
        guard case .workstation(let scanned) = PairingCode.parse(String(decoding:input,as:UTF8.self)),
              scanned == host,
              case .chatGPT = PairingCode.parse("https://chatgpt.com/remote"),
              case .chatGPT = PairingCode.parse("chatgpt://remote"),
              case .unsupported = PairingCode.parse("https://chatgpt.com.invalid/remote"),
              case .unsupported = PairingCode.parse("other code") else { fatalError("Unexpected QR classification") }
        precondition(URL(string: host.url)?.host == "127.0.0.1" && host.pin.count == 64)
        let bridge = BridgeClient(host)
        let health = try await bridge.health()
        precondition(health.ok && health.codex && !health.api)
        let account = try await bridge.account()
        precondition(account.auth == "chatgpt" && account.plan == "plus")
        precondition(account.windows?.first?.usedPercent == 12.5 && account.windows?.first?.windowDurationMins == 300)
        precondition(account.emailHint == "a•••@e•••")
        let threads = try await bridge.threads()
        precondition(threads.contains { $0.id == "old" })
        let history = try await bridge.history("old")
        precondition(history.last?.text == "回答" && history.last?.turnId == "past")
        let empty = try await bridge.downloadBoard("old")
        precondition(empty == nil)
        let bytes = Data(repeating:15,count:1024*101)
        let first = try await bridge.uploadBoard(bytes,thread:"old",version:nil)
        let copy = try await bridge.downloadBoard("old")
        precondition(copy?.0 == bytes && copy?.1 == first)
        let newer = try await bridge.uploadBoard(Data([1,2,3]),thread:"old",version:first)
        precondition(first != newer)
        do {
            _ = try await bridge.uploadBoard(bytes,thread:"old",version:first)
            fatalError("Stale upload accepted")
        } catch let issue as AppIssue {
            precondition(issue.localizedDescription.contains("不同版本"))
        }
        print("Swift client passed · empty board, backup, restore, update and conflict handling")
        let request = TurnRequest(id:UUID().uuidString, mode:"codex", threadId:"old",
                                  text:"hello", images:[], history:[])
        var reply = "", thread = "", turn = ""
        try await bridge.stream(request) { event in
            switch event.type {
            case "thread": thread = event.threadId ?? ""
            case "turn": turn = event.turnId ?? ""
            case "delta": reply += event.text ?? ""
            default: break
            }
        }
        precondition(thread == "old" && turn == "turn1" && reply == "增量回答")
        reply = ""
        let second = TurnRequest(id:UUID().uuidString, mode:"chat", threadId:nil, text:"继续",
                                 images:[], history:[WireLine(role:"user",text:"历史问题")])
        try await bridge.stream(second) { if $0.type == "delta" { reply += $0.text ?? "" } }
        precondition(reply == "仅聊天")
        print("Swift client passed · HTTPS, pairing, tasks, history, turn IDs, chat and Codex streaming")
    }
}

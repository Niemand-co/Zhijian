import Foundation
import PencilKit

// The macOS executable uses the real archive code, PencilKit and ImageIO with
// a fresh filesystem root. The iOS check separately uses the app's Library.swift.
enum ModelRoute { case chat, local, codex, api }
struct Picture: Equatable {
    var id = UUID().uuidString
    let label: String
    var sourceID: String?
}
struct ChatLine {
    var role: String
    var text: String
    var pictures: [Picture] = []
    var route: ModelRoute?
    var origin: String?
    var turnId: String?
}
struct Conversation {
    var id = UUID()
    var lines: [ChatLine] = []
    var route = ModelRoute.codex
    var thread: String? = "task-1"
    var hostKey: String? = "PRIVATE_HOST"
    var draft = "PRIVATE_DRAFT"
    var attachments: [Picture] = []
    var pages: [Picture] = []
    var number = 0
}
struct AppIssue: Error {
    let detail: String
    init(_ detail: String) { self.detail = detail }
}
enum Shelf {
    static let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    static func url(_ name: String) -> URL { root.appending(path: name) }
    static func boardFile(_ id: UUID) -> URL { url(id.uuidString + ".board") }
}

@main @MainActor
enum BoardTests {
    typealias Object = [String: Any]
    static func reject(_ operation: () throws -> Void) throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: Shelf.root.path).sorted()
        do {
            try operation()
            throw UnexpectedSuccess()
        } catch is UnexpectedSuccess { throw AppIssue("Invalid input accepted") }
        catch {
            let after = try FileManager.default.contentsOfDirectory(atPath: Shelf.root.path).sorted()
            precondition(files == after, "Rejected restore left files behind")
        }
    }
    struct UnexpectedSuccess: Error {}

    static func main() throws {
        try FileManager.default.createDirectory(at: Shelf.root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: Shelf.root) }
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        let drawing = PKDrawing().dataRepresentation()
        let page = Picture(label: "手写 1")
        let frame = Picture(label: "图 07")
        let clip = Picture(label: "画布选区", sourceID: page.id)
        let view = Picture(label: "画布视口", sourceID: UUID().uuidString)
        let photo = Picture(label: "PRIVATE_FILENAME")
        for pic in [page, frame, clip, view] { try png.write(to: Shelf.url(pic.id + ".image")) }
        try drawing.write(to: Shelf.url(page.id + ".drawing"))
        try png.write(to: Shelf.url(page.id + ".base.image"))

        var room = Conversation()
        room.pages = [page]
        room.number = 7
        room.attachments = [photo]
        room.lines = [
            ChatLine(role: "user", text: "PRIVATE_BODY", pictures: [clip, view, photo], route: .codex, turnId: "turn1"),
            ChatLine(role: "assistant", text: "PRIVATE_REPLY", pictures: [frame], route: .codex, turnId: "turn1"),
            ChatLine(role: "user", text: "", pictures: [frame], route: .codex, turnId: "turn2")
        ]
        let excluded = Picture(label: "画布选区", sourceID: page.id)
        for route in [ModelRoute.chat, .local, .api] {
            room.lines.append(ChatLine(role: "user", text: "", pictures: [excluded], route: route, turnId: "excluded"))
        }
        room.lines.append(ChatLine(role: "user", text: "", pictures: [excluded], route: .codex, origin: "other", turnId: "other"))
        let records: [String: Object] = [
            "document:document": ["id": "document:document", "typeName": "document"],
            "page:p": ["id": "page:p", "typeName": "page"],
            "shape:hand": ["id": "shape:hand", "typeName": "shape", "meta": ["sourceID": page.id]],
            "shape:frame": ["id": "shape:frame", "typeName": "shape", "meta": ["sourceID": frame.id]]
        ]
        let location: Object = ["page": "page:p", "shapes": ["shape:hand"], "bounds": ["x": 5, "y": 4, "w": 12, "h": 12]]
        let snapshot: Object = ["document": ["store": records, "schema": [:] as Object],
                                "session": ["currentPageId": "page:p"], "locations": [view.sourceID!: location]]
        let originalBoard = try JSONSerialization.data(withJSONObject: snapshot)
        try originalBoard.write(to: Shelf.boardFile(room.id))
        let bytes = try BoardArchive.pack(room)
        let payload = try PropertyListSerialization.propertyList(from: bytes, format: nil) as! Object
        let xml = try PropertyListSerialization.data(fromPropertyList: payload, format: .xml, options: 0)
        precondition(!String(decoding: xml, as: UTF8.self).contains("PRIVATE_"))
        precondition((payload["assets"] as! [Object]).count == 4)
        print("PASS  Codex-only image selection, deduplication and private fields")

        let destination = Conversation(lines: [
            ChatLine(role: "user", text: "local", route: .local, turnId: "turn1"),
            ChatLine(role: "user", text: "question", route: .codex, turnId: "turn1"),
            ChatLine(role: "assistant", text: "answer", route: .codex, turnId: "turn1")
        ])
        let sentinel = Data("retained".utf8)
        try sentinel.write(to: Shelf.url(page.id + ".image"))
        let restored = try BoardArchive.restore(bytes, into: destination)
        precondition(restored.id == destination.id && restored.number == 7 && restored.pages.count == 1)
        let savedPage = restored.pages[0]
        precondition(savedPage.id != page.id)
        for (name, data) in [(savedPage.id + ".image", png), (savedPage.id + ".base.image", png),
                             (savedPage.id + ".drawing", drawing), (page.id + ".image", sentinel)] {
            let disk = try Data(contentsOf: Shelf.url(name))
            precondition(disk == data)
        }
        precondition(restored.lines.count == 4 && restored.lines[0].pictures.isEmpty)
        precondition(restored.lines[1].text == "question" && restored.lines[1].pictures[0].sourceID == savedPage.id)
        precondition(restored.lines[1].pictures[1].sourceID == view.sourceID)
        precondition(restored.lines[2].text == "answer" && restored.lines[2].pictures == restored.lines[3].pictures)
        let board = try JSONSerialization.jsonObject(with: Data(contentsOf: Shelf.boardFile(restored.id))) as! Object
        let store = (board["document"] as! Object)["store"] as! [String: Object]
        precondition((store["shape:hand"]!["meta"] as! Object)["sourceID"] as? String == savedPage.id)
        precondition((store["shape:frame"]!["meta"] as! Object)["sourceID"] as? String == restored.lines[2].pictures[0].id)
        let original = try Data(contentsOf: Shelf.boardFile(room.id))
        precondition(original == originalBoard)
        _ = try BoardArchive.pack(restored)
        print("PASS  PencilKit page, PNGs, conversation links, fresh IDs and tldraw references")

        try reject { _ = try BoardArchive.pack(Conversation(route: .chat)) }
        try reject { _ = try BoardArchive.restore(bytes, into: destination) }
        try reject { _ = try BoardArchive.restore(bytes, into: Conversation(thread: "other")) }
        try reject { _ = try BoardArchive.restore(Data(count: 64 * 1024 * 1024 + 1), into: Conversation()) }
        try reject { _ = try BoardArchive.restore(bytes.prefix(bytes.count / 2), into: Conversation()) }
        for (key, value): (String, Any) in [("id", "../library.json"), ("drawing", Data()), ("image", sentinel)] {
            var corrupt = payload
            var assets = payload["assets"] as! [Object]
            assets[0][key] = value
            corrupt["assets"] = assets
            let data = try PropertyListSerialization.data(fromPropertyList: corrupt, format: .binary, options: 0)
            try reject { _ = try BoardArchive.restore(data, into: Conversation()) }
        }
        for (key, value): (String, Any) in [("turnId", "../bad"), ("role", "system")] {
            var corrupt = payload
            var links = payload["links"] as! [Object]
            links[0][key] = value
            corrupt["links"] = links
            let data = try PropertyListSerialization.data(fromPropertyList: corrupt, format: .binary, options: 0)
            try reject { _ = try BoardArchive.restore(data, into: Conversation()) }
        }
        let oversized = Conversation()
        let url = Shelf.boardFile(oversized.id)
        try Data().write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 64 * 1024 * 1024 + 1)
        try handle.close()
        try reject { _ = try BoardArchive.pack(oversized) }
        print("PASS  Existing files, wrong task, oversize, truncation, malformed IDs and media")
    }
}

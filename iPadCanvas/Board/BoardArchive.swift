import Foundation
import ImageIO
import PencilKit

/// The archive has no filesystem paths, conversations, message bodies or host credentials.
/// Board objects already include their artwork and text in the tldraw snapshot.
@MainActor
enum BoardArchive {
    private static let limit = 64 * 1024 * 1024
    private static let invalid = AppIssue("画布备份格式或素材无效。")
    private static let tooLarge = AppIssue("画布备份超过 64 MiB，请减少素材后重试。")

    private struct File: Codable {
        let version: Int
        let thread: String
        let number: Int
        let board: Data
        var pages: [UUID] = []
        var assets: [Asset] = []
        var links: [Link] = []
    }

    private struct Asset: Codable {
        let id: UUID
        let label: String
        let source: UUID?
        let image: Data
        let drawing: Data?
        let base: Data?
    }

    private struct Link: Codable {
        let turnId: String
        let role: String
        let images: [UUID]
    }

    private static func identifier(_ value: String) throws -> UUID {
        guard value.utf8.count == 36, let id = UUID(uuidString: value) else { throw invalid }
        return id
    }

    private static func validToken(_ value: String) -> Bool {
        (1...128).contains(value.utf8.count) && value.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }

    private static func task(_ room: Conversation) throws -> String {
        guard room.route == .codex, let id = room.thread, validToken(id) else {
            throw AppIssue("请先打开已配对主机上的 Codex 任务。")
        }
        return id
    }

    private static func remoteNumber(_ label: String) -> Int? {
        guard label.hasPrefix("图 "), label.utf8.count <= 14,
              let n = Int(label.dropFirst(2)), (1...999_999_999).contains(n),
              String(format: "图 %02d", n) == label else { return nil }
        return n
    }

    static func pack(_ room: Conversation) throws -> Data {
        let thread = try task(room)
        var remaining = limit
        func read(_ url: URL) throws -> Data {
            let info = try FileManager.default.attributesOfItem(atPath: url.path)
            guard info[.type] as? FileAttributeType == .typeRegular,
                  let count = info[.size] as? NSNumber, count.intValue > 0 else { throw invalid }
            guard count.intValue <= remaining else { throw tooLarge }
            let bytes = try Data(contentsOf: url)
            guard bytes.count == count.intValue else { throw AppIssue("画布正在保存，请稍后重试。") }
            remaining -= bytes.count
            return bytes
        }
        let boardURL = Shelf.boardFile(room.id)
        guard FileManager.default.fileExists(atPath: boardURL.path) else {
            throw AppIssue("还没有保存的画布。")
        }
        var file = File(version: 1, thread: thread, number: room.number, board: try read(boardURL))
        var included = Set<UUID>()
        func add(_ picture: Picture, page: Bool) throws -> UUID {
            let id = try identifier(picture.id)
            guard included.insert(id).inserted else { return id }
            let base = Shelf.url(id.uuidString + ".base.image")
            file.assets.append(Asset(
                id: id, label: picture.label, source: try picture.sourceID.map(identifier),
                image: try read(Shelf.url(id.uuidString + ".image")),
                drawing: page ? try read(Shelf.url(id.uuidString + ".drawing")) : nil,
                base: page && FileManager.default.fileExists(atPath: base.path) ? try read(base) : nil
            ))
            return id
        }
        for page in room.pages {
            let id = try add(page, page: true)
            file.pages.append(id)
        }
        let lines = room.lines.filter {
            $0.route == .codex && $0.turnId != nil && ($0.origin == nil || $0.origin == room.hostKey)
        }
        let returned = Set(lines.filter { $0.role == "assistant" }.flatMap(\.pictures)
            .filter { remoteNumber($0.label) != nil }.map(\.id))
        for line in lines {
            guard let turn = line.turnId, line.role == "user" || line.role == "assistant" else { continue }
            var ids: [UUID] = []
            for picture in line.pictures {
                let reference = line.role == "user" && picture.sourceID != nil &&
                    ["画布选区", "画布视口"].contains(picture.label)
                guard reference || returned.contains(picture.id) else { continue }
                ids.append(try add(picture, page: false))
            }
            if !ids.isEmpty { file.links.append(Link(turnId: turn, role: line.role, images: ids)) }
        }
        try validate(file)
        _ = try snapshot(file.board, remapping: [:])
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let output = try encoder.encode(file)
        guard output.count <= limit else { throw tooLarge }
        return output
    }

    static func restore(_ data: Data, into room: Conversation) throws -> Conversation {
        let thread = try task(room)
        let boardURL = Shelf.boardFile(room.id)
        guard room.pages.isEmpty, !FileManager.default.fileExists(atPath: boardURL.path) else {
            throw AppIssue("目标已有本地画布，请在新会话中恢复。")
        }
        guard data.count <= limit else { throw tooLarge }
        guard data.starts(with: "bplist00".utf8),
              let file = try? PropertyListDecoder().decode(File.self, from: data), file.thread == thread else {
            throw AppIssue("备份无效或属于不同的 Codex 任务。")
        }
        try validate(file)
        // A restore is a separate editable copy. Never reuse a local asset or a filename
        // supplied by the server, even if it appears to be byte-for-byte identical.
        var ids: [UUID: UUID] = [:]
        for asset in file.assets { ids[asset.id] = UUID() }
        let board = try snapshot(file.board, remapping: ids)
        var pictures: [UUID: Picture] = [:]
        var result = room
        result.number = max(room.number, file.number)
        for asset in file.assets {
            guard let id = ids[asset.id] else { throw invalid }
            let source = asset.source.map { (ids[$0] ?? $0).uuidString }
            pictures[asset.id] = Picture(id: id.uuidString, label: asset.label, sourceID: source)
            result.number = max(result.number, remoteNumber(asset.label) ?? 0)
        }
        result.pages = file.pages.compactMap { pictures[$0] }
        for link in file.links {
            let found = result.lines.lastIndex {
                $0.route == .codex && $0.turnId == link.turnId && $0.role == link.role &&
                    ($0.origin == nil || $0.origin == room.hostKey)
            }
            let index: Int
            if let found {
                index = found
            } else {
                // Codex can omit an image-only message or truncate older turns.
                index = result.lines.firstIndex { $0.route == .codex && $0.turnId == link.turnId && $0.role == "assistant" }
                    ?? result.lines.endIndex
                result.lines.insert(ChatLine(role: link.role, text: "", route: .codex,
                                              origin: room.hostKey, turnId: link.turnId), at: index)
            }
            for id in link.images {
                guard let picture = pictures[id] else { throw invalid }
                if !result.lines[index].pictures.contains(picture) { result.lines[index].pictures.append(picture) }
            }
        }

        var created: [URL] = []
        func write(_ bytes: Data, _ url: URL) throws {
            try bytes.write(to: url, options: [.withoutOverwriting, .completeFileProtectionUntilFirstUserAuthentication])
            created.append(url)
        }
        do {
            for asset in file.assets {
                guard let name = pictures[asset.id]?.id else { throw invalid }
                try write(asset.image, Shelf.url(name + ".image"))
                if let drawing = asset.drawing { try write(drawing, Shelf.url(name + ".drawing")) }
                if let base = asset.base { try write(base, Shelf.url(name + ".base.image")) }
            }
            try write(board, boardURL)
        } catch {
            for url in created { try? FileManager.default.removeItem(at: url) }
            throw error
        }
        return result
    }

    private static func validate(_ file: File) throws {
        guard file.version == 1, (0...999_999_999).contains(file.number),
              file.assets.count <= 4096, file.pages.count <= file.assets.count,
              file.links.count <= 8192 else { throw invalid }
        let pages = Set(file.pages)
        guard pages.count == file.pages.count else { throw invalid }
        var available = Set<UUID>()
        var remaining = limit - file.board.count
        for asset in file.assets {
            remaining -= asset.image.count + (asset.base?.count ?? 0) + (asset.drawing?.count ?? 0)
            guard remaining >= 0 else { throw tooLarge }
            guard available.insert(asset.id).inserted, (1...256).contains(asset.label.utf8.count),
                  !asset.label.contains(where: { $0.isNewline }) else { throw invalid }
            try validatePNG(asset.image)
            if pages.contains(asset.id) {
                guard let drawing = asset.drawing, !drawing.isEmpty,
                      (try? PKDrawing(data: drawing)) != nil else { throw invalid }
                if let base = asset.base { try validatePNG(base) }
            } else {
                let reference = ["画布选区", "画布视口"].contains(asset.label) && asset.source != nil
                guard asset.drawing == nil, asset.base == nil, reference || remoteNumber(asset.label) != nil
                else { throw invalid }
            }
        }
        var expected = pages
        var remainingLinks = 16_384
        for link in file.links {
            remainingLinks -= link.images.count
            guard validToken(link.turnId), ["user", "assistant"].contains(link.role),
                  remainingLinks >= 0, !link.images.isEmpty, link.images.count <= available.count,
                  pages.isDisjoint(with: link.images) else { throw invalid }
            expected.formUnion(link.images)
        }
        guard expected == available else { throw invalid }
    }

    private static func validatePNG(_ data: Data) throws {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == "public.png", CGImageSourceGetCount(source) == 1,
              CGImageSourceGetStatus(source) == .statusComplete,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int,
              (1...16384).contains(width), (1...16384).contains(height), width * height <= 64_000_000
        else { throw invalid }
    }

    private static func snapshot(_ data: Data, remapping ids: [UUID: UUID]) throws -> Data {
        typealias Object = [String: Any]
        guard var root = try JSONSerialization.jsonObject(with: data) as? Object,
              Set(root.keys).isSubset(of: ["document", "session", "locations"]),
              var document = root["document"] as? Object, document["schema"] is Object,
              var store = document["store"] as? [String: Object], store["document:document"] != nil,
              let session = root["session"] as? Object, let current = session["currentPageId"] as? String,
              current.hasPrefix("page:"), store[current] != nil else { throw invalid }
        for (key, var record) in store {
            guard let type = record["typeName"] as? String, key.hasPrefix(type + ":"),
                  record["id"] as? String == key else { throw invalid }
            guard var meta = record["meta"] as? Object, let source = meta["sourceID"] else { continue }
            guard let raw = source as? String else { throw invalid }
            let id = try identifier(raw)
            meta["sourceID"] = (ids[id] ?? id).uuidString
            record["meta"] = meta
            store[key] = record
        }
        if let raw = root["locations"] {
            guard let locations = raw as? [String: Object] else { throw invalid }
            var rewritten: [String: Object] = [:]
            for (key, value) in locations {
                let id = try identifier(key)
                let newKey = (ids[id] ?? id).uuidString
                guard rewritten[newKey] == nil, let page = value["page"] as? String, page.hasPrefix("page:"),
                      let shapes = value["shapes"] as? [String], shapes.allSatisfy({ $0.hasPrefix("shape:") }),
                      let rect = value["bounds"] as? Object,
                      ["x", "y", "w", "h"].allSatisfy({ (rect[$0] as? NSNumber)?.doubleValue.isFinite == true }),
                      (rect["w"] as? NSNumber)?.doubleValue ?? 0 > 0, (rect["h"] as? NSNumber)?.doubleValue ?? 0 > 0
                else { throw invalid }
                rewritten[newKey] = value
            }
            root["locations"] = rewritten
        }
        if ids.isEmpty { return data }
        document["store"] = store
        root["document"] = document
        let bytes = try JSONSerialization.data(withJSONObject: root, options: [.withoutEscapingSlashes])
        guard bytes.count <= limit else { throw tooLarge }
        return bytes
    }
}

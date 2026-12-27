import SwiftUI

enum ModelRoute: String, Codable, CaseIterable, Identifiable {
    case chat, codex, local, api
    var id: String { rawValue }
    var title: String {
        switch self {
        case .chat: "工作站对话"
        case .codex: "远端 Codex"
        case .local: "Apple 设备端"
        case .api: "OpenAI API"
        }
    }
    var icon: String {
        switch self {
        case .chat: "bubble.left"
        case .codex: "terminal"
        case .local: "ipad"
        case .api: "network"
        }
    }
}

struct Picture: Codable, Identifiable, Hashable {
    var id = UUID().uuidString
    var label: String
    var sourceID: String?
    var image: UIImage? { Shelf.image(id) }
}

struct ChatLine: Codable, Identifiable {
    var id = UUID()
    let role: String
    var text: String
    var pictures: [Picture] = []
    var route: ModelRoute?
    var origin: String?
    var turnId: String?
    var notice: String?
    var failed = false
}

struct Conversation: Codable, Identifiable {
    var id = UUID()
    var title = "新对话"
    var lines: [ChatLine] = []
    var route: ModelRoute = .chat
    var thread: String?
    var hostKey: String?
    var remoteProjectID: String?
    var remoteProjectName: String?
    var remoteRoots: [String]?
    var computerName: String?
    var boardOpen = false
    var split: Double = 0.36
    var pinned = false
    var draft = ""
    var attachments: [Picture] = []
    var edited = Date()
    var pages: [Picture] = []
    var number = 0
    var boardVersion: String?
    var boardBackupDate: Date?
}

struct PencilPageRequest: Identifiable {
    var id: String = UUID().uuidString
    var base: UIImage?
    var drawing: Data?
    var replacing = false
}

enum Shelf {
    static let root: URL = {
        var folder = "Workspace-v1"
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-canvasUITesting") { folder = "Test-" + UUID().uuidString }
        #endif
        let url = URL.applicationSupportDirectory.appending(path: folder, directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
    static func url(_ name: String) -> URL { root.appending(path: name) }
    static func image(_ id: String) -> UIImage? {
        UIImage(contentsOfFile: url(id + ".image").path)
    }
    static func store(_ image: UIImage, label: String, source: String? = nil, id: String = UUID().uuidString) throws -> Picture {
        guard let data = image.pngData() else { throw AppIssue("图片无法读取。") }
        try data.write(to: url(id + ".image"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return Picture(id: id, label: label, sourceID: source)
    }
    static func read() throws -> [Conversation] {
        guard FileManager.default.fileExists(atPath: url("library.json").path) else { return [] }
        return try JSONDecoder().decode([Conversation].self, from: Data(contentsOf: url("library.json")))
    }
    static func save(_ sessions: [Conversation]) throws {
        try JSONEncoder().encode(sessions).write(to: url("library.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    static func boardFile(_ id: UUID) -> URL { url(id.uuidString + ".board") }
}

struct AppIssue: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { self.errorDescription = message }
}

extension UIImage {
    func scaledToFit(_ longest: CGFloat) -> UIImage {
        let ratio = min(1, longest / max(size.width, size.height, 1))
        if ratio == 1 && scale == 1 && imageOrientation == .up { return self }
        let target = CGSize(width: max(1, round(size.width * ratio)), height: max(1, round(size.height * ratio)))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: target))
        }
    }
    var forInference: String? {
        guard let jpg = scaledToFit(1664).jpegData(compressionQuality: 0.86) else { return nil }
        return "data:image/jpeg;base64," + jpg.base64EncodedString()
    }
    static func fromDataURL(_ value: String) -> UIImage? {
        guard value.hasPrefix("data:image/"), let split = value.firstIndex(of: ","),
              let data = Data(base64Encoded: String(value[value.index(after: split)...])) else { return nil }
        return UIImage(data: data)
    }
}

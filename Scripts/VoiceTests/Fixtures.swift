import Foundation

// Same-module stand-ins keep the original VoiceSession.swift intact on both SDKs.
@MainActor final class UIApplication {
    enum State { case active, inactive, background }
    static let shared = UIApplication()
    var applicationState = State.active
}

struct SystemLanguageModel {
    enum Availability { case available }
    static let `default` = Self()
    var availability = Availability.available
}

struct TestError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

@MainActor final class VoiceEngine {
    // Hold callbacks after cancellation so a test can deliver them out of order.
    struct Input {
        let locale: String
        let autoFinish: Bool
        let partial: (String) -> Void
        let complete: (Result<String, Error>) -> Void
    }
    struct Output {
        let text: String
        let locale: String
        let complete: () -> Void
    }

    static weak var latest: VoiceEngine?
    var inputs: [Input] = []
    var outputs: [Output] = []
    var isListening = false
    var isSpeaking = false
    var lastError: String?
    var finishCount = 0

    init() { Self.latest = self }
    func usesOnDeviceRecognition(locale: String) -> Bool { true }
    func listen(locale: String, autoFinish: Bool, partial: @escaping (String) -> Void,
                completion: @escaping (Result<String, Error>) -> Void) {
        lastError = nil
        isListening = true
        inputs.append(Input(locale: locale, autoFinish: autoFinish, partial: partial, complete: completion))
    }
    func finishListening() { finishCount += 1 }
    func speak(_ text: String, locale: String, completion: @escaping () -> Void) {
        lastError = nil
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            completion()
            return
        }
        isSpeaking = true
        outputs.append(Output(text: text, locale: locale, complete: completion))
    }
    func cancel() { isListening = false; isSpeaking = false }

    func recognize(_ text: String) {
        isListening = false
        inputs.last?.complete(.success(text))
    }
    func fail(_ reason: String) {
        isListening = false
        lastError = reason
        inputs.last?.complete(.failure(TestError(reason)))
    }
    func finishSpeech(error: String? = nil) {
        isSpeaking = false
        lastError = error
        outputs.last?.complete()
    }
}

@MainActor final class Workspace {
    enum Route { case local, codex, api }
    struct Line { let role: String; let text: String; let failed: Bool }
    struct Room {
        var id = UUID()
        var route = Route.local
        var draft = ""
        var lines: [Line] = []
    }
    var room = Room()
    var compose = UUID()
    var warning: String?
    var activeID: String?
    var running: Bool { activeID != nil }
    var sendError: String?
    var sent: [String] = []
    var saves = 0
    var stops = 0
    let voice = VoiceSession()
    private(set) var engine: VoiceEngine

    init(_ route: Route = .local) {
        UIApplication.shared.applicationState = .active
        _ = voice.onDevice // Create the lazy engine before the test inspects it.
        engine = VoiceEngine.latest!
        room.route = route
    }
    func saveSoon() { saves += 1 }
    func send(voiceText: String) {
        if let sendError { warning = sendError; return }
        sent.append(voiceText)
        activeID = "request-\(sent.count)"
    }
    func stop() {
        stops += 1
        // Synchronous didFinish mirrors Workspace.stop -> finish.
        reply("已停止生成", failed: true)
    }
    func reply(_ text: String, failed: Bool = false) {
        guard let id = activeID else { return }
        activeID = nil
        room.lines.append(Line(role: "assistant", text: text, failed: failed))
        voice.didFinish(id, in: self)
    }
    func startConversation() {
        voice.begin(.conversation, in: self)
        voice.listen(in: self)
    }
}

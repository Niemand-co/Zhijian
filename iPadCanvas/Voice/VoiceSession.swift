import SwiftUI
import FoundationModels

@MainActor @Observable final class VoiceSession {
    enum Mode { case idle, dictation, conversation }
    enum Phase { case ready, listening, finishing, reviewing, waiting, speaking, paused, failed }
    private(set) var mode = Mode.idle
    private(set) var phase = Phase.ready
    var transcript = ""
    private(set) var answer = ""
    private(set) var issue: String?
    private(set) var locale = "zh-CN"
    private var request: String?
    private var generation = UUID()
    private var roomID: UUID?
    @ObservationIgnored private lazy var engine = VoiceEngine()
    var recording: Bool { phase == .listening && engine.isListening }
    var onDevice: Bool { engine.usesOnDeviceRecognition(locale:locale) }
    var localAvailable: Bool { SystemLanguageModel.default.availability == .available }
    static let languages = [("zh-CN","普通话"), ("zh-HK","粤语"), ("en-US","English"), ("ja-JP","日本語")]
    static var language: String { UserDefaults.standard.string(forKey:"voiceLocale") ?? "zh-CN" }

    func begin(_ newMode:Mode, in work:Workspace) {
        guard mode == .idle, !work.running else { return }
        roomID = work.room.id
        locale = Self.language
        mode = newMode
        phase = .ready
        transcript = ""
        answer = ""
        issue = nil
        if newMode == .dictation { listen(in:work) }
    }

    func listen(in work:Workspace) {
        guard mode != .idle, roomID == work.room.id, !work.running else { return }
        generation = UUID()
        let key = generation
        engine.cancel()
        transcript = ""
        issue = nil
        phase = .listening
        engine.listen(locale:locale,autoFinish:mode == .conversation) { [weak self] partial in
            guard let self, generation == key else { return }
            transcript = partial
        } completion: { [weak self,weak work] result in
            guard let self, let work, generation == key, roomID == work.room.id else { return }
            switch result {
            case .failure(let error):
                let message = error.localizedDescription
                if mode == .dictation {
                    end(in:work,keepInput:true)
                    work.warning = message
                } else {
                    issue = message
                    phase = .failed
                }
            case .success(let raw):
                transcript = raw.trimmingCharacters(in:.whitespacesAndNewlines)
                if mode == .dictation {
                    end(in:work,keepInput:true)
                    work.compose = UUID()
                } else if transcript.isEmpty {
                    phase = .paused
                } else if work.room.route == .codex || work.room.route == .api {
                    phase = .reviewing
                } else {
                    send(in:work)
                }
            }
        }
    }

    func finishInput() {
        guard recording else { return }
        phase = .finishing
        engine.finishListening()
    }

    func send(in work:Workspace) {
        let text = transcript.trimmingCharacters(in:.whitespacesAndNewlines)
        guard mode == .conversation, !work.running, !text.isEmpty, roomID == work.room.id else { return }
        phase = .waiting
        answer = ""
        issue = nil
        work.send(voiceText:text)
        request = work.activeID
        if request == nil {
            issue = work.warning ?? "请检查工作站连接或切换对话模式。"
            work.warning = nil
            phase = .failed
        }
    }

    func didFinish(_ id:String, in work:Workspace) {
        guard id == request, mode == .conversation, roomID == work.room.id,
              let line = work.room.lines.last, line.role == "assistant" else { return }
        request = nil
        answer = line.text
        transcript = ""
        guard !line.failed else { issue = line.text; answer = ""; phase = .failed; return }
        let parts = answer.components(separatedBy:"\u{60}\u{60}\u{60}")
        let spoken = parts.enumerated().compactMap { index, part in
            index.isMultiple(of:2) ? part : "代码已保留在对话中。"
        }.joined(separator:" ").replacingOccurrences(of:#"\[\[canvas:[^\]]+\]\]"#,with:"图片已放在画布中。",options:.regularExpression)
        guard !spoken.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { phase = .paused; return }
        phase = .speaking
        let key = generation
        engine.speak(spoken,locale:locale) { [weak self, weak work] in
            guard let self, let work, generation == key, phase == .speaking else { return }
            if let error = engine.lastError { issue = error; phase = .failed; return }
            if UIApplication.shared.applicationState == .active { listen(in:work) }
            else { phase = .paused }
        }
    }

    func pause(in work:Workspace) {
        generation = UUID()
        engine.cancel()
        if let request, work.activeID == request {
            self.request = nil
            work.stop()
            transcript = ""
        }
        phase = .paused
    }

    func end(in work:Workspace, keepInput:Bool = false) {
        guard mode != .idle else { return }
        generation = UUID()
        engine.cancel()
        if keepInput, roomID == work.room.id, request == nil, !transcript.isEmpty {
            work.room.draft += (work.room.draft.isEmpty ? "" : " ") + transcript
            work.saveSoon()
        }
        request = nil
        roomID = nil
        mode = .idle
        phase = .ready
        transcript = ""
        issue = nil
        answer = ""
    }
}

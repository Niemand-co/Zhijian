import AVFoundation
import Observation
import Speech
import UIKit
import os

@MainActor
@Observable
final class VoiceEngine {
    private(set) var isListening = false
    private(set) var isSpeaking = false
    private(set) var lastError: String?

    @ObservationIgnored private var turn = UUID()
    @ObservationIgnored private var deadline: Task<Void, Never>?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var restoreSession: (() -> Void)?

    @ObservationIgnored private var recognizer: SFSpeechRecognizer?
    @ObservationIgnored private var recognition: SFSpeechRecognitionTask?
    @ObservationIgnored private var microphone: MicrophoneInput?
    @ObservationIgnored private var transcript = ""
    @ObservationIgnored private var onPartial: ((String) -> Void)?
    @ObservationIgnored private var onResult: ((Result<String, Error>) -> Void)?

    @ObservationIgnored private var synthesizer: AVSpeechSynthesizer?
    @ObservationIgnored private var speechDelegate: SpeechDelegate?
    @ObservationIgnored private var onSpoken: (() -> Void)?

    isolated deinit { cancel() }

    private func language(_ locale: String) -> String {
        let tag = locale.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "_", with: "-")
        return tag.isEmpty || tag == "zh" || tag == "zh-Hans" ? "zh-CN" : tag
    }

    func usesOnDeviceRecognition(locale: String) -> Bool {
        SFSpeechRecognizer(locale: Locale(identifier: language(locale)))?.supportsOnDeviceRecognition == true
    }

    func listen(
        locale: String,
        autoFinish: Bool,
        partial: @escaping (String) -> Void,
        completion: @escaping (Result<String, Error>) -> Void
    ) {
        cancel()
        lastError = nil
        isListening = true
        onPartial = partial
        onResult = completion
        let id = turn
        let language = language(locale)
        observeInterruptions()

        // A cancelled permission prompt must never start a later recording.
        Task { [weak self] in
            guard self?.turn == id else { return }
            let authorized = await Self.speechAuthorized()
            guard self?.turn == id else { return }
            guard authorized else {
                self?.complete(.failure(VoiceError.speechPermission))
                return
            }
            let granted = await AVAudioApplication.requestRecordPermission()
            guard let self, self.turn == id else { return }
            guard granted else {
                self.complete(.failure(VoiceError.microphonePermission))
                return
            }
            guard UIApplication.shared.applicationState != .background else {
                self.complete(.failure(VoiceError.interrupted))
                return
            }
            do {
                try self.startRecognition(language: language, autoFinish: autoFinish)
            } catch {
                self.complete(.failure(error))
            }
        }
    }

    private nonisolated static func speechAuthorized() async -> Bool {
        let status = SFSpeechRecognizer.authorizationStatus()
        guard status == .notDetermined else { return status == .authorized }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
    }

    private func startRecognition(language: String, autoFinish: Bool) throws {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language)),
              recognizer.isAvailable else { throw VoiceError.unavailable }
        self.recognizer = recognizer
        try activate(.record, mode: .measurement, options: .allowBluetoothHFP)
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.addsPunctuation = true
        request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        let input = MicrophoneInput()
        microphone = input
        let id = turn
        recognition = recognizer.recognitionTask(with: request) { @Sendable [weak self] result, error in
            let text = result?.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
            let final = result?.isFinal == true
            Task { @MainActor in
                guard let self, self.turn == id else { return }
                if let text, !text.isEmpty, text != self.transcript {
                    self.transcript = text
                    if autoFinish, self.microphone != nil {
                        self.after(.milliseconds(1600)) { $0.finishListening() }
                    }
                    self.onPartial?(text)
                    guard self.turn == id else { return }
                }
                if final {
                    self.returnTranscript()
                } else if let error {
                    // Only use partial text when the user or the pause detector already ended input.
                    if self.microphone == nil, !self.transcript.isEmpty {
                        self.returnTranscript()
                    } else {
                        self.complete(.failure(error))
                    }
                }
            }
        }
        try input.start(request)
        if autoFinish { after(.seconds(15)) { $0.finishListening() } }
    }

    /// Close the microphone immediately, then allow a short interval for the final transcription.
    func finishListening() {
        guard isListening else { return }
        guard recognition != nil else {
            complete(.failure(VoiceError.noSpeech))
            return
        }
        guard let input = microphone else { return }
        microphone = nil
        input.stop()
        deactivate()
        after(.seconds(3)) { $0.returnTranscript() }
    }

    private func returnTranscript() {
        complete(transcript.isEmpty ? .failure(VoiceError.noSpeech) : .success(transcript))
    }

    private func complete(_ result: Result<String, Error>) {
        let completion = onResult
        cancel()
        if case .failure(let error) = result { lastError = error.localizedDescription }
        completion?(result)
    }

    func speak(_ text: String, locale: String, completion: @escaping () -> Void) {
        cancel()
        lastError = nil
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { completion(); return }
        onSpoken = completion
        isSpeaking = true
        guard let voice = AVSpeechSynthesisVoice(language: language(locale)) else {
            completePlayback(VoiceError.noVoice)
            return
        }
        observeInterruptions()
        do {
            try activate(.playback, mode: .spokenAudio)
        } catch {
            completePlayback(error)
            return
        }
        let id = turn
        let delegate = SpeechDelegate { [weak self] event in
            guard let self, self.turn == id else { return }
            switch event {
            case .started: self.deadline?.cancel()
            case .finished: self.completePlayback(nil)
            case .cancelled: self.completePlayback(VoiceError.interrupted)
            }
        }
        let synth = AVSpeechSynthesizer()
        speechDelegate = delegate
        synthesizer = synth
        synth.delegate = delegate
        synth.usesApplicationAudioSession = true
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        after(.seconds(10)) { $0.completePlayback(VoiceError.noVoice) }
        synth.speak(utterance)
    }

    private func completePlayback(_ error: Error?) {
        let completion = onSpoken
        cancel()
        lastError = error?.localizedDescription
        completion?()
    }

    /// Explicit cancellation and replacement are silent, so a stale callback cannot reopen the mic.
    func cancel() {
        turn = UUID()
        deadline?.cancel()
        deadline = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        microphone?.stop()
        microphone = nil
        recognition?.cancel()
        recognition = nil
        recognizer = nil
        transcript = ""
        onPartial = nil
        onResult = nil
        synthesizer?.delegate = nil
        synthesizer?.stopSpeaking(at: .immediate)
        synthesizer = nil
        speechDelegate = nil
        onSpoken = nil
        isListening = false
        isSpeaking = false
        deactivate()
    }

    private func after(_ delay: Duration, action: @escaping @MainActor (VoiceEngine) -> Void) {
        deadline?.cancel()
        let id = turn
        deadline = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.turn == id else { return }
            action(self)
        }
    }

    private func activate(_ category: AVAudioSession.Category, mode: AVAudioSession.Mode,
                          options: AVAudioSession.CategoryOptions = []) throws {
        let session = AVAudioSession.sharedInstance()
        let previous = (session.category, session.mode, session.categoryOptions)
        try session.setCategory(category, mode: mode, options: options)
        restoreSession = {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            // A record-only category would otherwise silence subsequent app playback.
            try? session.setCategory(previous.0, mode: previous.1, options: previous.2)
        }
        try session.setActive(true)
    }

    private func deactivate() {
        restoreSession?()
        restoreSession = nil
    }

    private func observeInterruptions() {
        let id = turn
        let names = [UIApplication.didEnterBackgroundNotification, AVAudioSession.interruptionNotification,
                     AVAudioSession.mediaServicesWereLostNotification, AVAudioSession.mediaServicesWereResetNotification,
                     AVAudioSession.routeChangeNotification]
        observers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
                if name == AVAudioSession.interruptionNotification,
                   note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt != AVAudioSession.InterruptionType.began.rawValue { return }
                if name == AVAudioSession.routeChangeNotification,
                   note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt != AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { return }
                Task { @MainActor in
                    guard let self, self.turn == id else { return }
                    if self.isListening { self.complete(.failure(VoiceError.interrupted)) }
                    else if self.isSpeaking { self.completePlayback(VoiceError.interrupted) }
                }
            }
        }
    }
}

// The tap runs on an audio thread. Serialize the last buffer with endAudio(), without
// dispatching audio through the UI actor or keeping a recording on disk.
private nonisolated final class MicrophoneInput {
    private let engine = AVAudioEngine()
    private let sink = OSAllocatedUnfairLock<SFSpeechAudioBufferRecognitionRequest?>(uncheckedState: nil)
    private var installed = false

    func start(_ request: SFSpeechAudioBufferRecognitionRequest) throws {
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw VoiceError.noInput }
        sink.withLockUnchecked { $0 = request }
        if #available(iOS 27.0, *) {
            try node.installAudioTap(onBus: 0, bufferSize: 1024, format: format) { [sink] buffer, _ in
                sink.withLockUnchecked { $0?.append(AVAudioPCMBuffer(copying: buffer)) }
            }
        } else {
            node.installTap(onBus: 0, bufferSize: 1024, format: format) { [sink] buffer, _ in
                sink.withLockUnchecked { $0?.append(buffer) }
            }
        }
        installed = true
        engine.prepare()
        try engine.start()
    }

    func stop() {
        if installed {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            installed = false
        }
        let request = sink.withLockUnchecked { value in
            defer { value = nil }
            return value
        }
        request?.endAudio()
    }
}

private nonisolated final class SpeechDelegate: NSObject, AVSpeechSynthesizerDelegate {
    enum Event: Sendable { case started, finished, cancelled }
    private let event: @MainActor @Sendable (Event) -> Void
    init(_ event: @escaping @MainActor @Sendable (Event) -> Void) { self.event = event }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        Task { @MainActor [event] in event(.started) }
    }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [event] in event(.finished) }
    }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [event] in event(.cancelled) }
    }
}

private enum VoiceError: String, LocalizedError {
    case speechPermission = "请在“设置”中的“隐私与安全性”里允许纸间使用语音识别。"
    case microphonePermission = "请在“设置”中的“隐私与安全性”里允许纸间使用麦克风。"
    case unavailable = "当前语言的语音识别暂不可用，请检查网络或更换语言。"
    case noInput = "没有可用的麦克风，请检查音频设备。"
    case noSpeech = "没有听清，请再说一次。"
    case interrupted = "语音已中断，请重新开始。"
    case noVoice = "朗读无法启动，请在“设置”中检查此语言的系统语音。"

    var errorDescription: String? { rawValue }
}

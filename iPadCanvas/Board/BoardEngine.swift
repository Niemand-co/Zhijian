import SwiftUI
import WebKit

@MainActor @Observable final class BoardEngine {
    let id: UUID
    var ready = false
    var error: String?
    private(set) var saved = false
    @ObservationIgnored var capture: ((String, UIImage, String?, Bool) -> Void)?
    @ObservationIgnored var insert: (() -> Void)?
    @ObservationIgnored private var pending: [[String: Any]] = []
    @ObservationIgnored private var bridge: ScriptReceiver?
    @ObservationIgnored private var browser: WKWebView?
    @ObservationIgnored private var feedback: UICanvasFeedbackGenerator?
    @ObservationIgnored private var dark = false
    @ObservationIgnored private var timeout: Task<Void, Never>?
    @ObservationIgnored private var committed: Data?
    init(id: UUID) { self.id = id }

    func webView() -> WKWebView {
        if let browser { return browser }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let handler = ScriptReceiver(engine: self)
        bridge = handler
        config.userContentController.add(handler, name: "board")
        let web = WKWebView(frame: .zero, configuration: config)
        browser = web
        web.accessibilityIdentifier = "boardWeb"
        web.navigationDelegate = handler
        web.allowsLinkPreview = false
        web.scrollView.isScrollEnabled = false
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.scrollView.bounces = false
        web.isOpaque = false
        web.backgroundColor = .clear
        web.addInteraction(UIPencilInteraction(delegate: handler))
        feedback = UICanvasFeedbackGenerator(view: web)
        reload()
        return web
    }

    func reload() {
        guard let browser, let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "BoardWeb")
        else { error = "未找到随应用打包的画布资源。"; return }
        ready = false
        error = nil
        browser.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(18))
            guard !Task.isCancelled, let self, !ready else { return }
            error = "画布没有及时加载。可以重试，或先使用原生手写。"
        }
    }

    func setTheme(_ value: Bool) {
        dark = value
        if ready { send(["type":"theme", "dark":value]) }
    }
    func send(_ command: [String:Any]) {
        if !ready {
            if command["type"] as? String != "flush" { pending.append(command) }
            return
        }
        browser?.callAsyncJavaScript("window.board.receive(message); return true",
                                    arguments: ["message":command], in: nil, in: .page) { [weak self] result in
            if case .failure(let error) = result { self?.error = error.localizedDescription }
        }
    }
    func flush() { if ready { send(["type":"flush"]) } }
    func prepareBackup() async throws {
        guard ready, let browser else { throw AppIssue("请等待画布打开后再保存。") }
        let result: Any? = try await browser.callAsyncJavaScript(
            "return await window.board.archiveSnapshot()",arguments:[:],in:nil,contentWorld:.page)
        guard let json = result as? String, let data = json.data(using:.utf8),
              let snapshot = try JSONSerialization.jsonObject(with:data) as? [String:Any],
              snapshot["document"] != nil else { throw AppIssue("没有取得完整的画布。") }
        try data.write(to:Shelf.boardFile(id), options:[.atomic,.completeFileProtectionUntilFirstUserAuthentication])
        committed = data
        saved = true
    }
    func put(_ picture: Picture, replace: Bool = false) {
        guard let data = try? Data(contentsOf: Shelf.url(picture.id + ".image")) else { error = "找不到原图。"; return }
        send(["type":"image", "id":picture.id, "name":picture.label, "replace":replace,
              "dataURL":"data:image/png;base64," + data.base64EncodedString()])
    }
    func request(_ purpose: String) { send(["type":"capture", "purpose":purpose]) }

    fileprivate func received(_ msg: [String:Any]) {
        switch msg["type"] as? String {
        case "ready":
            timeout?.cancel()
            var snapshot: Any = NSNull()
            let file = Shelf.boardFile(id)
            if FileManager.default.fileExists(atPath: file.path) {
                do { snapshot = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) }
                catch { self.error = "无法读取已保存的画布，原文件已保留。"; return }
            }
            ready = true
            error = nil
            send(["type":"load","snapshot":snapshot])
            setTheme(dark)
            for cmd in pending { send(cmd) }
            pending.removeAll()
        case "snapshot":
            guard let snapshot = msg["snapshot"] as? [String:Any], snapshot["document"] != nil else { return }
            do {
                let data = try JSONSerialization.data(withJSONObject: snapshot)
                if committed != data {
                    try data.write(to: Shelf.boardFile(id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                    committed = data
                    saved = true
                }
            } catch { self.error = "画布保存失败。" + error.localizedDescription }
        case "capture":
            guard let purpose = msg["purpose"] as? String, let raw = msg["dataURL"] as? String,
                  let photo = UIImage.fromDataURL(raw) else { error = "没有读到有效的截图。"; return }
            let source = (msg["id"] as? String).flatMap { UUID(uuidString: $0)?.uuidString }
            capture?(purpose, photo, source, msg["selection"] as? Bool ?? false)
        case "insertPhoto": insert?()
        case "haptic":
            guard UserDefaults.standard.object(forKey: "feedback") as? Bool != false,
                  let x = msg["x"] as? Double, let y = msg["y"] as? Double else { return }
            let point = CGPoint(x:x,y:y)
            if msg["kind"] as? String == "alignment" { feedback?.alignmentOccurred(at: point) }
            else { feedback?.pathCompleted(at: point) }
        case "error": error = msg["message"] as? String ?? "画布操作失败。"
        default: break
        }
    }
}

private final class ScriptReceiver: NSObject, WKScriptMessageHandler, WKNavigationDelegate, UIPencilInteractionDelegate {
    weak var engine: BoardEngine?
    init(engine: BoardEngine) { self.engine = engine }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, message.frameInfo.request.url?.isFileURL == true,
              let msg = message.body as? [String:Any] else { return }
        engine?.received(msg)
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = action.request.url else { decisionHandler(.cancel); return }
        if url.isFileURL && url.lastPathComponent == "index.html" { decisionHandler(.allow); return }
        if action.navigationType == .linkActivated && ["http","https"].contains(url.scheme) { UIApplication.shared.open(url) }
        decisionHandler(.cancel)
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { engine?.reload() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { engine?.error = error.localizedDescription }
    }
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        perform(UIPencilInteraction.preferredTapAction)
    }
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        if squeeze.phase == .ended { perform(UIPencilInteraction.preferredSqueezeAction) }
    }
    private func perform(_ preferred: UIPencilPreferredAction) {
        let action: String
        switch preferred {
        case .switchEraser: action = "switchEraser"
        case .switchPrevious: action = "switchPrevious"
        case .showColorPalette, .showInkAttributes, .showContextualPalette: action = "palette"
        default: return
        }
        engine?.send(["type":"pencil","action":action])
    }
}

struct EmbeddedBoard: UIViewRepresentable {
    let engine: BoardEngine
    @Environment(\.colorScheme) private var colorScheme
    func makeUIView(context: Context) -> WKWebView { engine.webView() }
    func updateUIView(_ view: WKWebView, context: Context) {
        if context.coordinator.last != colorScheme {
            context.coordinator.last = colorScheme
            engine.setTheme(colorScheme == .dark)
        }
    }
    class Coordinator { var last: ColorScheme? }
    func makeCoordinator() -> Coordinator { Coordinator() }
}

#if !targetEnvironment(simulator)
#error("Only build CallbackProbe for an isolated simulator.")
#endif
import UIKit
import AuthenticationServices
import Network

@main final class Probe: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: nil, sessionRole: session.role)
        config.delegateClass = Scene.self
        return config
    }
}

final class Scene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = Page()
        self.window = window
        window.makeKeyAndVisible()
    }
}

final class Page: UIViewController, ASWebAuthenticationPresentationContextProviding {
    let status = UILabel()
    var history = ""
    var listener: NWListener?
    var session: ASWebAuthenticationSession?
    var state: String?
    var redirected = false
    var stopped = false
    var connections: [NWConnection] = []
    var deadline: Timer?

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        view.window!
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard history.isEmpty else { return }
        view.backgroundColor = .systemBackground
        status.frame = view.bounds.insetBy(dx: 40, dy: 40)
        status.numberOfLines = 0
        view.addSubview(status)
        log("Started")
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        do {
            let server = try NWListener(using: parameters)
            listener = server
            server.stateUpdateHandler = { [weak self] event in
                if case .ready = event { DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self?.open() } }
                if case .failed(let error) = event { self?.stop("Listener failed: \(error)") }
                if case .cancelled = event { self?.log("Listener stopped") }
            }
            server.newConnectionHandler = { [weak self] client in
                guard let self else { client.cancel(); return }
                self.connections.append(client)
                client.start(queue: .main)
                self.receive(client, Data())
            }
            server.start(queue: .main)
            deadline = Timer.scheduledTimer(withTimeInterval: 25, repeats: false) { [weak self] _ in
                Task { @MainActor in self?.stop("Timeout") }
            }
        } catch { stop("Setup failed: \(error)") }
    }

    func open() {
        guard let port = listener?.port, !stopped else { return }
        state = UUID().uuidString
        log("Ready on 127.0.0.1:\(port)")
        let url = URL(string: "http://127.0.0.1:\(port)/mock")!
        // Never intercept HTTP as a custom scheme. The HTTP request itself must reach our listener.
        let browser = ASWebAuthenticationSession(url: url, callback: .customScheme("unused-probe")) { [weak self] _, error in
            DispatchQueue.main.async {
                if self?.stopped == true { self?.log("Browser closed: \(error?.localizedDescription ?? "done")") }
                else { self?.stop("Browser exited early: \((error as NSError?)?.code ?? -1)") }
            }
        }
        browser.presentationContextProvider = self
        browser.prefersEphemeralWebBrowserSession = true
        session = browser
        log("active=\(UIApplication.shared.applicationState == .active), canStart=\(browser.canStart)")
        if browser.start() { log("ASWebAuthenticationSession started") }
        else { stop("Browser launch failed") }
    }

    func receive(_ client: NWConnection, _ data: Data) {
        client.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] bytes, _, done, error in
            guard let self, let bytes, error == nil, !self.stopped else { client.cancel(); return }
            let all = data + bytes
            guard all.count <= 8192 else { client.cancel(); return }
            let request = String(decoding: all, as: UTF8.self)
            if request.contains("\r\n\r\n") { self.reply(client, request) }
            else if !done { self.receive(client, all) }
            else { client.cancel() }
        }
    }

    func reply(_ client: NWConnection, _ request: String) {
        let lines = request.components(separatedBy: "\r\n")
        let fields = lines[0].split(separator: " ")
        guard let port = listener?.port, let value = state,
              fields.count == 3, fields[0] == "GET",
              lines.contains(where: { $0.lowercased() == "host: 127.0.0.1:\(port)" }) else {
            client.cancel()
            return
        }
        let target = String(fields[1])
        let callback = "/auth/callback?state=\(value)"
        var result = "404 Not Found"
        var accepted = false
        if target == "/mock", !redirected {
            redirected = true
            log("GET /mock -> 302")
            result = "302 Found\r\nLocation: http://127.0.0.1:\(port)\(callback)"
        } else if target == callback, redirected {
            state = nil
            accepted = true
            log("GET /auth/callback -> state validated and consumed")
            result = "200 OK"
        } else if target.hasPrefix("/auth/callback") { log("Rejected unexpected state") }
        let reply = "HTTP/1.1 \(result)\r\nCache-Control: no-store\r\nConnection: close\r\nContent-Length: 0\r\n\r\n"
        client.send(content: Data(reply.utf8), completion: .contentProcessed { [weak self, accepted] error in
            client.cancel()
            if accepted { self?.stop(error == nil ? "PASS" : "Reply failed") }
        })
    }

    func stop(_ message: String) {
        guard !stopped else { return }
        stopped = true
        deadline?.invalidate()
        state = nil
        listener?.cancel()
        connections.forEach { $0.cancel() }
        connections.removeAll()
        session?.cancel()
        session = nil
        log(message)
    }

    func log(_ line: String) {
        history += line + "\n"
        status.text = history
        try? history.write(to: FileManager.default.temporaryDirectory.appending(path: "probe.log"),
                           atomically: true, encoding: .utf8)
    }
}

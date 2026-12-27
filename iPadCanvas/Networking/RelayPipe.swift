import Foundation
import Network

/// One end-to-end TLS connection, carried as opaque binary messages. The
/// caller must still verify the desktop certificate on its inner WSS task.
final class RelayPipe: @unchecked Sendable {
    let port: Int
    private let driver: RelayDriver

    static func open(url: URL, admission: String) async throws -> RelayPipe {
        try Task.checkCancellation()
        let driver = try RelayDriver(url: url, admission: admission)
        return try await withTaskCancellationHandler {
            let port = try await driver.start()
            try Task.checkCancellation()
            return RelayPipe(port: port, driver: driver)
        } onCancel: {
            driver.close()
        }
    }

    private init(port: Int, driver: RelayDriver) {
        self.port = port
        self.driver = driver
    }

    func close() { driver.close() }
    deinit { close() }
}

/// All mutable state, including completion of the startup continuation, is
/// confined to queue. The two pumps allow only one pending write per direction.
private final class RelayDriver: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "Zhijian.relay")
    private let listener: NWListener
    private let request: URLRequest
    private var session: URLSession?
    private var socket: URLSessionWebSocketTask?
    private var peer: NWConnection?
    private var startup: CheckedContinuation<Int, Error>?
    private var stopped = false
    private var awaitingPong = false
    private static let maxMessage = 64 * 1024

    init(url: URL, admission: String) throws {
        var secure = url.scheme?.lowercased() == "wss"
        #if ZH_RELAY_TEST && os(macOS)
        secure = secure || (url.scheme == "ws" && url.host == "127.0.0.1")
        #endif
        guard secure, url.host?.isEmpty == false, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil,
              (24...128).contains(admission.utf8.count),
              admission.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0)
                  || (48...57).contains($0) || $0 == 45 || $0 == 95 }) else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url, timeoutInterval: 18)
        request.setValue("Bearer " + admission, forHTTPHeaderField: "Authorization")
        self.request = request
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        parameters.requiredInterfaceType = .loopback
        parameters.acceptLocalOnly = true
        listener = try NWListener(using: parameters)
        super.init()
    }

    func start() async throws -> Int {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                guard !self.stopped else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                self.startup = continuation
                let config = URLSessionConfiguration.ephemeral
                config.urlCredentialStorage = nil
                config.httpCookieStorage = nil
                config.httpShouldSetCookies = false
                config.urlCache = nil
                config.waitsForConnectivity = false
                let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
                self.session = session
                let socket = session.webSocketTask(with: self.request)
                socket.maximumMessageSize = Self.maxMessage
                self.socket = socket
                socket.resume()
                self.queue.asyncAfter(deadline: .now() + 18) { [weak self] in
                    if self?.startup != nil { self?.stop(URLError(.timedOut)) }
                }
            }
        }
    }

    func close() { queue.async { self.stop(CancellationError()) } }

    private func stop(_ error: Error = URLError(.cannotConnectToHost)) {
        guard !stopped else { return }
        stopped = true
        listener.cancel()
        peer?.forceCancel()
        peer = nil
        socket?.cancel()
        socket = nil
        session?.invalidateAndCancel()
        session = nil
        startup?.resume(throwing: error)
        startup = nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
        queue.async { self.stop() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        queue.async { self.stop() }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        queue.async { self.stop() }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask,
                    didOpenWithProtocol protocol: String?) {
        queue.async { [self] in
            guard !self.stopped, webSocketTask.currentRequest?.url == self.request.url else {
                self.stop()
                return
            }
            self.listener.stateUpdateHandler = { [weak self] state in
                guard let self, !self.stopped, self.startup != nil else { return }
                switch state {
                case .ready:
                    guard let port = self.listener.port else { self.stop(); return }
                    self.startup?.resume(returning: Int(port.rawValue))
                    self.startup = nil
                    self.queue.asyncAfter(deadline: .now() + 10) { [weak self] in
                        if self?.peer == nil { self?.stop() }
                    }
                case .failed, .cancelled: self.stop()
                default: break
                }
            }
            self.listener.newConnectionHandler = { [weak self] connection in
                guard let self, !self.stopped, self.peer == nil, self.startup == nil,
                      case .hostPort(.ipv4(let address), _) = connection.endpoint,
                      address == .loopback else { connection.cancel(); return }
                self.peer = connection
                self.listener.cancel()
                connection.stateUpdateHandler = { [weak self] state in
                    switch state {
                    case .failed, .cancelled: self?.stop()
                    default: break
                    }
                }
                connection.start(queue: self.queue)
                self.fromDesktop()
                self.toDesktop()
                self.keepAlive()
            }
            self.listener.start(queue: self.queue)
        }
    }

    private func toDesktop() {
        peer?.receive(minimumIncompleteLength: 1, maximumLength: 32 * 1024) { [weak self] data, _, eof, error in
            guard let self, !self.stopped else { return }
            guard error == nil, let data, !data.isEmpty else { self.stop(); return }
            self.socket?.send(.data(data)) { [weak self] error in
                guard let self else { return }
                self.queue.async {
                    if error != nil || eof { self.stop() } else { self.toDesktop() }
                }
            }
        }
    }

    private func fromDesktop() {
        socket?.receive { [weak self] result in
            guard let self else { return }
            self.queue.async { [self] in
                guard !self.stopped else { return }
                guard case .success(.data(let data)) = result, !data.isEmpty,
                      data.count <= Self.maxMessage else { self.stop(); return }
                self.peer?.send(content: data, completion: .contentProcessed { [weak self] error in
                    if error != nil { self?.stop() } else { self?.fromDesktop() }
                })
            }
        }
    }

    private func keepAlive() {
        queue.asyncAfter(deadline: .now() + 25) { [weak self] in
            guard let self, !self.stopped else { return }
            guard !self.awaitingPong else { self.stop(); return }
            self.awaitingPong = true
            self.socket?.sendPing { [weak self] error in
                guard let self else { return }
                self.queue.async {
                    if error != nil { self.stop() } else { self.awaitingPong = false }
                }
            }
            self.keepAlive()
        }
    }
}

import Foundation
#if os(iOS)
import AuthenticationServices
#endif

/// Identity-only plumbing. This is deliberately separate from Codex pairing.
/// An OAuth/OIDC client still owns PKCE, code redemption and ID token verification.
struct ChatGPTRegistration {
    let clientID: String
    let callback: URL
    let host: String
    static let path = "/oauth/callback"
    init?(clientID: String, redirect: String) {
        guard !clientID.isEmpty, !clientID.hasPrefix("$("),
              !clientID.contains(where: { $0.isWhitespace || $0.isNewline }),
              let parts = URLComponents(string:redirect), let hostname = parts.host,
              let url = parts.url, hostname.contains("."), hostname == hostname.lowercased(),
              hostname.split(separator:".",omittingEmptySubsequences:false).allSatisfy({
                  !$0.isEmpty && $0.count < 64 && $0.first != "-" && $0.last != "-" &&
                  $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
              }), redirect == "https://" + hostname + Self.path else { return nil }
        self.clientID = clientID
        callback = url
        host = hostname
    }
    static var current: ChatGPTRegistration? {
        let info = Bundle.main.infoDictionary
        return Self(clientID:info?["ChatGPTClientID"] as? String ?? "",
                    redirect:info?["ChatGPTRedirectURL"] as? String ?? "")
    }
    #if os(iOS)
    @available(iOS 17.4, *)
    var browserCallback: ASWebAuthenticationSession.Callback {
        .https(host:host, path:Self.path)
    }
    #endif
}

/// One instance per browser transaction. A code alone is never a signed-in user.
@MainActor final class ChatGPTCallback {
    enum Rejection: Error, Equatable { case invalid, expired, cancelled, denied, consumed }
    private let registered: ChatGPTRegistration
    private let expectedState: String
    private let started = ContinuousClock.now
    private var consumed = false
    init(registration:ChatGPTRegistration,state:String) {
        registered = registration
        expectedState = state
    }
    func cancel() { consumed = true }
    func consume(_ incoming: URL, now: ContinuousClock.Instant = .now) throws -> String {
        guard !consumed else { throw Rejection.consumed }
        consumed = true
        guard started.duration(to:now) < .seconds(600) else { throw Rejection.expired }
        guard !expectedState.isEmpty, var parts = URLComponents(url:incoming,resolvingAgainstBaseURL:false),
              let items = parts.queryItems else { throw Rejection.invalid }
        parts.query = nil
        guard parts.string == registered.callback.absoluteString else { throw Rejection.invalid }
        let states = items.filter { $0.name == "state" }
        let errors = items.filter { $0.name == "error" }
        let codes = items.filter { $0.name == "code" }
        guard states.count == 1, states.first?.value == expectedState,
              errors.count + codes.count == 1 else { throw Rejection.invalid }
        if let error = errors.first {
            throw error.value == "access_denied" ? Rejection.cancelled : Rejection.denied
        }
        guard let code = codes.first?.value, !code.isEmpty, code.utf8.count <= 8192,
              code.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Rejection.invalid }
        return code
    }
}

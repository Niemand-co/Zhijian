import Foundation

@main struct CallbackTests {
    @MainActor static func main() throws {
        let link = "https://auth.fixture.example/oauth/callback"
        let valid = link + "?state=random-test&code=test-code"
        let reg = ChatGPTRegistration(clientID:"fixture",redirect:link)!
        func attempt() -> ChatGPTCallback { ChatGPTCallback(registration:reg,state:"random-test") }
        func rejects(_ why:ChatGPTCallback.Rejection,_ action:() throws -> String) {
            do { _ = try action(); fatalError("unexpected callback acceptance") }
            catch { precondition(error as? ChatGPTCallback.Rejection == why) }
        }
        precondition(ChatGPTRegistration(clientID:"",redirect:link)==nil)
        let first = attempt()
        let result = try first.consume(URL(string:valid)!)
        precondition(result == "test-code")
        rejects(.consumed) { try first.consume(URL(string:valid)!) }
        let stopped = attempt();stopped.cancel()
        rejects(.consumed) { try stopped.consume(URL(string:valid)!) }
        rejects(.expired) { try attempt().consume(URL(string:valid)!,now:.now.advanced(by:.seconds(601))) }
        rejects(.cancelled) { try attempt().consume(URL(string:link+"?state=random-test&error=access_denied")!) }
        rejects(.denied) { try attempt().consume(URL(string:link+"?state=random-test&error=server_error")!) }
        for bad in [valid+"&code=second",valid+"&state=random-test",valid+"&error=access_denied",
                    valid+"#fragment",link+"?code=test-code",link+"?state=wrong&code=test-code",
                    link+"?state=random-test&code=",valid.replacingOccurrences(of:"https:",with:"http:"),
                    valid.replacingOccurrences(of:".example/",with:".example.evil/"),
                    valid.replacingOccurrences(of:"/oauth/",with:"/misdirect/"),
                    valid.replacingOccurrences(of:".example/",with:".example:443/")] {
            rejects(.invalid) { try attempt().consume(URL(string:bad)!) }
        }
        print("PASS callback URL, single-use state, cancellation, expiry, duplicate and malformed responses")
    }
}

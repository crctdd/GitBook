import XCTest

@testable import GitBook

@MainActor
private final class BrowserFixture: LoginWindow {
    var callback: (@MainActor (URL?) -> Void)?
    var target: URL?
    func present(url: URL, completion: @escaping @MainActor (URL?) -> Void) throws {
        target = url
        callback = completion
    }
    func close() { callback = nil }
}

final class WebLoginTests: XCTestCase {
    func testUnconfiguredClientCannotStartLogin() {
        XCTAssertThrowsError(try GitHubOAuth(clientSecret: "fixture", clientID: "").webSession())
        #if targetEnvironment(simulator)
            XCTAssertNil(GitHubOAuth.live.clientSecret)
        #endif
    }

    func testPKCEVectorAndTamperedRedirects() throws {
        XCTAssertEqual(
            GitHubOAuth.WebSession.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
            "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let app = GitHubOAuth(clientSecret: "fixture", clientID: "local")
        let auth = try app.webSession()
        let other = try app.webSession()
        XCTAssertNotEqual(auth.state, other.state)
        XCTAssertNotEqual(auth.verifier, other.verifier)
        XCTAssertEqual(auth.verifier.count, 43)
        XCTAssertEqual(auth.url.host, "github.com")
        XCTAssertFalse(auth.url.absoluteString.contains(auth.verifier))
        XCTAssertFalse(auth.url.absoluteString.contains("fixture"))
        let state = auth.state
        let url = GitHubOAuth.callback
        let valid = "?state=\(state)&code=ok"
        XCTAssertEqual(try auth.validate(URL(string: url + valid)!), "ok")
        for bad in [
            url + "?code=x", url + "?state=other&code=x", url + valid + "&code=other",
            url + valid + "&state=other", url + valid + "#extra", url + "/extra" + valid,
            url + "?state=\(state)&error=access_denied",
            "app.starleaf.explore://attacker/callback" + valid, "https://oauth/callback" + valid,
        ] {
            XCTAssertThrowsError(try auth.validate(URL(string: bad)!))
        }
        XCTAssertThrowsError(try GitHubOAuth(clientID: "no-secret").webSession())
    }

    func testExchangeAndRotation() async throws {
        let auth = try GitHubOAuth.WebSession(clientID: "local")
        let flow = GitHubOAuth(
            clientSecret: "fixture", clientID: "local",
            send: { req in
                let args = try JSONDecoder().decode([String: String].self, from: XCTUnwrap(req.httpBody))
                XCTAssertEqual(req.url?.absoluteString, "https://github.com/login/oauth/access_token")
                XCTAssertEqual(req.httpMethod, "POST")
                XCTAssertEqual(args["client_secret"], "fixture")
                XCTAssertEqual(args["client_id"], "local")
                if args["grant_type"] == "refresh_token" {
                    XCTAssertEqual(args["refresh_token"], "token2")
                    XCTAssertNil(args["code"])
                } else {
                    XCTAssertEqual(args["code"], "abc")
                    XCTAssertEqual(args["code_verifier"], auth.verifier)
                    XCTAssertEqual(args["redirect_uri"], GitHubOAuth.callback)
                }
                return Data(#"{"access_token":"one","refresh_token":"token2","expires_in":27000}"#.utf8)
            })
        let first = try await flow.exchange(
            URL(string: GitHubOAuth.callback + "?state=" + auth.state + "&code=abc")!, session: auth)
        XCTAssertEqual(first.webGrant, true)
        let rotated = try await flow.refresh(try XCTUnwrap(first.refreshToken), web: first.webGrant == true)
        XCTAssertEqual(rotated.webGrant, true)
        XCTAssertEqual(rotated.accessToken, "one")
    }

    @MainActor func testLoginCallbackOnlyOnceAndIgnoreLateCallback() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = Library(file: file)
        let window = BrowserFixture()
        let flow = GitHubOAuth(
            clientSecret: "fixture", clientID: "local", send: { _ in Data(#"{"access_token":"one"}"#.utf8) })
        let login = GitHubSignIn(oauth: flow, window: window, verify: { _ in Account(login: "verified") })
        login.startWeb(in: store)
        let stale = window.callback
        login.cancel()
        login.startWeb(in: store)
        stale?(nil)
        XCTAssertEqual(login.phase, .web)
        let args = URLComponents(url: try XCTUnwrap(window.target), resolvingAgainstBaseURL: false)?.queryItems
        let state = try XCTUnwrap(args?.first { $0.name == "state" }?.value)
        let done = window.callback
        done?(URL(string: GitHubOAuth.callback + "?state=" + state + "&code=ok"))
        done?(nil)
        for _ in 0..<200 where login.phase != .connected { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(login.phase, .connected)
        XCTAssertEqual(store.data.account?.login, "verified")
    }
}

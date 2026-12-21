import XCTest

@testable import GitBook

@MainActor
private final class TestWindow: LoginWindow {
    private(set) var visible = false
    private(set) var presentations = 0
    private var onClose: (@MainActor (URL?) -> Void)?
    func present(url: URL, completion: @escaping @MainActor (URL?) -> Void) throws {
        XCTAssertEqual(url.absoluteString, "https://github.com/login/device")
        visible = true
        presentations += 1
        onClose = completion
    }
    func close() {
        visible = false
        onClose = nil
    }
    func closeByUser() {
        visible = false
        onClose?(nil)
    }
}

private actor SignInServer {
    var pollingErrors: Int
    var userErrors: Int
    var allowed = false
    var denied = false
    private(set) var codes = 0
    private(set) var polls = 0
    private(set) var checks = 0
    init(pollingErrors: Int = 0, userErrors: Int = 0) {
        self.pollingErrors = pollingErrors
        self.userErrors = userErrors
    }
    func approve() { allowed = true }
    func deny() { denied = true }
    func result(for request: URLRequest) throws -> Data {
        if request.url?.path == "/login/device/code" {
            codes += 1
            return Data(
                #"{"user_code":"ABCD-1234","device_code":"private","verification_uri":"https://github.com/login/device","expires_in":120,"interval":5}"#
                    .utf8)
        }
        polls += 1
        if pollingErrors > 0 {
            pollingErrors -= 1
            throw URLError(.networkConnectionLost)
        }
        if denied { return Data(#"{"error":"access_denied"}"#.utf8) }
        if allowed { return Data(#"{"access_token":"test-grant","expires_in":28800}"#.utf8) }
        return Data(#"{"error":"authorization_pending"}"#.utf8)
    }
    func user(_ value: GitHubCredential) throws -> Account {
        XCTAssertEqual(value.accessToken, "test-grant")
        checks += 1
        if userErrors > 0 {
            userErrors -= 1
            throw URLError(.timedOut)
        }
        return Account(login: "sample")
    }
    nonisolated var oauth: GitHubOAuth {
        GitHubOAuth(
            clientID: "fixture", send: { try await self.result(for: $0) },
            wait: { _ in try await Task.sleep(nanoseconds: 40_000_000) })
    }
}

@MainActor
final class SignInTests: XCTestCase {
    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let end = Date().addingTimeInterval(4)
        while !condition(), Date() < end { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), file: file, line: line)
    }
    private func setup(_ server: SignInServer) -> (GitHubSignIn, TestWindow, Library) {
        let window = TestWindow()
        let login = GitHubSignIn(oauth: server.oauth, window: window, verify: { try await server.user($0) })
        let library = Library(file: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json"))
        login.start(in: library)
        return (login, window, library)
    }

    func testShowsCodeBeforeCopyOpensOnlyOnTapAndClosesAfterTransientFailure() async throws {
        let server = SignInServer(pollingErrors: 1, userErrors: 1)
        let (login, window, library) = setup(server)
        try await waitUntil { login.phase == .code }
        XCTAssertEqual(login.challenge?.userCode, "ABCD-1234")
        XCTAssertFalse(login.copied)
        XCTAssertEqual(window.presentations, 0)
        login.copyCode(andOpen: false) { value, expiration in
            XCTAssertEqual(value, "ABCD-1234")
            XCTAssertGreaterThan(expiration, Date())
        }
        XCTAssertTrue(login.copied)
        XCTAssertFalse(window.visible)
        login.copyCode(andOpen: true) { _, _ in }
        XCTAssertTrue(window.visible)
        try await waitUntil { login.offline }
        XCTAssertEqual(login.challenge?.userCode, "ABCD-1234")
        XCTAssertTrue(window.visible)
        await server.approve()
        try await waitUntil { login.phase == .connected }
        XCTAssertFalse(window.visible)
        XCTAssertNil(login.challenge)
        XCTAssertEqual(library.data.account?.login, "sample")
        let issued = await server.codes
        let checks = await server.checks
        XCTAssertEqual(issued, 1)
        XCTAssertEqual(checks, 2)
    }

    func testReynardOpensOnlyVerificationURLAndResumesSameChallenge() async throws {
        let server = SignInServer()
        let (login, window, library) = setup(server)
        try await waitUntil { login.phase == .code }
        var copiedCode: String?
        var destination: URL?
        login.openInReynard { code, expiration in
            copiedCode = code
            XCTAssertEqual(expiration, login.challenge?.expiration)
        } open: { url, completion in
            XCTAssertEqual(copiedCode, "ABCD-1234")
            destination = url
            completion(true)
        }
        let url = try XCTUnwrap(destination)
        let link = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(link.scheme, "reynard")
        XCTAssertEqual(link.host, "open")
        XCTAssertEqual(link.queryItems, [URLQueryItem(name: "url", value: "https://github.com/login/device")])
        XCTAssertNil(link.fragment)
        XCTAssertEqual(window.presentations, 0)
        XCTAssertEqual(login.phase, .code)
        login.inBackground = true
        await server.approve()
        try await Task.sleep(nanoseconds: 130_000_000)
        XCTAssertEqual(login.phase, .code)
        login.inBackground = false
        try await waitUntil { login.phase == .connected }
        XCTAssertEqual(library.data.account?.login, "sample")
        let issued = await server.codes
        XCTAssertEqual(issued, 1)
    }

    func testUnavailableReynardKeepsCodeForRetryAndIgnoresLateCompletion() async throws {
        let server = SignInServer()
        let (login, window, _) = setup(server)
        try await waitUntil { login.phase == .code }
        var completion: (@MainActor @Sendable (Bool) -> Void)?
        login.openInReynard(write: { _, _ in }) { _, result in completion = result }
        completion?(false)
        XCTAssertTrue(login.message?.contains("github.com/login/device") == true)
        XCTAssertEqual(login.challenge?.userCode, "ABCD-1234")
        XCTAssertTrue(login.copied)
        login.openInReynard(write: { code, _ in XCTAssertEqual(code, "ABCD-1234") }) { _, result in
            completion = result
        }
        XCTAssertEqual(window.presentations, 0)
        XCTAssertNil(login.message)
        login.cancel()
        completion?(false)
        XCTAssertNil(login.message)
        XCTAssertFalse(window.visible)
        login.openInReynard(write: { _, _ in XCTFail("取消后仍复制了授权码") }) { _, _ in
            XCTFail("取消后仍尝试打开浏览器")
        }
    }

    func testRetryAccountReadReusesGrantWithoutPollingAgain() async throws {
        let server = SignInServer(userErrors: 3)
        let (login, window, library) = setup(server)
        try await waitUntil { login.phase == .code }
        login.copyCode(andOpen: true) { _, _ in }
        await server.approve()
        try await waitUntil { login.phase == .retryVerification }
        XCTAssertFalse(window.visible)
        XCTAssertNil(library.data.account)
        XCTAssertNotNil(login.message)
        let count = await server.polls
        login.retryVerification(in: library)
        try await waitUntil { login.phase == .connected }
        let after = await server.polls
        let issued = await server.codes
        XCTAssertEqual(after, count)
        XCTAssertEqual(issued, 1)
        XCTAssertEqual(library.data.account?.login, "sample")
    }

    func testBackgroundAndManualWindowCloseDoNotEndAuthorization() async throws {
        let server = SignInServer()
        let (login, window, library) = setup(server)
        login.inBackground = true
        try await waitUntil { login.phase == .code }
        login.copyCode(andOpen: true) { _, _ in }
        window.closeByUser()
        await server.approve()
        try await Task.sleep(nanoseconds: 130_000_000)
        let polls = await server.polls
        XCTAssertEqual(polls, 0)
        XCTAssertEqual(login.phase, .code)
        login.inBackground = false
        try await waitUntil { login.phase == .connected }
        XCTAssertEqual(library.data.account?.login, "sample")
    }

    func testExplicitCancelAndDenialCannotConnect() async throws {
        for cancel in [true, false] {
            let server = SignInServer()
            let (login, window, library) = setup(server)
            try await waitUntil { login.phase == .code }
            login.copyCode(andOpen: true) { _, _ in }
            if cancel {
                login.cancel()
                await server.approve()
                try await Task.sleep(nanoseconds: 90_000_000)
                XCTAssertNil(login.message)
            } else {
                await server.deny()
                try await waitUntil { login.phase == .idle }
                XCTAssertNotNil(login.message)
            }
            XCTAssertNil(library.data.account)
            XCTAssertFalse(window.visible)
            XCTAssertNil(login.challenge)
        }
    }
}

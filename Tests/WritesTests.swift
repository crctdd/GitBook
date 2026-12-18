import XCTest

@testable import GitBook

#if DEBUG
    final class StubTransport: URLProtocol, @unchecked Sendable {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            guard let url = request.url else { return }
            var status = 400
            var response = ""
            let auth = request.value(forHTTPHeaderField: "Authorization")
            if url.host == "api.github.com", auth == "Bearer local-test-value" {
                switch (request.httpMethod ?? "", url.path) {
                case ("GET", "/user"):
                    status = 200
                    response = #"{"login":"fixture"}"#
                case ("GET", "/user/following"):
                    let args = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                    guard args.contains(.init(name: "per_page", value: "100")) else { break }
                    let logins: [String]
                    if args.contains(.init(name: "page", value: "1")) {
                        logins = (1...100).map { "user\($0)" }
                    } else if args.contains(.init(name: "page", value: "2")) {
                        logins = ["USER100", "final"]
                    } else {
                        break
                    }
                    status = 200
                    response = String(
                        decoding: try! JSONEncoder().encode(logins.map { Account(login: $0) }), as: UTF8.self)
                case ("GET", "/user/starred/a/b"): status = 404
                case ("PUT", "/user/starred/a/b"), ("DELETE", "/user/starred/a/b"): status = 204
                case ("POST", "/repos/a/b/issues/17/comments"):
                    status = 201
                    response =
                        #"{"id":42,"body":"test reply","created_at":"2026-12-01T00:00:00Z","html_url":"https://github.com/a/b/issues/17#issuecomment-42"}"#
                default: status = 403
                }
            }
            let http = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            if !response.isEmpty { client?.urlProtocol(self, didLoad: Data(response.utf8)) }
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    final class WritesTests: XCTestCase {
        private func api(token: String? = "local-test-value") -> GitHub {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [StubTransport.self]
            return GitHub(testSession: URLSession(configuration: config), testToken: token)
        }

        func testStarLifecycle() async throws {
            let repo = Project(full_name: "a/b")
            let mock = api()
            let before = try await mock.star(repo)
            let starred = try await mock.star(repo, change: true)
            let removed = try await mock.star(repo, change: false)
            XCTAssertFalse(before)
            XCTAssertTrue(starred)
            XCTAssertFalse(removed)
        }
        func testGuardAndForbiddenResponse() async throws {
            let repo = Project(full_name: "a/no-permission")
            for mock in [api(token: nil), api()] {
                do {
                    _ = try await mock.star(repo, change: true)
                    XCTFail("Failed write should not be marked as successful.")
                } catch { XCTAssertTrue(error is ServiceError) }
            }
        }
        func testIssueTarget() async throws {
            let issue = Issue(
                number: 17, comments: 0, title: "test", user: nil, body: nil,
                html_url: URL(string: "https://github.com/a/b/issues/17")!, pull_request: nil, locked: false)
            let reply = try await api().reply("test reply", to: issue, in: Project(full_name: "a/b"))
            XCTAssertEqual(reply.id, 42)
            XCTAssertEqual(reply.body, "test reply")
        }
    }
#endif

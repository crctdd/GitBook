import XCTest

@testable import GitBook

#if DEBUG
    private actor DeviceServer {
        private var replies: [String]
        private(set) var waits: [Int] = []
        private(set) var requests: [URLRequest] = []
        init(_ replies: [String]) { self.replies = replies }
        func pause(_ interval: Int) { waits.append(interval) }
        func respond(_ request: URLRequest) throws -> Data {
            requests.append(request)
            guard !replies.isEmpty else { throw URLError(.badServerResponse) }
            return Data(replies.removeFirst().utf8)
        }
        nonisolated var client: GitHubOAuth {
            GitHubOAuth(clientID: "public-id", send: { try await self.respond($0) }, wait: { await self.pause($0) })
        }
    }

    final class OAuthTests: XCTestCase {
        private static let challenge =
            #"{"user_code":"TEST-0001","device_code":"private-code","verification_uri":"https://github.com/login/device","expires_in":900,"interval":7}"#
        private static let response =
            #"{"access_token":"local-test-value","refresh_token":"fresh","expires_in":28800}"#

        func testDeviceFlowRespectsIntervalAndOnlyUsesOfficialEndpoints() async throws {
            let server = DeviceServer([
                Self.challenge, #"{"error":"authorization_pending"}"#, #"{"error":"slow_down"}"#, Self.response,
            ])
            let flow = server.client
            let code = try await flow.begin()
            XCTAssertEqual(code.userCode, "TEST-0001")
            let credential = try await flow.authorize(code)
            XCTAssertEqual(credential.accessToken, "local-test-value")
            XCTAssertEqual(credential.refreshToken, "fresh")
            XCTAssertNotNil(credential.expiration)
            let waits = await server.waits
            XCTAssertEqual(waits, [7, 7, 12])
            let requests = await server.requests
            XCTAssertEqual(requests.count, 4)
            for (index, request) in requests.enumerated() {
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(
                    request.url?.absoluteString,
                    index == 0
                        ? "https://github.com/login/device/code" : "https://github.com/login/oauth/access_token")
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                let fields = try JSONDecoder().decode([String: String].self, from: XCTUnwrap(request.httpBody))
                XCTAssertEqual(fields["client_id"], "public-id")
                XCTAssertNil(fields["client_secret"])
                if index == 0 {
                    XCTAssertEqual(fields["scope"], "public_repo offline_access")
                } else {
                    XCTAssertEqual(fields["device_code"], "private-code")
                    XCTAssertEqual(fields["grant_type"], "urn:ietf:params:oauth:grant-type:device_code")
                }
            }
        }

        func testDeviceCodeRetriesTemporaryGitHubFailureOnce() async throws {
            let failure = #"{"error":"request_failed"}"#
            let recovered = DeviceServer([failure, Self.challenge])
            let code = try await recovered.client.begin()
            XCTAssertEqual(code.userCode, "TEST-0001")
            let waits = await recovered.waits
            XCTAssertEqual(waits, [2])

            let unavailable = DeviceServer([failure, failure, Self.challenge])
            do {
                _ = try await unavailable.client.begin()
                XCTFail("持续失败时应提示用户")
            } catch {
                XCTAssertTrue(error.temporaryLoginFailure)
            }
            let requests = await unavailable.requests
            XCTAssertEqual(requests.count, 2)
        }

        func testUnexpectedVerificationURLRefused() async throws {
            let server = DeviceServer([
                Self.challenge.replacingOccurrences(of: "github.com/", with: "github.com.example.org/")
            ])
            do {
                _ = try await server.client.begin()
                XCTFail("不应打开非 GitHub 的验证地址")
            } catch { XCTAssertTrue(error is ServiceError) }
        }

        func testDeniedAndExpiredDoNotReturnCredentials() async throws {
            for failure in ["access_denied", "expired_token", "incorrect_device_code"] {
                let client = DeviceServer([Self.challenge, #"{"error":"\#(failure)"}"#]).client
                let code = try await client.begin()
                do {
                    _ = try await client.authorize(code)
                    XCTFail("验证未通过时不能保存登录状态")
                } catch { XCTAssertTrue(error is ServiceError) }
            }
        }

        func testCancellationStopsPolling() async throws {
            let server = DeviceServer([Self.challenge, Self.response])
            var flow = server.client
            flow.wait = { _ in throw CancellationError() }
            let code = try await flow.begin()
            do {
                _ = try await flow.authorize(code)
                XCTFail("取消后不应获取凭据")
            } catch { XCTAssertTrue(error is CancellationError) }
            let count = await server.requests.count
            XCTAssertEqual(count, 1)
        }

        func testExistingKeychainDataAndRefreshFormat() throws {
            XCTAssertEqual(GitHubCredential.stored(Data("legacy_token".utf8))?.accessToken, "legacy_token")
            XCTAssertNil(GitHubCredential.stored(Data("{failure".utf8)))
            let value = GitHubCredential(accessToken: "active", refreshToken: "next", expiration: Date())
            let roundTrip = GitHubCredential.stored(try JSONEncoder().encode(value))
            XCTAssertEqual(roundTrip?.refreshToken, "next")
            XCTAssertEqual(roundTrip?.accessToken, "active")
        }

        func testConcurrentRequestsShareRotatedCredential() async throws {
            let server = DeviceServer([Self.response])
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [StubTransport.self]
            let expired = GitHubCredential(accessToken: "expired", refreshToken: "old", expiration: .distantPast)
            let api = GitHub(testSession: URLSession(configuration: config), oauth: server.client, stored: expired) {
                XCTAssertEqual($0?.refreshToken, "fresh")
            }
            let repo = Project(full_name: "a/b")
            async let first = api.star(repo)
            async let second = api.star(repo)
            let pair = try await [first, second]
            XCTAssertEqual(pair, [false, false])
            let requests = await server.requests
            XCTAssertEqual(requests.count, 1)
            let data = try XCTUnwrap(requests.first?.httpBody)
            let fields = try JSONDecoder().decode([String: String].self, from: data)
            XCTAssertEqual(fields, ["grant_type": "refresh_token", "refresh_token": "old", "client_id": "public-id"])
        }

        func testOnlyVerifiedAccountSavedAndDisconnectClearsCredential() async throws {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [StubTransport.self]
            let saved = expectation(description: "保存已验证的用户")
            let cleared = expectation(description: "退出时移除凭据")
            let api = GitHub(testSession: URLSession(configuration: config), oauth: .live, stored: nil) {
                credential in
                if let credential {
                    XCTAssertEqual(credential.accessToken, "local-test-value")
                    saved.fulfill()
                } else {
                    cleared.fulfill()
                }
            }
            do {
                _ = try await api.connect(GitHubCredential(accessToken: "unverified"))
                XCTFail("不能保存无法验证的凭据")
            } catch { XCTAssertTrue(error is ServiceError) }
            let account = try await api.connect(GitHubCredential(accessToken: "local-test-value"))
            XCTAssertEqual(account.login, "fixture")
            try await api.disconnect()
            await fulfillment(of: [saved, cleared], timeout: 1, enforceOrder: true)
        }
    }
#endif

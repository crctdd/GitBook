import XCTest

@testable import GitBook

#if DEBUG
    @MainActor
    final class FollowingTests: XCTestCase {
        private var url: URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json") }

        func testAuthenticatedFollowingPaginatesAndDeduplicates() async throws {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [StubTransport.self]
            let client = GitHub(testSession: URLSession(configuration: config), testToken: "local-test-value")
            let result = try await client.following()
            XCTAssertEqual(result.count, 101)
            XCTAssertEqual(result.last?.login, "final")
            let guest = GitHub(testSession: URLSession(configuration: config), testToken: nil)
            do {
                _ = try await guest.following()
                XCTFail("未授权时不能读取账号关注列表")
            } catch { XCTAssertTrue(error is ServiceError) }
        }

        func testMergedFollowingNeverOverwritesLocalAndClearsOnAccountChange() async throws {
            let file = url
            defer { try? FileManager.default.removeItem(at: file) }
            let library = Library(file: file, fetchFollowing: { [Account(login: "ALIce"), Account(login: "Bob")] })
            library.follow(Project(full_name: "Alice/one"))
            library.follow(Project(full_name: "Carla/two"))
            library.edit { $0.account = Account(login: "test") }
            await library.syncFollowing()
            XCTAssertEqual(library.data.following.map(\.id), ["carla", "alice", "bob"])
            XCTAssertTrue(library.data.followsOnGitHub("Bob"))
            XCTAssertEqual(Library(file: file).data.following.count, 3)
            library.edit { $0.account = Account(login: "other") }
            XCTAssertNil(library.data.githubFollowing)
            XCTAssertEqual(library.data.following.map(\.id), ["carla", "alice"])
            await library.syncFollowing()
            library.edit { $0.account = nil }
            XCTAssertNil(library.data.githubFollowing)
            XCTAssertEqual(Library(file: file).data.following.map(\.id), ["carla", "alice"])
        }

        func testFailurePreservesCachedAuthorsAndEmptyIsDistinct() async {
            let file = url
            defer { try? FileManager.default.removeItem(at: file) }
            let library = Library(file: file, fetchFollowing: { throw URLError(.timedOut) })
            library.edit {
                $0.account = Account(login: "first")
                $0.githubFollowing = [Account(login: "keep")]
            }
            await library.syncFollowing()
            XCTAssertNotNil(library.followingError)
            XCTAssertEqual(library.data.following.map(\.id), ["keep"])
            let success = Library(file: file, fetchFollowing: { [] })
            await success.syncFollowing()
            XCTAssertEqual(success.data.githubFollowing, [])
            XCTAssertNil(success.followingError)
        }

        func testFeedBatchesPublicProjectsAndFiltersUnfollowedAuthors() async {
            let feed = FollowingProjects { query in
                if query.contains("user:f") { return [Project(full_name: "f/second")] }
                return [
                    Project(full_name: "a/main"), Project(full_name: "other/repo"),
                    Project(full_name: "a/hidden", private: true),
                ]
            }
            await feed.reload(["a"] + (1...19).map { "person\($0)" } + ["f"])
            XCTAssertTrue(feed.hasMore)
            XCTAssertEqual(feed.items.map(\.id), ["a/main"])
            await feed.next()
            XCTAssertFalse(feed.hasMore)
            XCTAssertEqual(feed.items.map(\.id), ["a/main", "f/second"])
            await feed.reload(["f"])
            XCTAssertEqual(feed.items.map(\.id), ["f/second"])
            await feed.reload([])
            XCTAssertEqual(feed.items, [])
        }
    }
#endif

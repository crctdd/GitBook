import XCTest

@testable import GitBook

final class GitBookTests: XCTestCase {
    func testParseRepository() {
        XCTAssertEqual(Project.parse("https://github.com/a/b/tree/main/Sources#readme"), "a/b")
        XCTAssertEqual(Project.parse("github.com/foo-bar/Some.Repo.git"), "foo-bar/Some.Repo")
        XCTAssertEqual(Project.parse("\nowner/test_repo "), "owner/test_repo")
        for input in [
            "owner", "owner/..", "https://evil.example/a/b", "https://user@github.com/a/b", "https://github.com/a",
            "owner/repo?a=b", "a/b/c",
        ] {
            XCTAssertNil(Project.parse(input), input)
        }
    }

    func testCatalogAndTrends() throws {
        XCTAssertEqual(Story.projects.distinct().count, 36)
        XCTAssertGreaterThanOrEqual(Story.top.count, 15)
        for story in Story.all {
            let project = story.project
            XCTAssertEqual(project.story?.body, story.body)
            XCTAssertNotNil(Resources.url("a-\(project.name).png"))
            XCTAssertNotNil(Project.parse(project.full_name))
            for name in story.images {
                let file = try XCTUnwrap(Resources.url(name))
                XCTAssertNotNil(UIImage(contentsOfFile: file.path), name)
            }
        }
        for days in [1, 3, 7] {
            let list = Trend.snapshot(days)
            XCTAssertEqual(list.count, 30)
            XCTAssertEqual(list.map(\.growth), list.map(\.growth).sorted(by: >))
        }
        XCTAssertEqual(Story.projects.first { $0.matches("互传") }?.id, "localsend/localsend")
    }
    @MainActor func testPrivateLibrarySurvivesRelaunch() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = Library(file: file)
        let repo = try XCTUnwrap(Story.projects.first)
        store.save(repo)
        store.like(repo)
        store.follow(repo)
        store.edit {
            $0.visit(repo)
            $0.visit(repo)
            $0.notes[repo.id] = "只在本机"
            $0.interests = ["硬件"]
        }
        let again = Library(file: file)
        XCTAssertEqual(again.data.saved, [repo.id])
        XCTAssertEqual(again.data.liked, [repo.id])
        XCTAssertEqual(again.data.history, [repo.id])
        XCTAssertTrue(again.data.follows(repo))
        XCTAssertEqual(again.data.notes[repo.id], "只在本机")
        XCTAssertTrue(again.data.suggestions("推荐").first?.tags.contains("硬件") == true)
        again.like(repo)
        again.save(repo)
        again.follow(repo)
        again.edit {
            $0.history = []
            $0.rememberHistory = false
            $0.visit(repo)
        }
        XCTAssertEqual(again.data.projects([repo.id]), [repo])
        again.edit { $0.notes[repo.id] = nil }
        XCTAssertTrue(again.data.records.isEmpty)
        XCTAssertTrue(again.data.history.isEmpty)
    }

    func testImageExtraction() {
        let text = """
            ![badge](https://img.shields.io/a.png)
            <img src="https://attacker.example/tracking.png">
            ![screenshot](./screens/mac.png)
            <img src="https://github.com/user-attachments/assets/abc">
            ![screenshot](./screens/mac.png)
            """
        let list = Readme.previewImages(text, in: Project(full_name: "a/b", default_branch: "dev"))
        XCTAssertEqual(
            list.map(\.absoluteString),
            [
                "https://raw.githubusercontent.com/a/b/dev/screens/mac.png",
                "https://github.com/user-attachments/assets/abc",
            ])
    }

    func testPublicReads() async throws {
        guard ProcessInfo.processInfo.environment["GITBOOK_NETWORK_TESTS"] == "1" else { throw XCTSkip("需开启只读网络验证") }
        let api = GitHub.shared
        let project = try await api.repo("MochiDiffusion/MochiDiffusion")
        XCTAssertTrue((project.stargazers_count ?? 0) > 0)
        let directory: [RepoFile] = try await api.get("repos/\(project.full_name)/contents")
        XCTAssertTrue(directory.contains(where: { $0.name == "README.md" }))
        let readme = try await api.file(project)
        XCTAssertFalse(readme.isEmpty)
        let issues: [Issue] = try await api.get("repos/\(project.full_name)/issues")
        if let issue = issues.first {
            let _: [Comment] = try await api.get("repos/\(project.full_name)/issues/\(issue.number)/comments")
        }
        let commits: [Commit] = try await api.get("repos/\(project.full_name)/commits", ["per_page": "2"])
        XCTAssertFalse(commits.isEmpty)
        let results = try await api.search("repo:localsend/localsend")
        XCTAssertFalse(results.isEmpty)
        let trend = try await api.trend(3)
        XCTAssertFalse(trend.isEmpty)
    }
}

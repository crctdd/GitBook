import Foundation

enum Resources {
    static func url(_ name: String) -> URL? {
        Bundle.main.url(forResource: name, withExtension: nil, subdirectory: "Content")
    }
    static func load<T: Decodable>(_ name: String) -> T? {
        guard let file = url(name), let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}

struct Account: Codable, Hashable, Sendable, Identifiable {
    var id: String { login.lowercased() }
    var profileURL: URL { URL(string: "https://github.com")!.appendingPathComponent(login) }
    var avatar: URL? {
        avatar_url.flatMap(URL.init(string:)) ?? URL(string: "https://github.com/\(login).png?size=120")
    }
    let login: String
    var avatar_url: String?
}

struct Project: Identifiable, Codable, Hashable, Sendable {
    struct License: Codable, Hashable { var spdx_id: String? }
    let full_name: String
    var owner: Account?
    var description: String?
    var stargazers_count: Int?
    var forks_count: Int?
    var language: String?
    var license: License?
    var topics: [String]?
    var default_branch: String?
    var pushed_at: String?
    var has_issues: Bool?
    var archived: Bool?
    var `private`: Bool?
    var id: String { full_name.lowercased() }
    var name: String { String(full_name.split(separator: "/").last ?? "") }
    var author: String { owner?.login ?? String(full_name.split(separator: "/").first ?? "") }
    var web: URL { URL(string: "https://github.com")!.appendingPathComponent(full_name) }
    var avatar: URL? { URL(string: owner?.avatar_url ?? "https://github.com/\(author).png?size=100") }
    var date: String { String((pushed_at ?? "").prefix(10)) }
    var story: Story? { Story.lookup[id] }
    var title: String { story?.title ?? description?.nonempty ?? name }
    var tags: [String] { ((story?.channels ?? []) + (topics ?? []).prefix(6)).unique() }
    var ratio: CGFloat { story?.ratio ?? [1.76, 1.59, 1.89, 1.68][seed % 4] }
    var seed: Int { id.utf8.reduce(0) { ($0 + Int($1)) % 10000 } }
    var preview: URL? {
        self.private == true ? nil : URL(string: "https://opengraph.githubassets.com/gitbook/\(full_name)")
    }
    var licenseText: String? {
        guard let code = license?.spdx_id, code != "NOASSERTION" else { return nil }
        return code
    }
    func matches(_ key: String) -> Bool {
        ([full_name, title, description ?? "", story?.body ?? "", language ?? ""] + tags)
            .joined(separator: " ").localizedCaseInsensitiveContains(key)
    }
    static func parse(_ input: String) -> String? {
        var raw = input.trimmed
        if raw.lowercased().hasPrefix("github.com/") { raw = "https://" + raw }
        if let url = URL(string: raw), let host = url.host?.lowercased() {
            guard ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
                ["github.com", "www.github.com"].contains(host), url.user == nil
            else { return nil }
            raw = url.path.split(separator: "/").prefix(2).joined(separator: "/")
        }
        if raw.hasSuffix(".git") { raw.removeLast(4) }
        let pattern = "^[a-zA-Z0-9-]{1,39}/[a-zA-Z0-9._-]{1,100}$"
        guard raw.range(of: pattern, options: .regularExpression) != nil,
            !raw.hasSuffix("/.."), !raw.hasSuffix("/.")
        else { return nil }
        return raw
    }
}

struct Story: Decodable, Sendable {
    let project: Project
    let channels: [String]
    let title, body: String
    let images: [String]
    let ratio: CGFloat
    static let all: [Story] = Resources.load("catalog.json") ?? []
    static let lookup = Dictionary(uniqueKeysWithValues: all.map { ($0.project.id, $0) })
    static let projects = all.map(\.project)
    static let top: [Project] = Resources.load("top.json") ?? []
    static let channels = ["AI", "效率", "苹果", "设计", "影音", "硬件", "开发", "游戏", "工具", "学习"]
    static let queries = [
        "AI": "topic:ai", "效率": "topic:productivity", "苹果": "topic:macos", "设计": "topic:design", "影音": "topic:video",
        "硬件": "topic:hardware", "开发": "topic:developer-tools", "游戏": "topic:game", "工具": "topic:tools",
        "学习": "topic:education",
    ]
}

struct Trend: Decodable, Identifiable, Sendable {
    let repo_name: String
    let growth: Int
    let asof: String
    var id: String { repo_name.lowercased() }
    struct Page: Decodable { let data: [Trend] }
    static func snapshot(_ days: Int) -> [Trend] {
        let page: Page? = Resources.load("trend\(days).json")
        return page?.data ?? []
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var nonempty: String? { trimmed.isEmpty ? nil : trimmed }
}
extension Int {
    var stars: String { self < 1000 ? "\(self)" : String(format: "%.1fk", Double(self) / 1000) }
}
extension Array where Element: Hashable {
    func unique() -> Self {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
extension Array where Element == Project {
    func distinct() -> Self {
        var seen = Set<String>()
        return filter { seen.insert($0.id).inserted }
    }
}

struct RepoFile: Decodable, Identifiable, Sendable, Hashable {
    let name, path, type: String
    let size: Int
    let html_url: URL?
    var id: String { path }
    var folder: Bool { type == "dir" }
    var image: Bool { ["jpg", "png", "jpeg", "webp", "gif"].contains((name as NSString).pathExtension.lowercased()) }
}
struct Commit: Decodable, Identifiable, Sendable {
    struct Metadata: Decodable {
        struct Author: Decodable {
            let name: String
            let date: String
        }
        let author: Author?
        let message: String
    }
    let sha: String
    let html_url: URL
    let commit: Metadata
    var id: String { sha }
}

struct Issue: Decodable, Identifiable, Hashable, Sendable {
    struct PullRequest: Decodable, Hashable {}
    let number, comments: Int
    let title: String
    let user: Account?
    let body: String?
    let html_url: URL
    let pull_request: PullRequest?
    let locked: Bool
    var id: Int { number }
}
struct Comment: Decodable, Identifiable, Sendable {
    let id: Int
    let user: Account?
    let body, created_at: String
    let html_url: URL
}

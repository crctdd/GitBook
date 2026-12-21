import Foundation
import Combine

// Read bounded batches so a large GitHub following list doesn't exhaust Search's request quota on open.
@MainActor
final class FollowingProjects: ObservableObject {
    @Published private(set) var names = [String]()
    @Published private(set) var items = [Project]()
    @Published private(set) var loading = false
    @Published private(set) var error: String?
    private var cursor = 0
    private var revision = UUID()
    private var retryFrom = 0
    var hasMore: Bool { cursor < names.count }
    private var updated: Date?
    var expired: Bool { updated.map { Date().timeIntervalSince($0) > 300 } ?? false }
    var hasLoaded: Bool { cursor > 0 || error != nil }
    private let fetch: @Sendable (String) async throws -> [Project]

    init(
        fetch: @escaping @Sendable (String) async throws -> [Project] = {
            try await GitHub.shared.search($0, sort: "updated")
        }
    ) {
        self.fetch = fetch
    }

    func reset() {
        revision = UUID()
        names = []
        items = []
        loading = false
        error = nil
        cursor = 0
        updated = nil
    }

    func reload(_ authors: [String]) async {
        revision = UUID()
        if names != authors {
            let allowed = Set(authors)
            items.removeAll { !allowed.contains($0.author.lowercased()) }
            names = authors
            cursor = 0
        }
        loading = false
        error = nil
        if !authors.isEmpty { await load(from: 0) }
    }
    func next() async {
        guard hasMore && !loading else { return }
        await load(from: cursor)
    }
    func retry() async {
        guard !loading, error != nil else { return }
        await load(from: retryFrom)
    }

    private func load(from start: Int) async {
        let id = revision
        loading = true
        error = nil
        defer { if id == revision { loading = false } }
        var batch = [String]()
        var length = 0
        for name in names.dropFirst(start).prefix(20) {
            length += name.utf8.count + 6
            if length > 480 && !batch.isEmpty { break }
            batch.append(name)
        }
        let query = batch.map { "user:\($0)" }.joined(separator: " ")
        do {
            let result = try await fetch(query)
            guard id == revision, !Task.isCancelled else { return }
            let allowed = Set(batch)
            let publicRepos = result.filter { allowed.contains($0.author.lowercased()) && $0.private != true }
            if start == 0, publicRepos.isEmpty, cursor > 0, !items.isEmpty, FetchPolicy.mode != .manual { return }
            let ordered = publicRepos.sorted { ($0.pushed_at ?? "") > ($1.pushed_at ?? "") }
            if start == 0 || !ordered.isEmpty {
                items = ((start == 0 ? [] : items) + ordered).distinct()
            }
            if start == 0 { updated = Date() }
            cursor = start + batch.count
        } catch {
            guard id == revision, !Task.isCancelled else { return }
            retryFrom = start
            self.error = error.userMessage
        }
    }
}

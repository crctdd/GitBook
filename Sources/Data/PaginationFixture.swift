#if DEBUG
    import Foundation

    // Reproduce slow pages on a simulator without HTTP or remote artwork.
    @MainActor
    final class PaginationFixture {
        var failed = false
        func fetch(_ page: Int) async throws -> [Project] {
            try await Task.sleep(nanoseconds: UInt64(page == 1 ? 200 : 2600) * 1_000_000)
            if page == 1, FetchPolicy.mode == .manual {
                return [Project(full_name: "sample/refreshed", private: true)]
            }
            if page == 3 && !failed {
                failed = true
                throw URLError(.timedOut)
            }
            if page > 3 { return [] }
            return (1...24).map { row in
                let index = (page - 1) * 24 + row
                return Project(
                    full_name: "sample/repo-\(index)",
                    owner: Account(login: "sample", avatar_url: ""),
                    description: row % 4 == 0 ? "示例项目 \(index)" : "第 \(index) 个项目 · 分页测试的长标题示例，自动换行",
                    stargazers_count: index,
                    private: true
                )
            }
        }
    }
#endif

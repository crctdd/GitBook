import SwiftUI

@MainActor
private final class HomeFeeds {
    private var pages = [String: Results]()
    func page(_ key: String) -> Results {
        if let value = pages[key] { return value }
        let value = Results()
        pages[key] = value
        return value
    }
}

struct Home: View {
    @EnvironmentObject private var library: Library
    let reset: UUID
    @State private var mode = "发现"
    @State private var topic = "推荐"
    @StateObject private var following = FollowingProjects()
    @StateObject private var results = Results()
    private var key: String { mode + "|" + topic + library.connectionID.uuidString }
    @State private var shuffled: [Project]?
    @State private var showInterests = false
    private var selection: String { key + "|" + library.data.interests.joined(separator: "|") }
    private var items: [Project] {
        switch mode {
        case "最新":
            if !results.items.isEmpty { return results.items }
            guard results.receivedFirstPage else { return [] }
            return Story.projects.filter { topic == "推荐" || $0.tags.contains(topic) }.sorted { $0.date > $1.date }
        default:
            return ((shuffled ?? library.data.suggestions(topic)) + results.items).distinct()
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            PageBar {
                HStack(spacing: 18) {
                    ForEach(["关注", "发现", "最新"], id: \.self) { title in
                        Button {
                            if mode != title {
                                shuffled = nil
                                mode = title
                                topic = "推荐"
                            }
                        } label: {
                            Text(title).font(
                                .system(size: title == mode ? 19 : 17, weight: title == mode ? .bold : .medium)
                            )
                            .foregroundStyle(title == mode ? Color.primary : .secondary)
                            .frame(width: 45, height: 44)
                            .overlay(alignment: .bottom) {
                                if mode == title {
                                    Capsule().fill(Color.pop).frame(width: 26, height: 3.5).padding(.bottom, 1)
                                }
                            }
                        }.buttonStyle(.plain).accessibilityAddTraits(title == mode ? .isSelected : [])
                    }
                }
            }
            if mode == "关注" {
                FollowingTimeline(reset: reset, discover: { mode = "发现" }, feed: following)
            } else {
                channels
                ScrollViewReader { proxy in
                    let feed = results
                    RefreshableScrollView {
                        await FetchPolicy.refresh { await reload(refresh: true) }
                    } content: {
                        VStack(spacing: 0) {
                            Color.clear.frame(height: 0).id("top")
                            if mode == "最新" {
                                Text(
                                    results.receivedFirstPage && results.items.isEmpty
                                        ? "精选项目 · 按最近推送排序" : "近 30 天新建项目 · 按最近更新排序"
                                )
                                .font(.caption).foregroundStyle(.secondary).padding(.vertical, 7)
                            }
                            Waterfall(items: items)
                            Pager(results: results)
                        }.padding(.bottom, 10)
                    }
                        .background(Color.mist)
                        .modifier(FeedOffset(feed: feed))
                        .overlay(alignment: .top) {
                            if feed.pending != nil {
                                Button {
                                    feed.applyPending()
                                    proxy.scrollTo("top", anchor: .top)
                                } label: {
                                    Label("有新项目，点击查看", systemImage: "arrow.up")
                                        .font(.footnote.bold()).padding(.horizontal, 14).padding(.vertical, 9)
                                        .foregroundStyle(.white).background(Color.pop, in: .capsule).shadow(radius: 3)
                                }.padding(.top, 8)
                            }
                        }
                        .onChange(of: reset) { _ in withAnimation { proxy.scrollTo("top", anchor: .top) } }
                        .task(id: selection) {
                            try? await Task.sleep(nanoseconds: 300_000_000)
                            guard !Task.isCancelled else { return }
                            await reload()
                        }
                        .id(key)
                }
            }
        }
        .onChange(of: library.connectionID) { _ in
            following.reset()
        }
        .sheet(isPresented: $showInterests) {
            NavigationView {
                Interests().toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("完成") { showInterests = false } }
                }
            }
        }
    }

    private var channels: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal) {
                HStack(spacing: 21) {
                    ForEach(["推荐"] + library.data.channels, id: \.self) { text in
                        Button {
                            if topic != text {
                                shuffled = nil
                                topic = text
                            }
                        } label: {
                            Text(text).font(.system(size: 15, weight: topic == text ? .bold : .medium))
                                .foregroundStyle(topic == text ? Color.primary : .secondary)
                                .frame(minWidth: 21, minHeight: 41).contentShape(.rect)
                        }.buttonStyle(.plain).accessibilityAddTraits(topic == text ? .isSelected : [])
                    }
                }.padding(.horizontal, 15)
            }
            IconButton("plus", "管理频道", size: 18) { showInterests = true }
                .background(Color.paper)
        }.padding(.top, 1)
    }

    private func reload(refresh: Bool = false) async {
        if !refresh, shuffled != nil { shuffled = nil }
        let refreshSelection = selection
        let suggestions = library.data.suggestions(topic)
        let filter = Story.queries[topic].map { $0 + " " } ?? ""
        let isLatest = mode == "最新"
        let recent = Date.now.addingTimeInterval(-30 * 86400).ISO8601Format().prefix(10)
        let query =
            filter + (isLatest ? "created:>\(recent) stars:>10 archived:false" : "stars:>500 archived:false")
        await results.start(
            query, sort: isLatest ? "updated" : "stars",
            immediately: isLatest || refresh || suggestions.count < 5, keepPosition: !refresh)

        guard refresh, !isLatest, !Task.isCancelled, refreshSelection == selection, suggestions.count > 1 else {
            return
        }
        // Leave the existing cards in place until the pull gesture and reload are done.
        var next = suggestions.shuffled()
        if next.first?.id == (shuffled ?? suggestions).first?.id {
            next.swapAt(0, 1)
        }
        shuffled = next
    }
}

private struct FeedOffset: ViewModifier {
    let feed: Results
    func body(content: Content) -> some View {
        content
    }
}

struct Rankings: View {
    @State private var loaded: String?
    @State private var loadID = UUID()
    @State private var choice = "总榜"
    @StateObject private var results = Results()
    @State private var trends: [Trend] = []
    @State private var recentBoards: [Int: [Trend]] = [:]
    @State private var offline = false
    @State private var loading = false
    @State private var known: [String: Project] = [:]
    @State private var info = false
    private var days: Int? { Int(choice.prefix(1)) }
    private var fallback: [Project] {
        if choice == "总榜" { return Story.top }
        return Story.projects.sorted { $0.date > $1.date }
    }
    var body: some View {
        VStack(spacing: 0) {
            PageBar { Text("热榜").font(.headline) }
            Segment(options: ["总榜", "1 天", "3 天", "7 天", "最新"], selected: $choice)
            RefreshableScrollView {
                await FetchPolicy.refresh { await load() }
            } content: {
                VStack(spacing: 0) {
                    if days != nil {
                        HStack {
                            Button {
                                info = true
                            } label: {
                                Label("新增 Star 事件", systemImage: "info.circle")
                            }.buttonStyle(.plain)
                            Spacer()
                            if loading { ProgressView().controlSize(.small) }
                            Text((offline ? "缓存 · " : "") + String((trends.first?.asof ?? "").prefix(16)) + " UTC")
                        }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.vertical, 12)
                        ForEach(trends) { row in
                            let repo =
                                known[row.id] ?? Story.lookup[row.id]?.project ?? Project(full_name: row.repo_name)
                            CompatNavigationLink(value: repo) {
                                HStack(spacing: 11) {
                                    let rank = (trends.firstIndex { $0.id == row.id } ?? 0) + 1
                                    Text("\(rank)").font(.headline.italic())
                                        .foregroundStyle(rank < 4 ? Color.pop : .secondary).frame(width: 26)
                                    Avatar(project: repo, size: 38)
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(repo.name).font(.headline).lineLimit(1)
                                        Text(repo.description?.nonempty ?? repo.author).font(.caption)
                                            .foregroundStyle(.secondary).lineLimit(2)
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                    HStack(spacing: 3) {
                                        Image(systemName: "star.fill").font(.caption2)
                                        Text("+\(row.growth)").font(
                                            .subheadline.bold())
                                    }.foregroundStyle(Color.pop)
                                }.padding(.horizontal, 15).padding(.vertical, 14).contentShape(.rect)
                            }.buttonStyle(.plain)
                            Divider().padding(.leading, 51)
                        }
                    } else {
                        if results.items.isEmpty {
                            Text(choice == "总榜" ? "总榜快照 · 2026-12-17" : "精选项目 · 按最近推送排序")
                                .font(.caption).foregroundStyle(.secondary).padding(8)
                        }
                        Waterfall(items: results.items.isEmpty ? fallback : results.items)
                        Pager(results: results)
                    }
                }
            }.background(days == nil ? Color.mist : .paper).id(choice)
                .task(id: choice) {
                    if let days { trends = recentBoards[days] ?? Trend.snapshot(days) }
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    if !Task.isCancelled, loaded != choice { await load() }
                }
        }
        .alert("涨星统计", isPresented: $info) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text("按 ClickHouse 公开 GitHub 事件库中，截至标注时间前 \(days ?? 1) 天的 WatchEvent 次数排序。公开事件可能延迟或缺失，未扣除取消 Star。下拉可刷新。")
        }
    }
    private func load() async {
        let selection = choice
        let request = UUID()
        loadID = request
        func isCurrent() -> Bool { loadID == request && choice == selection && !Task.isCancelled }
        defer {
            if loadID == request { loading = false }
            if isCurrent() { loaded = selection }
        }
        if let days = Int(selection.prefix(1)) {
            if loaded != selection {
                trends = recentBoards[days] ?? Trend.snapshot(days)
                offline = true
            }
            loading = true
            do {
                let rows = try await GitHub.shared.trend(days)
                guard isCurrent() else { return }
                trends = rows
                recentBoards[days] = rows
                offline = false
            } catch {
                guard isCurrent() else { return }
                offline = true
            }
            loading = false
            var missing = [Trend]()
            for row in trends.prefix(18) {
                let project = await GitHub.shared.recent(row.id) ?? Story.lookup[row.id]?.project
                guard isCurrent() else { return }
                if let p = project {
                    known[row.id] = p
                } else {
                    missing.append(row)
                }
            }
            for start in stride(from: 0, to: missing.count, by: 6) {
                let names = missing.dropFirst(start).prefix(6).map { "repo:\($0.repo_name)" }.joined(separator: " ")
                guard isCurrent(),
                    let projects = try? await FetchPolicy.$mode.withValue(
                        .optional,
                        operation: {
                            try await GitHub.shared.search(names)
                        }), isCurrent()
                else { break }
                for p in projects { known[p.id] = p }
            }
        } else {
            let all = selection == "总榜"
            await results.start(all ? "stars:>10000" : "stars:>100", sort: all ? "stars" : "updated")
        }
    }
}

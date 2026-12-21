import SwiftUI

struct SavedPage: View {
    let fetchProject: @Sendable (String) async throws -> Project
    let fetchStars: @Sendable (Int) async throws -> [Project]
    @EnvironmentObject private var library: Library
    @State private var segment = "收藏"
    @State private var starred: [Project] = []
    @State private var listAccount: String?
    @State private var requestID = UUID()
    @State private var error: String?
    @State private var loading = false
    @State private var page = 1
    @State private var more = false
    @State private var refreshInProgress = false
    @State private var manualRefresh = false
    @State private var collectionError: String?
    private var data: LibraryData { library.data }

    init(
        fetchProject: @escaping @Sendable (String) async throws -> Project = { try await GitHub.shared.repo($0) },
        fetchStars: @escaping @Sendable (Int) async throws -> [Project] = {
            try await GitHub.shared.get("user/starred", ["page": String($0)])
        }
    ) {
        self.fetchProject = fetchProject
        self.fetchStars = fetchStars
    }
    private var items: [Project] {
        switch segment {
        case "喜欢": data.projects(data.liked)
        case "GitHub Star": listAccount == data.account?.id ? starred : []
        default: data.projects(data.saved)
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            PageBar { Text("收藏夹").font(.headline) }
            HStack(spacing: 0) {
                Segment(options: ["收藏", "喜欢", "GitHub Star"], selected: $segment)
                Button {
                    manualRefresh = true
                    Task {
                        await refreshSelected()
                        manualRefresh = false
                    }
                } label: {
                    Group {
                        if manualRefresh {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise").font(.system(size: 16, weight: .semibold))
                        }
                    }.frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("刷新收藏夹")
                .disabled(refreshInProgress || manualRefresh || (segment == "GitHub Star" && data.account == nil))
                .padding(.trailing, 6)
            }
            RefreshableScrollView {
                await refreshSelected()
            } content: {
                if segment == "GitHub Star" && data.account == nil {
                    CompatUnavailableView {
                        Label("同步你的 Star", systemImage: "star")
                    } description: {
                        Text("连接账号后，可以查看你在 GitHub 上标星的仓库。")
                    } actions: {
                        NavigationLink(destination: AccountPage()) { Text("连接 GitHub") }.buttonStyle(.borderedProminent)
                    }.padding(.top, 95)
                } else {
                    if segment != "GitHub Star", let collectionError {
                        ErrorLine(message: collectionError) { Task { await refreshSelected() } }
                    }
                    if items.isEmpty && (segment != "GitHub Star" || (!loading && error == nil)) {
                        CompatUnavailableView(
                            "还没有\(segment)的项目", systemImage: segment == "喜欢" ? "heart" : "bookmark",
                            description: Text("在项目详情里标记，之后就能在这里找到。")
                        ).padding(.top, 95)
                    } else {
                        Waterfall(items: items)
                    }
                    if segment == "GitHub Star" {
                        if let error {
                            ErrorLine(message: error) { Task { await fetch(first: page == 1) } }
                        } else if loading {
                            ProgressView().padding()
                        } else if more {
                            Button("加载更多") { Task { await fetch(first: page == 1) } }.padding()
                        }
                    }
                }
            }.background(Color.mist).id(segment)
                .task(id: segment + library.changesID.uuidString) { await refreshStars() }
                .onChange(of: segment) { _ in collectionError = nil }
        }
    }
    private func refreshSelected() async {
        guard !refreshInProgress else { return }
        refreshInProgress = true
        defer { refreshInProgress = false }
        await FetchPolicy.refresh {
            if segment == "GitHub Star" {
                await refreshStars()
            } else {
                await refreshCollection()
            }
        }
    }

    private func refreshCollection() async {
        let selected = segment
        let connection = library.connectionID
        let projects = items
        let fetch = fetchProject
        collectionError = nil

        // Batch requests so large collections leave room for interactive GitHub requests.
        for start in stride(from: 0, to: projects.count, by: 4) {
            guard !Task.isCancelled, selected == segment, connection == library.connectionID else { return }
            let (updated, failure) = await withTaskGroup(of: Result<Project, Error>.self) { group in
                for project in projects.dropFirst(start).prefix(4) {
                    group.addTask {
                        do { return .success(try await fetch(project.full_name)) }
                        catch { return .failure(error) }
                    }
                }
                var updated: [Project] = []
                var failure: String? = nil
                for await result in group {
                    switch result {
                    case .success(let project): updated.append(project)
                    case .failure(let error): failure = error.userMessage
                    }
                }
                return (updated, failure)
            }
            guard !Task.isCancelled, selected == segment, connection == library.connectionID else { return }
            let changes = updated.filter { project in
                (data.saved.contains(project.id) || data.liked.contains(project.id)) && data.records[project.id] != project
            }
            if !changes.isEmpty { library.edit { for project in changes { $0.update(project) } } }
            if let failure { collectionError = failure }
            if updated.isEmpty { return }
        }
    }

    private func refreshStars() async {
        requestID = UUID()
        loading = false
        if listAccount != data.account?.id {
            listAccount = data.account?.id
            starred = []
            more = false
            page = 1
        }
        error = nil
        guard segment == "GitHub Star", data.account != nil else { return }
        await fetch(first: true)
    }
    private func fetch(first: Bool = false) async {
        guard !loading else { return }
        let id = requestID
        let requested = first ? 1 : page
        loading = true
        error = nil
        defer { if requestID == id { loading = false } }
        do {
            let rows = try await fetchStars(requested)
            guard !Task.isCancelled, id == requestID, listAccount == data.account?.id else { return }
            if first && FetchPolicy.mode != .manual && !starred.isEmpty
                && rows.map(\.id) == starred.prefix(30).map(\.id)
            {
                return
            }
            starred = ((first ? [] : starred) + rows).distinct()
            page = requested + 1
            more = rows.count == 30
        } catch {
            if id == requestID && !Task.isCancelled {
                page = requested
                self.error = error.userMessage
            }
        }
    }
}

struct ProfilePage: View {
    @EnvironmentObject private var library: Library
    private var data: LibraryData { library.data }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("我的").font(.title2.bold())
                Spacer()
                NavigationLink(destination: Preferences()) {
                    Image(systemName: "gearshape").font(.title3).frame(width: 44, height: 44)
                }.accessibilityLabel("设置")
            }.padding(.horizontal, 18).foregroundStyle(.primary)
            ScrollView {
                VStack(spacing: 15) {
                    VStack(spacing: 19) {
                        NavigationLink(destination: AccountPage()) {
                            HStack(spacing: 13) {
                                Picture(
                                    url: data.account?.avatar_url.flatMap(URL.init(string:))
                                        ?? Resources.url("kitten.png"), limit: 200
                                )
                                .frame(width: 62, height: 62).clipShape(.rect(cornerRadius: 19))
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(data.account?.login ?? "连接 GitHub").font(.title3.bold())
                                    Text(data.account == nil ? "同步关注、管理 Star 和参与讨论" : "已连接 GitHub")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
                            }.contentShape(.rect)
                        }.buttonStyle(.plain).accessibilityIdentifier("github-account")
                        HStack(spacing: 0) {
                            countLink("关注", data.following.count, .following)
                            countLink("喜欢", data.liked.count, .likes)
                            countLink("笔记", data.notes.count, .notes)
                            countLink("浏览", data.history.count, .history)
                        }
                    }.padding(18).background(Color.paper, in: .rect(cornerRadius: 20))
                    VStack(spacing: 0) {
                        row("私密笔记", "lock.doc", .notes)
                        Divider().padding(.leading, 54)
                        row("浏览记录", "clock", .history)
                        Divider().padding(.leading, 54)
                        row("关注的作者", "person.2", .following)
                    }.background(Color.paper, in: .rect(cornerRadius: 20))
                    VStack(spacing: 0) {
                        row("兴趣频道", "slider.horizontal.3", .channels)
                        Divider().padding(.leading, 54)
                        row("账号与数据", "gearshape", .preferences)
                    }.background(Color.paper, in: .rect(cornerRadius: 20))
                    Text(
                        "GitBook \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")   ·   发现开源好项目"
                    ).font(.caption).foregroundStyle(.secondary).padding(.top, 14)
                }.padding(15)
            }.background(Color.mist)
        }
    }
    private func row(_ name: String, _ symbol: String, _ screen: Screen) -> some View {
        CompatNavigationLink(value: screen) {
            HStack(spacing: 12) {
                Image(systemName: symbol).foregroundStyle(Color.pop).frame(width: 26)
                Text(name).font(.body)
                Spacer()
                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
            }.padding(.horizontal, 16).frame(minHeight: 54).contentShape(.rect)
        }.buttonStyle(.plain)
    }
    private func countLink(_ label: String, _ number: Int, _ screen: Screen) -> some View {
        CompatNavigationLink(value: screen) {
            VStack(spacing: 5) {
                Text("\(number)").font(.title3.bold())
                Text(label).font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity).contentShape(.rect)
        }.buttonStyle(.plain)
    }
}

struct CollectionList: View {
    @EnvironmentObject private var library: Library
    let screen: Screen
    @State private var clear = false
    private var data: LibraryData { library.data }
    private var rows: [Project] {
        switch screen {
        case .notes: data.projects(data.notes.keys.sorted())
        case .likes: data.projects(data.liked)
        default: data.projects(data.history)
        }
    }
    private var title: String {
        switch screen {
        case .notes: "私密笔记"
        case .likes: "我的喜欢"
        default: "浏览记录"
        }
    }
    var body: some View {
        Group {
            if rows.isEmpty {
                CompatUnavailableView(
                    "暂无\(title)", systemImage: screen == .notes ? "lock.doc" : "tray",
                    description: Text("去发现页看看喜欢的开源项目吧。"))
            } else {
                List(rows) { p in
                    CompatNavigationLink(value: p) {
                        VStack(alignment: .leading, spacing: 9) {
                            HStack {
                                Avatar(project: p)
                                Text(p.full_name).font(.subheadline.weight(.medium))
                            }
                            Text(screen == .notes ? data.notes[p.id] ?? "" : p.title)
                                .font(.subheadline).foregroundStyle(.secondary).lineLimit(4)
                                .privacySensitive(screen == .notes)
                        }.padding(.vertical, 5)
                    }
                }.listStyle(.plain)
            }
        }.navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if screen == .history && !rows.isEmpty {
                    Button("清空") { clear = true }
                }
            }
            .confirmationDialog("清空浏览记录？", isPresented: $clear, titleVisibility: .visible) {
                Button("清空记录", role: .destructive) { library.edit { $0.history = [] } }
            }
    }
}

struct Preferences: View {
    @EnvironmentObject private var library: Library
    @AppStorage("appearance") private var appearance = 0
    @State private var clear = false
    var body: some View {
        Form {
            Section("账号与偏好") {
                NavigationLink(destination: AccountPage()) { Text("GitHub 账号") }
                NavigationLink(destination: Interests()) { Text("兴趣频道") }
                Picker("外观", selection: $appearance) {
                    Text("跟随系统").tag(0)
                    Text("浅色").tag(1)
                    Text("深色").tag(2)
                }
            }
            Section {
                Toggle(
                    "保留浏览和搜索记录",
                    isOn: Binding(
                        get: { library.data.rememberHistory },
                        set: { value in
                            library.edit { $0.rememberHistory = value }
                        }))
                Button("清空浏览和搜索记录", role: .destructive) { clear = true }
            } header: {
                Text("隐私")
            } footer: {
                Text("本机关注、喜欢、收藏和笔记独立保存。登录后读取 GitHub 关注列表，退出时移除同步的作者，保留本机资料。")
            }
            Section("本机存储") {
                NavigationLink {
                    CacheSettings()
                } label: {
                    Label("缓存管理", systemImage: "internaldrive")
                }
                NavigationLink {
                    PrivacyOverview()
                } label: {
                    Label("隐私与数据使用", systemImage: "hand.raised")
                }
            }
            Section("数据来源") {
                Link("GitHub 公开仓库", destination: URL(string: "https://github.com")!)
                Link("ClickHouse 公开事件统计", destination: URL(string: "https://play.clickhouse.com")!)
                Text("内置精选资料采集于 2026 年 12 月 17 日。离线时显示内置内容。插画仅作封面，详情中的项目图片来自原仓库。非 GitHub 官方应用。")
                    .foregroundStyle(.secondary).font(.footnote)
            }
        }.navigationTitle("设置").navigationBarTitleDisplayMode(.inline)
            .navigationBarHidden(false)
            .confirmationDialog("确定清空本机浏览与搜索记录？", isPresented: $clear, titleVisibility: .visible) {
                Button("清空", role: .destructive) {
                    library.edit {
                        $0.history = []
                        $0.recentQueries = []
                    }
                }
            }
    }
}

struct AuthorPage: View {
    @EnvironmentObject private var library: Library
    let creator: Creator
    @StateObject private var results = Results()
    private var author: Account { creator.author }
    private var project: Project? {
        creator.project ?? library.data.records.values.first { $0.author.lowercased() == author.id }
            ?? results.items.first
    }
    var body: some View {
        RefreshableScrollView {
            await FetchPolicy.refresh { await loadProjects() }
        } content: {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    AuthorAvatar(author: author, size: 54)
                    Link(author.login, destination: author.profileURL).font(.headline).lineLimit(1).foregroundStyle(
                        .primary)
                    Spacer()
                    if let project {
                        FollowButton(project: project)
                    } else if library.data.followsOnGitHub(author.login) {
                        GitHubFollowLink(author: author)
                    }
                }.padding(18).background(Color.paper)
                let featured = creator.project.map { original in
                    results.items.first { $0.id == original.id } ?? original
                }
                let items = ([featured].compactMap { $0 } + results.items).distinct()
                if items.isEmpty, results.receivedFirstPage, results.error == nil {
                    CompatUnavailableView("暂无公开项目", systemImage: "folder")
                }
                Waterfall(items: items)
                Pager(results: results)
            }
        }.background(Color.mist).navigationTitle("作者主页").navigationBarTitleDisplayMode(.inline)
            .task { await loadProjects() }
    }

    private func loadProjects() async {
        await results.start("user:\(author.login)", sort: "updated")
    }
}

struct GitHubFollowLink: View {
    let author: Account
    var body: some View {
        Link("GitHub 已关注", destination: author.profileURL)
            .font(.caption.weight(.medium)).foregroundStyle(.secondary)
            .padding(.vertical, 6).padding(.horizontal, 10).background(Color.mist, in: .capsule)
            .accessibilityHint("在 GitHub 查看作者或管理关注")
    }
}

struct FollowButton: View {
    @EnvironmentObject private var library: Library
    let project: Project
    private var active: Bool { library.data.follows(project) }
    var body: some View {
        if library.data.followsOnGitHub(project.author) {
            GitHubFollowLink(author: project.owner ?? Account(login: project.author))
        } else {
            Button {
                library.follow(project)
            } label: {
                Text(active ? "本机已关注" : (library.data.account == nil ? "关注作者" : "本机关注"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(active ? Color.secondary : Color.pop)
                    .padding(.vertical, 6).padding(.horizontal, 12)
                    .overlay(Capsule().stroke(active ? Color.secondary.opacity(0.45) : Color.pop, lineWidth: 1))
                    .padding(.vertical, 6)
            }.buttonStyle(.plain)
        }
    }
}

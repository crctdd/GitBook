import SwiftUI

struct AuthorAvatar: View {
    let author: Account
    let size: CGFloat
    var body: some View {
        ZStack {
            Color.mist
            Text(author.login.prefix(1).uppercased()).font(.system(size: size * 0.42, weight: .semibold))
            Picture(url: author.avatar, limit: 160)
        }.frame(width: size, height: size)
            .clipShape(.circle).overlay(Circle().stroke(.gray.opacity(0.14), lineWidth: 0.5))
            .accessibilityHidden(true)
    }
}

private struct ConnectFollowing: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "person.2.fill").font(.system(size: 31))
                .foregroundStyle(Color.pop).frame(width: 76, height: 76)
                .background(Color.pop.opacity(0.09), in: .circle)
            Text("看看你关注的作者").font(.title3.bold()).padding(.top, 6)
            Text("连接 GitHub 后，在这里查看你关注的作者和他们最近更新的公开项目。")
                .font(.subheadline).foregroundStyle(.secondary).lineSpacing(4)
                .multilineTextAlignment(.center).frame(maxWidth: 276)
            NavigationLink(destination: AccountPage()) {
                Text("去授权登录").font(.headline).padding(.horizontal, 24).padding(.vertical, 5)
            }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).padding(.top, 10)
        }.frame(maxWidth: .infinity).padding(.horizontal, 24).padding(.top, 90)
    }
}

private struct SyncStatus: View {
    @EnvironmentObject private var library: Library
    var body: some View {
        if library.data.account == nil {
            NavigationLink(destination: AccountPage()) {
                HStack {
                    Label("同步 GitHub 关注", systemImage: "person.2")
                    Spacer()
                    Text("去授权登录").foregroundStyle(Color.pop)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }.padding(16)
            }.buttonStyle(.plain).font(.subheadline).background(Color.paper)
        } else if let failure = library.followingError {
            VStack(spacing: 10) {
                Text(failure).multilineTextAlignment(.center).foregroundStyle(.secondary)
                HStack(spacing: 24) {
                    Button("重新同步") { Task { await library.syncFollowing() } }
                    NavigationLink(destination: AccountPage()) { Text("重新授权") }
                }.buttonStyle(.borderless)
            }.font(.subheadline).frame(maxWidth: .infinity).padding().background(Color.paper)
        } else if library.syncingFollowing || library.data.githubFollowing == nil {
            HStack {
                ProgressView().controlSize(.small)
                Text("正在同步 GitHub 关注…")
            }
            .font(.subheadline).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding()
        }
    }
}

struct FollowingList: View {
    @EnvironmentObject private var library: Library
    private var data: LibraryData { library.data }
    @State private var search = ""
    var body: some View {
        let authors = data.following
        let matches =
            search.trimmed.isEmpty
            ? authors : authors.filter { $0.login.localizedCaseInsensitiveContains(search.trimmed) }
        Group {
            if authors.isEmpty, data.account == nil {
                ScrollView { ConnectFollowing() }.background(Color.mist)
            } else {
                VStack(spacing: 0) {
                    SyncStatus()
                    List {
                        if authors.isEmpty, data.githubFollowing != nil,
                            !library.syncingFollowing, library.followingError == nil
                        {
                            CompatUnavailableView(
                                "还没有关注的作者", systemImage: "person.2",
                                description: Text("在 GitHub 关注作者，或在项目详情添加本机关注。"))
                                .listRowSeparator(.hidden)
                        }
                        ForEach(matches) { author in
                            let local = data.followed.contains(author.id)
                            let remote = data.followsOnGitHub(author.login)
                            CompatNavigationLink(value: Creator(author: author)) {
                                HStack(spacing: 12) {
                                    AuthorAvatar(author: author, size: 42)
                                    Text(author.login).font(.headline).lineLimit(1)
                                    Spacer()
                                    Text(remote ? (local ? "GitHub · 本机" : "GitHub") : "本机")
                                        .font(.caption).foregroundStyle(.secondary)
                                }.padding(.vertical, 3)
                            }.swipeActions {
                                if local {
                                    Button("取消本机关注", role: .destructive) {
                                        library.edit { $0.followed.removeAll { $0 == author.id } }
                                    }
                                }
                            }
                        }
                    }.listStyle(.plain)
                        .searchable(text: $search, prompt: "搜索关注的作者")
                        .overlay {
                            if matches.isEmpty, !search.trimmed.isEmpty {
                                CompatUnavailableView.search(text: search).allowsHitTesting(false)
                            }
                        }
                        .refreshable { await library.syncFollowing() }
                }
            }
        }.navigationTitle("关注的作者").navigationBarTitleDisplayMode(.inline)
    }
}

struct FollowingTimeline: View {
    @EnvironmentObject private var library: Library
    let reset: UUID
    let discover: () -> Void
    @ObservedObject var feed: FollowingProjects
    @State private var refreshing = false
    private var data: LibraryData { library.data }
    private var names: [String] { data.following.map(\.id) }
    private var projects: [Project] {
        let allowed = Set(names)
        let local = data.records.values.filter { data.follows($0) && $0.private != true }
            .sorted { ($0.pushed_at ?? "", $0.id) > ($1.pushed_at ?? "", $1.id) }
        let remote = feed.items.filter { allowed.contains($0.author.lowercased()) }
        let fresh = Dictionary(uniqueKeysWithValues: remote.map { ($0.id, $0) })
        return (local.map { fresh[$0.id] ?? $0 } + remote).distinct()
    }

    var body: some View {
        ScrollViewReader { proxy in
            RefreshableScrollView {
                refreshing = true
                defer { refreshing = false }
                await library.syncFollowing()
                guard !Task.isCancelled else { return }
                await FetchPolicy.refresh { await feed.reload(names) }
            } content: {
                VStack(spacing: 0) {
                    Color.clear.frame(height: 0).id("followingTop")
                    if names.isEmpty && data.account == nil {
                        ConnectFollowing()
                    } else {
                        SyncStatus()
                        if !names.isEmpty {
                            authorStrip
                            Waterfall(items: projects)
                            VStack(spacing: 0) {
                                if let error = feed.error {
                                    ErrorLine(message: error) { Task { await feed.retry() } }
                                } else if feed.loading {
                                    ProgressView("正在加载公开项目").font(.footnote).padding()
                                } else if feed.hasMore {
                                    Button("查看更多作者的项目") { Task { await feed.next() } }.font(.subheadline).padding()
                                } else if feed.hasLoaded && projects.isEmpty {
                                    CompatUnavailableView(
                                        "暂无公开项目", systemImage: "folder",
                                        description: Text("点上方头像查看作者主页。"))
                                } else if feed.hasLoaded {
                                    Text("已看完本次推荐").foregroundStyle(.secondary).font(.footnote)
                                }
                            }.frame(maxWidth: .infinity, minHeight: 58)

                        } else if data.githubFollowing != nil, !library.syncingFollowing,
                            library.followingError == nil
                        {
                            CompatUnavailableView {
                                Label("还没有关注的作者", systemImage: "person.2")
                            } description: {
                                Text("在 GitHub 关注作者，或在项目详情添加本机关注。")
                            } actions: {
                                Button("去发现", action: discover).buttonStyle(.borderedProminent)
                            }.padding(.top, 90)
                        }
                    }
                }
            }.background(Color.mist)
                .onChange(of: reset) { _ in withAnimation { proxy.scrollTo("followingTop", anchor: .top) } }
                .task(id: names) {
                    guard !refreshing else { return }
                    if feed.names != names || !feed.hasLoaded || feed.expired { await feed.reload(names) }
                }
        }
    }

    private var authorStrip: some View {
        VStack(spacing: 10) {
            CompatNavigationLink(value: Screen.following) {
                HStack {
                    Text("关注的作者").font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("全部 \(names.count)").font(.footnote).foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.secondary)
                }.padding(.horizontal, 16)
            }.buttonStyle(.plain)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 12) {
                    ForEach(data.following) { author in
                        CompatNavigationLink(value: Creator(author: author)) {
                            VStack(spacing: 5) {
                                AuthorAvatar(author: author, size: 46)
                                Text(author.login).font(.caption2).lineLimit(1).truncationMode(.tail)
                            }.frame(width: 60)
                        }.buttonStyle(.plain)
                    }
                }.padding(.horizontal, 10)
            }
        }.padding(.vertical, 12).background(Color.paper)
    }
}

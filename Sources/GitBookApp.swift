import SwiftUI

@main
struct GitBookApp: App {
    @State private var library: Library
    init() {
        #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--ui-tests") {
                let url = URL.temporaryDirectory.appending(path: "ui-tests.json")
                try? FileManager.default.removeItem(at: url)
                if ProcessInfo.processInfo.arguments.contains("--oauth-window-test")
                    || ProcessInfo.processInfo.arguments.contains("--web-fixture")
                {
                    _library = State(initialValue: Library(file: url, fetchFollowing: { [] }))
                } else if ProcessInfo.processInfo.arguments.contains("--following-fixture") {
                    let library = Library(file: url, fetchFollowing: { [Account(login: "LocalSend")] })
                    library.edit { $0.account = Account(login: "fixture") }
                    _library = State(initialValue: library)
                } else if ProcessInfo.processInfo.arguments.contains("--empty-following") {
                    let library = Library(file: url, fetchFollowing: { [] })
                    library.edit { $0.account = Account(login: "fixture") }
                    _library = State(initialValue: library)
                } else {
                    _library = State(initialValue: Library(file: url))
                }
                return
            }
        #endif
        _library = State(initialValue: Library())
    }
    var body: some Scene {
        WindowGroup {
            RootView().environment(library).tint(.pop).environment(\.locale, Locale(identifier: "zh_CN"))
        }
    }
}

enum Screen: Hashable {
    case search(String)
    case following, notes, history, likes, account, channels, preferences
}
struct Creator: Hashable {
    let author: Account
    let project: Project?
    init(project: Project) {
        self.project = project
        author = project.owner ?? Account(login: project.author)
    }
    init(author: Account) {
        self.author = author
        project = nil
    }
}
struct RepositoryScreen: Hashable {
    let project: Project
    let mode: String
}
struct ThreadScreen: Hashable {
    let project: Project
    let issue: Issue
}

enum SectionTab: String, CaseIterable {
    case home = "首页"
    case rank = "热榜"
    case add = "添加项目"
    case saved = "收藏"
    case profile = "我的"
    var icon: String {
        switch self {
        case .home: "house"
        case .rank: "flame"
        case .add: "plus"
        case .saved: "bookmark"
        case .profile: "person"
        }
    }
}

struct RootView: View {
    @AppStorage("appearance") private var appearance = 0
    @Environment(Library.self) private var library
    @State private var path = NavigationPath()
    @State private var tab = SectionTab.home
    @State private var opened: Set<SectionTab> = [.home]
    @State private var add = false
    @State private var reset = UUID()
    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                ZStack {
                    ForEach(SectionTab.allCases.filter { opened.contains($0) }, id: \.self) { item in
                        page(item).opacity(tab == item ? 1 : 0).allowsHitTesting(tab == item)
                            .accessibilityHidden(tab != item)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                bottom
            }
            .toolbarVisibility(.hidden, for: .navigationBar)
            .navigationDestination(for: Project.self) { project in ProjectDetail(original: project) }
            .navigationDestination(for: Screen.self) { screen in
                switch screen {
                case .search(let term): SearchPage(initial: term)
                case .account: AccountPage()
                case .following: FollowingList()
                case .channels: Interests()
                case .preferences: Preferences()
                default: CollectionList(screen: screen)
                }
            }
            .navigationDestination(for: Creator.self) { AuthorPage(creator: $0) }
            .navigationDestination(for: RepositoryScreen.self) {
                RepositoryPage(project: $0.project, initial: $0.mode)
            }
            .navigationDestination(for: ThreadScreen.self) { ThreadPage(project: $0.project, issue: $0.issue) }
        }
        .overlay(alignment: .bottom) {
            if let notice = CacheNotice.shared.text {
                Text(notice).font(.footnote.weight(.medium)).padding(.vertical, 10).padding(.horizontal, 16)
                    .background(.regularMaterial, in: .capsule).shadow(color: .black.opacity(0.08), radius: 5)
                    .padding(.bottom, 76).allowsHitTesting(false)
            }
        }
        .task(id: library.connectionID) { await library.syncFollowing(automatic: true) }
        .preferredColorScheme(appearance == 0 ? nil : appearance == 1 ? .light : .dark)
        .sheet(isPresented: $add) {
            ImportProject { project in
                add = false
                path.append(project)
            }.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
        .alert(
            "本地资料", isPresented: Binding(get: { library.failure != nil }, set: { if !$0 { library.failure = nil } })
        ) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(library.failure ?? "")
        }
    }

    @ViewBuilder private func page(_ item: SectionTab) -> some View {
        switch item {
        case .home: Home(reset: reset)
        case .rank: Rankings()
        case .saved: SavedPage()
        case .profile: ProfilePage()
        case .add: EmptyView()
        }
    }

    private var bottom: some View {
        HStack(spacing: 0) {
            ForEach(SectionTab.allCases, id: \.self) { item in
                Button {
                    if item == .add {
                        add = true
                    } else if item == .home && tab == .home {
                        reset = UUID()
                    } else {
                        opened.insert(item)
                        tab = item
                    }
                } label: {
                    Group {
                        if item == .add {
                            Image(systemName: "plus").font(.system(size: 23, weight: .semibold))
                                .foregroundStyle(.white).frame(width: 48, height: 35)
                                .background(Color.pop, in: .rect(cornerRadius: 12))
                        } else {
                            VStack(spacing: 3) {
                                Image(systemName: item.icon + (tab == item ? ".fill" : ""))
                                    .font(.system(size: 21, weight: .medium)).frame(height: 24)
                                Text(item.rawValue).font(
                                    .system(size: 11, weight: tab == item ? .semibold : .regular))
                            }.foregroundStyle(tab == item ? Color.pop : Color.primary.opacity(0.82))
                        }
                    }.frame(maxWidth: .infinity, minHeight: 53).contentShape(.rect)
                }.buttonStyle(Press()).accessibilityLabel(item.rawValue)
                    .accessibilityAddTraits(item == tab ? .isSelected : [])
            }
        }.padding(.horizontal, 3).background(Color.paper).sensoryFeedback(.selection, trigger: tab)
    }
}

struct PageBar<Title: View>: View {
    @ViewBuilder var title: () -> Title
    var body: some View {
        HStack(spacing: 0) {
            Menu {
                NavigationLink(value: Screen.channels) { Label("兴趣频道", systemImage: "slider.horizontal.3") }
                NavigationLink(value: Screen.following) { Label("我的关注", systemImage: "person.2") }
                NavigationLink(value: Screen.notes) { Label("私密笔记", systemImage: "lock.doc") }
                NavigationLink(value: Screen.history) { Label("浏览记录", systemImage: "clock") }
                NavigationLink(value: Screen.preferences) { Label("设置", systemImage: "gearshape") }
            } label: {
                Image(systemName: "line.3.horizontal").font(.system(size: 21, weight: .semibold)).frame(
                    width: 44, height: 44)
            }.accessibilityLabel("菜单")
            Spacer()
            title()
            Spacer()
            NavigationLink(value: Screen.search("")) {
                Image(systemName: "magnifyingglass").font(.system(size: 21, weight: .semibold)).frame(
                    width: 44, height: 44)
            }.accessibilityLabel("搜索")
        }.padding(.horizontal, 6).foregroundStyle(Color.primary).frame(minHeight: 46)
    }
}

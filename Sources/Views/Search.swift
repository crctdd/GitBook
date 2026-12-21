import SwiftUI

struct SearchPage: View {
    @EnvironmentObject private var library: Library
    let initial: String
    @State private var input = ""
    @State private var selection = ""
    @State private var sort = "综合"
    @State private var language = "全部语言"
    @FocusState private var focused: Bool
    @StateObject private var results = Results()
    private var matched: [Project] {
        Story.projects.filter { $0.matches(selection) && (language == "全部语言" || $0.language == language) }
    }
    private var items: [Project] {
        let fresh = Dictionary(uniqueKeysWithValues: results.items.map { ($0.id, $0) })
        let all = (matched.map { fresh[$0.id] ?? $0 } + results.items).distinct()
        switch sort {
        case "最多 Star": return all.sorted { ($0.stargazers_count ?? 0) > ($1.stargazers_count ?? 0) }
        case "最近更新": return all.sorted { ($0.pushed_at ?? "") > ($1.pushed_at ?? "") }
        default: return all
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索项目、作者或粘贴链接", text: $input)
                        .font(.subheadline).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .focused($focused).submitLabel(.search).onSubmit { search(input) }
                    if !input.isEmpty {
                        Button {
                            input = ""
                            selection = ""
                            focused = true
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }.accessibilityLabel("清空")
                    }
                }.padding(.horizontal, 12).frame(height: 41).background(Color.mist, in: .capsule)
                Button("搜索") { search(input) }.font(.subheadline.weight(.semibold))
            }.padding(.horizontal, 14).padding(.vertical, 9)
            if selection.isEmpty {
                hints
            } else {
                HStack {
                    filter(["综合", "最多 Star", "最近更新"], value: $sort)
                    filter(
                        [
                            "全部语言", "Swift", "Python", "TypeScript", "JavaScript", "Dart", "Go", "Rust", "Java",
                            "Kotlin", "C", "C++",
                        ], value: $language)
                    Spacer()
                }.padding(.horizontal, 16).padding(.bottom, 11)
                RefreshableScrollView {
                    await FetchPolicy.refresh { await loadResults() }
                } content: {
                    VStack(spacing: 0) {
                        if items.isEmpty && !results.loading && results.error == nil {
                            CompatUnavailableView.search(text: selection)
                        }
                        Waterfall(items: items)
                        Pager(results: results)
                    }
                }.background(Color.mist).id([selection, sort, language])
            }
        }
        .navigationTitle("搜索").navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if input.isEmpty && selection.isEmpty {
                if initial.isEmpty { focused = true } else { search(initial) }
            }
        }
        .task(id: selection + sort + language) {
            try? await Task.sleep(nanoseconds: 300_000_000)
            await loadResults()
        }
    }
    private func loadResults() async {
        guard !selection.isEmpty, !Task.isCancelled else { return }
        var query = Project.parse(selection).map { "repo:\($0)" } ?? Story.queries[selection] ?? selection
        if language != "全部语言" { query += " language:\(language)" }
        await results.start(query, sort: sort == "最多 Star" ? "stars" : sort == "最近更新" ? "updated" : "")
    }
    private func filter(_ options: [String], value: Binding<String>) -> some View {
        Menu {
            Picker(value.wrappedValue, selection: value) {
                ForEach(options, id: \.self) { Text($0).tag($0) }
            }
        } label: {
            HStack {
                Text(value.wrappedValue)
                Image(systemName: "chevron.down").font(.caption2)
            }
            .font(.subheadline).foregroundStyle(Color.primary)
        }
    }
    private var hints: some View {
        List {
            if !library.data.recentQueries.isEmpty {
                Section {
                    ForEach(library.data.recentQueries, id: \.self) { term in
                        Button {
                            search(term)
                        } label: {
                            Label(term, systemImage: "clock").lineLimit(1)
                        }
                    }
                } header: {
                    HStack {
                        Text("最近搜索")
                        Spacer()
                        Button("清空") { library.edit { $0.recentQueries = [] } }
                    }
                }
            }
            Section("试试这些项目") {
                ForEach(["LocalSend", "AI", "Excalidraw", "苹果", "Swift", "照片", "Rust"], id: \.self) { hint in
                    Button {
                        search(hint)
                    } label: {
                        Label(hint, systemImage: "arrow.up.right").foregroundStyle(.primary)
                    }
                }
            }
        }.listStyle(.plain)
    }
    private func search(_ term: String) {
        guard let key = term.nonempty else { return }
        focused = false
        input = key
        selection = key
        if library.data.rememberHistory {
            library.edit { $0.recentQueries = Array(([key] + $0.recentQueries).unique().prefix(8)) }
        }
    }
}

struct ImportProject: View {
    @EnvironmentObject private var library: Library
    let open: (Project) -> Void
    @State private var input = ""
    @State private var error: String?
    @State private var loading = false
    @FocusState private var focus: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("添加 GitHub 项目").font(.title2.bold())
            Text("输入仓库链接或「作者/仓库名」，保存到我的收藏。").foregroundStyle(.secondary).font(.subheadline)
            TextField("例如 localsend/localsend", text: $input)
                .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                .focused($focus).submitLabel(.go).onSubmit { submit() }
                .padding().background(Color.mist, in: .rect(cornerRadius: 14))
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            Button {
                submit()
            } label: {
                HStack {
                    if loading { ProgressView().tint(.white) }
                    Text("收藏并查看").font(.subheadline.weight(.semibold))
                }.frame(maxWidth: .infinity).padding(.vertical, 7)
            }.buttonStyle(.borderedProminent).disabled(input.trimmed.isEmpty || loading)
            Spacer()
        }.padding(24).padding(.top, 14)
    }
    private func submit() {
        guard !loading else { return }
        guard let slug = Project.parse(input) else {
            error = "请检查链接，例如 https://github.com/localsend/localsend"
            return
        }
        focus = false
        loading = true
        error = nil
        Task {
            defer { loading = false }
            do {
                let repo: Project
                if let local = Story.lookup[slug.lowercased()]?.project {
                    repo = local
                } else {
                    repo = try await GitHub.shared.repo(slug)
                }
                if !library.data.saved.contains(repo.id) { library.save(repo) }
                if library.data.saved.contains(repo.id) { open(repo) }
            } catch { self.error = error.userMessage }
        }
    }
}

struct Interests: View {
    @EnvironmentObject private var library: Library
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("选中感兴趣的频道，相关项目会优先出现在推荐里。").font(.subheadline).foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 80), spacing: 12)], spacing: 14) {
                    ForEach(Story.channels, id: \.self) { item in
                        let selected = library.data.interests.contains(item)
                        Button {
                            library.edit { data in
                                if selected {
                                    data.interests.removeAll { $0 == item }
                                } else {
                                    data.interests.append(item)
                                }
                                data.channels = (data.interests + Story.channels).unique()
                            }
                        } label: {
                            HStack(spacing: 3) {
                                if selected { Image(systemName: "checkmark").font(.caption) }
                                Text(item)
                            }.frame(maxWidth: .infinity, minHeight: 44).font(.subheadline.weight(.medium))
                                .foregroundStyle(selected ? Color.pop : .primary)
                                .background(selected ? Color.pop.opacity(0.1) : Color.mist, in: .capsule)
                        }.buttonStyle(.plain).accessibilityIdentifier("interest-" + item).accessibilityAddTraits(
                            selected ? .isSelected : [])
                    }
                }
                Button("恢复默认") {
                    library.edit {
                        $0.channels = Story.channels
                        $0.interests = []
                    }
                }
                .font(.subheadline)
            }.padding(20)
        }.navigationTitle("兴趣频道").navigationBarTitleDisplayMode(.inline)
    }
}

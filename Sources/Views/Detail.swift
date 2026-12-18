import SwiftUI
import Translation

struct ProjectDetail: View {
    let original: Project
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var fresh: Project?
    @State private var failure: String?
    @State private var pictures: [URL] = []
    @State private var writing = false
    @State private var translate = false
    @State private var starring: Bool?
    @State private var changing = false
    @State private var starError: String?
    @State private var confirmStar = false
    private var repo: Project { fresh ?? original }
    private var liked: Bool { library.data.liked.contains(repo.id) }
    private var saved: Bool { library.data.saved.contains(repo.id) }
    private var note: String? { library.data.notes[repo.id] }
    private var summary: String { repo.story?.body ?? repo.description ?? "" }
    private var photos: [URL] {
        let local = (repo.story?.images ?? []).compactMap(Resources.url)
        return !local.isEmpty ? local : (pictures.isEmpty ? [repo.preview].compactMap { $0 } : pictures)
    }

    var body: some View {
        VStack(spacing: 0) {
            top
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Gallery(urls: photos)
                        VStack(alignment: .leading, spacing: 16) {
                            intro
                            star
                            actions
                            Divider()
                            Discussion(project: repo).id("discussion")
                        }.padding(.horizontal, 17).padding(.top, 17).padding(.bottom, 35)
                    }
                }.refreshable {
                    await FetchPolicy.refresh {
                        await refresh()
                        if !changing { await loadStar() }
                    }
                }
                Divider()
                HStack(spacing: 0) {
                    Button {
                        withAnimation { scroll.scrollTo("discussion", anchor: .top) }
                    } label: {
                        Label("参与讨论…", systemImage: "pencil")
                            .font(.subheadline).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 13).frame(height: 37).background(Color.mist, in: .capsule)
                    }.buttonStyle(.plain).padding(.trailing, 8)
                    IconButton(liked ? "heart.fill" : "heart", liked ? "取消喜欢" : "喜欢", size: 22) { library.like(repo) }
                        .foregroundStyle(liked ? Color.pop : .primary)
                    IconButton(saved ? "bookmark.fill" : "bookmark", saved ? "取消收藏" : "收藏", size: 21) {
                        library.save(repo)
                    }
                    .foregroundStyle(saved ? Color.pop : .primary)
                    IconButton("bubble.left", "查看讨论") {
                        withAnimation { scroll.scrollTo("discussion", anchor: .top) }
                    }
                    share
                }.padding(.leading, 15).padding(.trailing, 7).padding(.vertical, 6)
                    .sensoryFeedback(.selection, trigger: saved).sensoryFeedback(.selection, trigger: liked)
            }
        }.toolbarVisibility(.hidden, for: .navigationBar)
            .task {
                if fresh == nil {
                    library.edit { $0.visit(repo) }
                    await refresh()
                }
            }
            .task(id: library.data.account?.login) { await loadStar() }
            .sheet(isPresented: $writing) { NoteEditor(project: repo) }
            .translationPresentation(isPresented: $translate, text: summary)
    }

    private var top: some View {
        HStack(spacing: 4) {
            IconButton("chevron.left", "返回", size: 19) { dismiss() }
            NavigationLink(value: Creator(project: repo)) {
                HStack(spacing: 8) {
                    Avatar(project: repo, size: 30)
                    Text(repo.name).font(.system(size: 16, weight: .bold)).lineLimit(1).minimumScaleFactor(0.8)
                }
            }.buttonStyle(.plain)
            Spacer(minLength: 1)
            FollowButton(project: repo)
            share
        }.padding(.trailing, 5).padding(.vertical, 3)
    }
    private var share: some View {
        ShareLink(item: repo.web, subject: Text(repo.name)) {
            Image(systemName: "square.and.arrow.up").font(.system(size: 20, weight: .medium))
                .frame(width: 44, height: 44)
        }.foregroundStyle(Color.primary).accessibilityLabel("分享项目")
    }
    @ViewBuilder private var intro: some View {
        Text(repo.story?.title ?? repo.name).font(.title3.bold()).lineSpacing(4).textSelection(.enabled)
        if !summary.isEmpty {
            Text(summary).font(.body).lineSpacing(7).textSelection(.enabled)
            if repo.story == nil {
                Button("翻译简介", systemImage: "translate") { translate = true }.font(.subheadline).tint(.blue)
            }
        }
        if !repo.tags.isEmpty {
            TagWrap {
                ForEach(repo.tags, id: \.self) { tag in
                    NavigationLink(value: Screen.search(tag)) {
                        Text("#" + tag).font(.subheadline.weight(.medium)).foregroundStyle(Color.blue)
                            .lineLimit(1)
                    }
                }
            }
        }
        HStack(spacing: 12) {
            if let lang = repo.language { Label(lang, systemImage: "chevron.left.forwardslash.chevron.right") }
            if let license = repo.licenseText { Label(license, systemImage: "scale.3d") }
            if let forks = repo.forks_count { Label(forks.stars, systemImage: "arrow.triangle.branch") }
        }.font(.caption).foregroundStyle(.secondary)
    }

    private var star: some View {
        VStack(alignment: .leading, spacing: 7) {
            Group {
                if library.data.account == nil {
                    NavigationLink(value: Screen.account) { starLabel }
                } else {
                    Button {
                        if starring == nil { Task { await loadStar() } } else { confirmStar = true }
                    } label: {
                        starLabel
                    }.disabled(changing)
                }
            }.buttonStyle(.plain)
            if let starError { Text(starError).font(.caption).foregroundStyle(Color.pop) }
        }.confirmationDialog(
            starring == true ? "在 GitHub 取消标星？" : "在 GitHub 标星 \(repo.full_name)？",
            isPresented: $confirmStar, titleVisibility: .visible
        ) {
            Button(starring == true ? "取消 Star" : "确认 Star") { Task { await changeStar() } }
        }
    }
    private var starLabel: some View {
        HStack {
            Text(starring == true ? "已在 GitHub 标星" : "GitHub Star").font(.headline)
            Spacer()
            if changing { ProgressView() }
            Image(systemName: starring == true ? "star.fill" : "star").foregroundStyle(
                starring == true ? .orange : .secondary
            ).font(.title3)
            Text(repo.stargazers_count?.stars ?? "—").font(.headline)
        }.padding(.horizontal, 18).frame(height: 51).background(Color.mist, in: .rect(cornerRadius: 16))
            .contentShape(.rect)
    }
    private var actions: some View {
        VStack(alignment: .leading, spacing: 0) {
            NavigationLink(value: RepositoryScreen(project: repo, mode: "源码")) {
                action("chevron.left.forwardslash.chevron.right", "浏览源码与动态")
            }.buttonStyle(.plain)
            NavigationLink(value: RepositoryScreen(project: repo, mode: "README")) {
                action("book", "阅读 README")
            }.buttonStyle(.plain)
            Link(destination: repo.web) { action("arrow.up.right.square", "查看 GitHub 仓库") }.tint(.blue)
            Text(repo.full_name + (repo.date.isEmpty ? "" : "  ·  更新于 \(repo.date)"))
                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled).padding(.bottom, 8)
            if let failure {
                Button {
                    Task { await refresh() }
                } label: {
                    Label(failure + "  重试", systemImage: "arrow.clockwise").font(.caption)
                }.padding(.bottom, 8)
            }
            Button {
                writing = true
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    action("lock", note == nil ? "写私人笔记" : "编辑私人笔记")
                    if let note {
                        Text(note).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                            .privacySensitive()
                    }
                }
            }.buttonStyle(.plain)
        }
    }
    private func action(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).frame(width: 21)
            Text(text).font(.subheadline.weight(.semibold))
            Spacer()
            Image(systemName: "chevron.right").foregroundStyle(.tertiary).font(.caption)
        }.frame(minHeight: 43).contentShape(.rect)
    }
    private func refresh() async {
        do {
            let updated: Project
            if FetchPolicy.mode != .manual, let recent = await GitHub.shared.recent(repo.id) {
                updated = recent
            } else {
                updated = try await GitHub.shared.repo(repo.full_name)
            }
            guard !Task.isCancelled else { return }
            fresh = updated
            failure = nil
            library.edit { $0.update(updated) }
            if updated.private != true, updated.story?.images.isEmpty != false,
                pictures.isEmpty || FetchPolicy.mode == .manual,
                let data = try? await GitHub.shared.file(updated)
            {
                pictures = Readme.previewImages(String(decoding: data.prefix(300_000), as: UTF8.self), in: updated)
            }
        } catch { if !Task.isCancelled { failure = error.userMessage } }
    }
    private func loadStar() async {
        starError = nil
        starring = nil
        guard library.data.account != nil else { return }
        changing = true
        defer { changing = false }
        do { starring = try await GitHub.shared.star(repo) } catch {
            if !Task.isCancelled { starError = error.userMessage }
        }
    }
    private func changeStar() async {
        guard let previous = starring else { return }
        changing = true
        starError = nil
        defer { changing = false }
        do {
            starring = try await GitHub.shared.star(repo, change: !previous)
            var copy = repo
            if let count = copy.stargazers_count { copy.stargazers_count = max(0, count + (previous ? -1 : 1)) }
            fresh = copy
            library.didChangeStar(copy)
        } catch { starError = error.userMessage }
    }
}

struct TagWrap: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        layout(width: proposal.width ?? 350, subviews: subviews, origin: nil)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        _ = layout(width: bounds.width, subviews: subviews, origin: bounds.origin)
    }
    private func layout(width: CGFloat, subviews: Subviews, origin: CGPoint?) -> CGSize {
        var x: CGFloat = 0
        var y: CGFloat = 0
        var line: CGFloat = 0
        for item in subviews {
            let size = item.sizeThatFits(.init(width: width, height: nil))
            if x > 0 && x + size.width > width {
                x = 0
                y += line + 10
                line = 0
            }
            if let origin { item.place(at: .init(x: origin.x + x, y: origin.y + y), proposal: .init(size)) }
            x += size.width + 10
            line = max(line, size.height)
        }
        return .init(width: width, height: y + line)
    }
}

struct NoteEditor: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    let project: Project
    @State private var draft = ""
    @State private var deleting = false
    @State private var failed = false
    @FocusState private var focused: Bool
    private var old: String? { library.data.notes[project.id] }
    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                Label("仅保存在本机 · \(project.name)", systemImage: "lock.fill").font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $draft).focused($focused).privacySensitive().accessibilityLabel("笔记内容")
                if failed { Text("保存失败，请重试。").foregroundStyle(.red) }
                if old != nil { Button("删除笔记", role: .destructive) { deleting = true } }
            }.padding().navigationTitle("私人笔记").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") { save(draft.trimmed) }.disabled(draft.trimmed.isEmpty)
                    }
                }
                .onAppear {
                    draft = old ?? ""
                    focused = true
                }
                .interactiveDismissDisabled(draft != (old ?? ""))
                .confirmationDialog("删除这条笔记？", isPresented: $deleting, titleVisibility: .visible) {
                    Button("删除", role: .destructive) { save(nil) }
                }
        }
    }
    private func save(_ text: String?) {
        if library.edit({
            $0.update(project)
            $0.notes[project.id] = text
        }) {
            dismiss()
        } else {
            failed = true
        }
    }
}

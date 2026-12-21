import SwiftUI
import Translation

enum Readme {
    static func imageMatches(in text: String) -> [(String?, String?)] {
        let pattern = #"!\[[^\]]*\]\(([^)\n]+)\)|<img[^>]*?src=["']([^"']+)["']"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: range).map { match in
            func value(_ index: Int) -> String? {
                guard match.range(at: index).location != NSNotFound,
                    let range = Range(match.range(at: index), in: text)
                else { return nil }
                return String(text[range])
            }
            return (value(1), value(2))
        }
    }

    static func previewImages(_ text: String, in project: Project) -> [URL] {
        let base = URL(string: "https://raw.githubusercontent.com")!.appendingPathComponent(project.full_name)
            .appendingPathComponent(project.default_branch ?? "HEAD")
        let candidates = Readme.imageMatches(in: text)
        var urls: [URL] = []
        for match in candidates {
            guard let path = match.0 ?? match.1 else { continue }
            var raw = String(path).trimmed
            if raw.hasPrefix("https://github.com/") && raw.contains("/blob/") {
                raw = raw.replacingOccurrences(of: "https://github.com/", with: "https://raw.githubusercontent.com/")
                    .replacingOccurrences(of: "/blob/", with: "/")
            }
            let lower = raw.lowercased()
            guard
                ![
                    "badge", "shield", "logo", "icon", "sponsor", "discord", "workflow", "opencollective", ".svg",
                    "avatar", "telegram",
                ].contains(where: lower.contains),
                let url = URL(string: raw, relativeTo: base)?.absoluteURL, url.scheme == "https",
                let host = url.host?.lowercased(), host == "github.com" || host.hasSuffix(".githubusercontent.com"),
                ["png", "jpeg", "jpg", "gif", "webp"].contains(url.pathExtension.lowercased())
                    || lower.contains("/assets/")
            else { continue }
            if !urls.contains(url) { urls.append(url) }
            if urls.count == 6 { break }
        }
        return urls
    }
}

struct RepositoryPage: View {
    let project: Project
    let initial: String
    @State private var mode = ""
    var body: some View {
        VStack(spacing: 0) {
            Segment(options: ["README", "源码", "动态"], selected: $mode)
            switch mode {
            case "源码": FileList(project: project, path: "")
            case "动态": Commits(project: project)
            case "README": FileReader(project: project, file: nil)
            default: Spacer()
            }
        }
        .onAppear { if mode.isEmpty { mode = initial } }
        .navigationTitle(project.name).navigationBarTitleDisplayMode(.inline)
    }
}

struct FileList: View {
    let project: Project
    let path: String
    @State private var files: [RepoFile] = []
    @State private var loading = true
    @State private var message: String?
    @State private var term = ""
    private var shown: [RepoFile] {
        term.isEmpty ? files : files.filter { $0.name.localizedCaseInsensitiveContains(term) }
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(project.default_branch ?? "HEAD", systemImage: "arrow.triangle.branch").font(
                    .caption.weight(.medium))
                Text("/" + path).foregroundStyle(.secondary).font(.caption).lineLimit(1).truncationMode(.head)
                Spacer()
                Text("\(shown.count) 项").font(.caption).foregroundStyle(.secondary)
            }.padding(.horizontal, 18).padding(.vertical, 12)
            if files.count >= 8 {
                TextField("筛选本层文件", text: $term).font(.subheadline).textInputAutocapitalization(.never)
                    .autocorrectionDisabled().padding(10).background(Color.mist, in: .rect(cornerRadius: 12)).padding(
                        .horizontal, 15)
            }
            List {
                if let message {
                    ErrorLine(message: message) { Task { await FetchPolicy.refresh { await load() } } }
                } else if loading && files.isEmpty {
                    ProgressView().padding()
                } else if shown.isEmpty {
                    CompatUnavailableView("未找到文件", systemImage: "folder").listRowSeparator(.hidden)
                }
                ForEach(shown) { file in
                    NavigationLink(destination: Group {
                        if file.folder {
                            FileList(project: project, path: file.path)
                        } else {
                            FileReader(project: project, file: file)
                        }
                    }) {
                        HStack(spacing: 12) {
                            Image(systemName: file.folder ? "folder.fill" : file.image ? "photo" : "doc.text")
                                .foregroundStyle(file.folder ? Color.blue : Color.secondary).frame(width: 21)
                            Text(file.name).font(.subheadline).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            if !file.folder {
                                Text(file.size.formatted(.byteCount(style: .file))).font(.caption2).foregroundStyle(
                                    .secondary)
                            }
                        }.padding(.vertical, 4)
                    }
                }
            }.listStyle(.plain).refreshable {
                await FetchPolicy.refresh { await load() }
            }
        }.task { if files.isEmpty { await load() } }
    }
    private func load() async {
        loading = true
        message = nil
        defer { loading = false }
        do {
            let result: [RepoFile] = try await GitHub.shared.get(
                "repos/\(project.full_name)/contents" + (path.isEmpty ? "" : "/\(path)"))
            files = result.sorted {
                $0.folder == $1.folder ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : $0.folder
            }
        } catch { if !Task.isCancelled { message = error.userMessage } }
    }
}

struct FileReader: View {
    let project: Project
    let file: RepoFile?
    @State private var content = ""
    @State private var image: UIImage?
    @State private var message: String?
    @State private var loading = false
    @State private var loaded = false
    @State private var translate = false
    @State private var wrap = false
    @State private var textSize = 13.0
    @State private var rendered: AttributedString?
    @State private var source = false
    private var markdown: Bool { file == nil || file?.name.lowercased().hasSuffix(".md") == true }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 15) {
                if !content.isEmpty {
                    if markdown {
                        Button(source ? "阅读" : "原文") { source.toggle() }
                        Button("翻译", systemImage: "translate") { translate = true }
                    }
                    if source || !markdown {
                        Button(wrap ? "横向滚动" : "自动换行") { wrap.toggle() }
                        Menu("字号") {
                            ForEach([11.0, 13.0, 16.0, 19.0], id: \.self) { v in Button("\(Int(v))") { textSize = v }
                            }
                        }
                    }
                }
                Spacer()
                if image != nil {
                    IconButton("arrow.clockwise", "刷新文件", size: 17) {
                        Task { await FetchPolicy.refresh { await load() } }
                    }.disabled(loading)
                }
                Link(
                    "GitHub ↗",
                    destination: file?.html_url
                        ?? project.web.appendingPathComponent("blob/\(project.default_branch ?? "HEAD")/README.md"))
            }.font(.subheadline).padding(.horizontal, 18).frame(height: 44)
            Divider()
            if let image {
                if let message {
                    ErrorLine(message: message) { Task { await FetchPolicy.refresh { await load() } } }
                }
                PinchView(image: image)
            } else {
                RefreshableScrollView(axes: wrap || (markdown && !source) ? .vertical : [.vertical, .horizontal]) {
                    await FetchPolicy.refresh { await load() }
                } content: {
                    VStack(spacing: 0) {
                        if let message {
                            ErrorLine(message: message) { Task { await FetchPolicy.refresh { await load() } } }
                        } else if !loaded {
                            ProgressView().padding()
                        }
                        if let rendered, !source {
                            Text(rendered).font(.body).lineSpacing(5).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(17)
                        } else if loaded, !content.isEmpty {
                            Text(verbatim: content).font(.system(size: textSize, design: .monospaced))
                                .textSelection(.enabled).lineSpacing(4)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                        }
                    }
                }.environment(
                    \.openURL,
                    OpenURLAction { url in
                        guard url.scheme == "https" || url.scheme == "http" else { return .discarded }
                        return .systemAction
                    }).background(rendered != nil && !source ? Color.paper : Color.mist)
            }
        }.task { if !loaded { await load() } }
            .systemTranslation(isPresented: $translate, text: String(content.prefix(8000)))
    }
    private func load() async {
        guard !loading else { return }
        message = nil
        loading = true
        defer { loading = false }
        if let file, file.size > (file.image ? 8_000_000 : 400_000) {
            message = "文件较大，请在 GitHub 查看。"
            return
        }
        do {
            let data = try await GitHub.shared.file(project, path: file?.path)
            try Task.checkCancellation()
            if file?.image == true, let photo = UIImage(data: data) {
                image = photo
                loaded = true
                return
            }
            guard let string = String(data: data, encoding: .utf8), !string.contains("\0") else {
                message = "暂不支持此文件的预览，请在 GitHub 查看。"
                return
            }
            var next = String(string.prefix(200_000))
            if string.count > next.count { next += "\n\n… 已截断，完整内容请在 GitHub 查看。" }
            let newRendered = markdown ? await Self.render(next, project: project) : nil
            try Task.checkCancellation()
            content = next
            rendered = newRendered
            loaded = true
        } catch { if !Task.isCancelled { message = error.userMessage } }
    }
    nonisolated private static func render(_ text: String, project: Project) async -> AttributedString {
        let clean = text
            .replacingOccurrences(of: "<[^>\n]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "!\\[[^\\]]*\\]\\([^\\n)]*\\)", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\n{3,}", with: "\\n\\n", options: .regularExpression).trimmed
        return
            (try? AttributedString(
                markdown: clean, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace),
                baseURL: project.web.appendingPathComponent("blob/\(project.default_branch ?? "HEAD")")))
            ?? AttributedString(clean)
    }
}

struct Commits: View {
    let project: Project
    @State private var values: [Commit] = []
    @State private var failure: String?
    @State private var loading = true
    var body: some View {
        List {
            Section("最近提交") {
                if loading && values.isEmpty {
                    ProgressView()
                } else if let failure {
                    ErrorLine(message: failure) { Task { await FetchPolicy.refresh { await load() } } }
                }
                ForEach(values) { entry in
                    Link(destination: entry.html_url) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(String(entry.commit.message.split(separator: "\n").first ?? "")).font(
                                .subheadline.weight(.medium)
                            ).lineLimit(4)
                            HStack {
                                Text(entry.commit.author?.name ?? "GitHub")
                                Text(String((entry.commit.author?.date ?? "").prefix(10)))
                                Spacer()
                                Text(entry.sha.prefix(7)).font(.system(.caption, design: .monospaced)).foregroundStyle(.blue)
                            }.font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 6)
                    }.foregroundStyle(Color.primary)
                }
            }
        }.listStyle(.plain).task { if values.isEmpty { await load() } }.refreshable {
            await FetchPolicy.refresh { await load() }
        }
    }
    private func load() async {
        failure = nil
        loading = true
        defer { loading = false }
        do { values = try await GitHub.shared.get("repos/\(project.full_name)/commits") } catch {
            if !Task.isCancelled { failure = error.userMessage }
        }
    }
}

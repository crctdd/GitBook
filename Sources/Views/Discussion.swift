import SwiftUI

@MainActor
final class ProjectDiscussion: ObservableObject {
    @Published private(set) var issues: [Issue] = []
    @Published private(set) var loading = false
    @Published private(set) var failure: String?
    private(set) var loaded = false

    func load(_ project: Project) async {
        guard project.has_issues != false, !loading else { return }
        loading = true
        failure = nil
        defer { loading = false }
        do {
            let page: [Issue] = try await GitHub.shared.get(
                "repos/\(project.full_name)/issues", ["sort": "updated", "state": "open"])
            try Task.checkCancellation()
            loaded = true
            issues = page.filter { $0.pull_request == nil }
        } catch { if !Task.isCancelled { failure = error.userMessage } }
    }
}

struct Discussion: View {
    let project: Project
    @ObservedObject var model: ProjectDiscussion
    @State private var expanded = false
    var body: some View {
        let issues = model.issues
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("项目讨论").font(.headline)
                Text("GitHub Issues").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if project.has_issues != false {
                    IconButton("arrow.clockwise", "刷新讨论", size: 16) {
                        Task { await FetchPolicy.refresh { await load() } }
                    }.disabled(model.loading)
                }
            }
            if project.has_issues == false {
                Text("此仓库未开启 Issues。").font(.subheadline).foregroundStyle(.secondary)
            } else if model.loading && issues.isEmpty {
                ProgressView().frame(maxWidth: .infinity).padding()
            } else if let failure = model.failure {
                ErrorLine(message: failure) { Task { await FetchPolicy.refresh { await load() } } }
            } else if issues.isEmpty {
                Text("最近没有开放的议题。").foregroundStyle(.secondary).font(.subheadline)
            } else {
                ForEach(issues.prefix(expanded ? 30 : 4)) { issue in
                    CompatNavigationLink(value: ThreadScreen(project: project, issue: issue)) {
                        VStack(alignment: .leading, spacing: 7) {
                            Text(issue.title).font(.subheadline.weight(.medium)).multilineTextAlignment(.leading)
                                .lineLimit(3)
                            HStack {
                                Image(systemName: "circle.circle").foregroundStyle(.green)
                                Text("#\(String(issue.number))  ·  \(issue.user?.login ?? "GitHub")")
                                Spacer()
                                Label(String(issue.comments), systemImage: "bubble.left")
                            }.font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 4).contentShape(.rect)
                    }.buttonStyle(.plain)
                    Divider()
                }
                if issues.count > 4 { Button(expanded ? "收起议题" : "展开更多议题") { expanded.toggle() }.font(.subheadline) }
            }
            if project.has_issues != false {
                Link("前往 GitHub 查看全部议题 ↗", destination: project.web.appendingPathComponent("issues"))
                    .font(.footnote).foregroundStyle(.blue)
            }
        }
        .task {
            if !model.loaded && model.failure == nil { await load() }
        }
    }
    private func load() async {
        await model.load(project)
    }
}

struct ThreadPage: View {
    @EnvironmentObject private var library: Library
    let project: Project
    let issue: Issue
    @State private var replies: [Comment] = []
    @State private var draft = ""
    @State private var loading = false
    @State private var sending = false
    @State private var confirm = false
    @State private var loadError: String?
    @State private var failedRefresh = false
    @State private var sendError: String?
    @State private var page = 1
    @State private var more = false
    @FocusState private var focus: Bool
    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                RefreshableScrollView {
                    await FetchPolicy.refresh { await load(refresh: true) }
                } content: {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        Text(issue.title).font(.title3.bold())
                        if let owner = issue.user {
                            Text(owner.login).font(.subheadline.bold()).foregroundStyle(.secondary)
                        }
                        Text(String((issue.body ?? "").prefix(14000))).font(.subheadline).lineSpacing(5)
                            .textSelection(.enabled)
                        Link("在 GitHub 打开 ↗", destination: issue.html_url).font(.footnote).tint(.blue)
                        Divider()
                        Text("评论").font(.headline)
                        ForEach(replies) { reply in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 8) {
                                    Picture(url: reply.user?.avatar_url.flatMap(URL.init(string:)), limit: 80)
                                        .frame(width: 26, height: 26).clipShape(.circle)
                                    Text(reply.user?.login ?? "GitHub").font(.subheadline.bold())
                                    Spacer()
                                    Link(String(reply.created_at.prefix(10)), destination: reply.html_url).font(
                                        .caption
                                    ).tint(.secondary)
                                }
                                Text(reply.body).font(.subheadline).lineSpacing(4).textSelection(.enabled)
                                Divider()
                            }.id(reply.id)
                        }
                        if loading {
                            ProgressView()
                        } else if let loadError {
                            ErrorLine(message: loadError) {
                                Task { await FetchPolicy.refresh { await load(refresh: failedRefresh) } }
                            }
                        } else if more {
                            Button("加载更多评论") { Task { await FetchPolicy.refresh { await load() } } }
                        } else if replies.isEmpty {
                            Text("还没有评论").font(.subheadline).foregroundStyle(.secondary)
                        }
                    }.padding(17)
                }
                    .onChange(of: sending) { _ in
                        if !sending && sendError == nil, let last = replies.last {
                            withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                        }
                    }
            }
            Divider()
            if issue.locked || project.archived == true {
                Text("议题已锁定或仓库已归档").font(.caption).padding()
            } else if library.data.account == nil {
                NavigationLink(destination: AccountPage()) { Text("连接 GitHub 后发表评论") }.font(.subheadline.bold()).padding()
            } else {
                if let sendError { Text(sendError).foregroundStyle(.red).font(.caption).padding(.horizontal) }
                HStack {
                    TextField("公开回复议题…", text: $draft)
                        .focused($focus).padding(10).background(Color.mist, in: .rect(cornerRadius: 15))
                    Button("发送") {
                        focus = false
                        confirm = true
                    }
                    .disabled(draft.trimmed.isEmpty || sending || more || loading)
                }.padding(12).disabled(sending)
            }
        }.navigationTitle("#\(String(issue.number))").navigationBarTitleDisplayMode(.inline)
            .task { if replies.isEmpty { await load() } }
            .confirmationDialog(
                "以 @\(library.data.account?.login ?? "") 的身份公开回复 \(project.full_name) #\(String(issue.number))？",
                isPresented: $confirm, titleVisibility: .visible
            ) {
                Button("发布到 GitHub") { Task { await send() } }
            }
    }
    private func load(refresh: Bool = false) async {
        guard !loading else { return }
        let requested = refresh ? 1 : page
        loading = true
        loadError = nil
        defer { loading = false }
        do {
            let batch: [Comment] = try await GitHub.shared.get(
                "repos/\(project.full_name)/issues/\(issue.number)/comments", ["page": String(requested)])
            try Task.checkCancellation()
            var seen = Set<Int>()
            replies = ((refresh ? [] : replies) + batch).filter { seen.insert($0.id).inserted }
            more = batch.count == 30
            page = requested + 1
        } catch {
            if !Task.isCancelled {
                failedRefresh = refresh
                loadError = error.userMessage
            }
        }
    }
    private func send() async {
        sending = true
        sendError = nil
        defer { sending = false }
        do {
            let comment = try await GitHub.shared.reply(draft.trimmed, to: issue, in: project)
            if !replies.contains(where: { $0.id == comment.id }) { replies.append(comment) }
            draft = ""
        } catch { sendError = error.userMessage + " 请核对议题后再试，避免重复发送。" }
    }
}

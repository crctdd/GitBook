import SwiftUI

struct CacheSettings: View {
    @State private var api = CacheReport()
    @State private var images = CacheReport()
    @State private var confirm = false
    @State private var clearing = false

    private func size(_ count: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
    }
    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 14) {
                    Text(size(api.bytes + images.bytes)).font(.title.bold().monospacedDigit())
                    GeometryReader { geometry in
                        HStack(spacing: 0) {
                            Color.pop.frame(width: geometry.size.width * CGFloat(images.bytes) / 250_000_000)
                            Color.blue.frame(width: geometry.size.width * CGFloat(api.bytes) / 250_000_000)
                            Color.mist
                        }.clipShape(.capsule)
                    }.frame(height: 9)
                    Text("最多使用 250 MB，空间不足时优先清理较少使用的缓存。")
                        .font(.footnote).foregroundStyle(.secondary)
                }.padding(.vertical, 8)
                CompatLabeledContent {
                    Text(size(images.bytes))
                } label: {
                    Label("图片与头像", systemImage: "photo").foregroundStyle(Color.pop)
                }
                CompatLabeledContent {
                    Text(size(api.bytes))
                } label: {
                    Label("项目与榜单", systemImage: "doc.text").foregroundStyle(.blue)
                }
                Button("清除缓存", role: .destructive) { confirm = true }.disabled(clearing)
            } footer: {
                Text("清理不会退出登录，也不会删除收藏、喜欢、关注、历史和笔记。已打开的页面可继续阅读。")
            }
            Section {
                CompatLabeledContent("联网请求", value: "\(api.requests)")
                CompatLabeledContent("读取本地缓存", value: "\(api.hits)")
                CompatLabeledContent("合并重复请求", value: "\(api.merged)")
                CompatLabeledContent("内容未变化", value: "\(api.unchanged)")
                CompatLabeledContent("复用过期缓存", value: "\(api.stale)")
                CompatLabeledContent("触发限流保护", value: "\(api.throttled)")
                if let remaining = api.search { CompatLabeledContent("搜索剩余额度", value: "\(remaining)") }
                if let remaining = api.core { CompatLabeledContent("常规剩余额度", value: "\(remaining)") }
            } header: {
                Text("本次运行 · 数据请求")
            } footer: {
                Text("统计只保存在内存中，含榜单数据，不含图片和登录请求。额度取自 GitHub 最近返回的响应，实际剩余量可能变化。")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("缓存管理").navigationBarTitleDisplayMode(.inline)
        .task { await update() }
        .refreshable { await update() }
        .confirmationDialog("清除本机缓存？", isPresented: $confirm, titleVisibility: .visible) {
            Button("确认清除", role: .destructive) {
                clearing = true
                Task {
                    await GitHub.shared.clearCache()
                    await Thumbnails.shared.clear()
                    await update()
                    clearing = false
                }
            }
        }
    }
    private func update() async {
        api = await ResponseCache.api.report()
        images = await ResponseCache.images.report()
    }
}

struct PrivacyOverview: View {
    var body: some View {
        List {
            Section("保存在这台设备上") {
                Text(
                    "GitBook 是由 zhulin025 开发的独立客户端。喜欢、收藏、私人笔记、本机关注、兴趣偏好和历史记录保存在应用内。你可以关闭历史记录、删除笔记或清理缓存。系统备份可能包含这些本机资料。"
                )
            }
            Section("访问第三方服务") {
                Text(
                    "浏览、搜索、查看图片或下载源码时，应用直接向 GitHub 及其内容分发服务请求数据。查询可能包含搜索词、作者名、仓库名或文件路径。涨星榜会向 ClickHouse 的公开服务查询统计。服务提供方可收到 IP 地址等网络信息。"
                )
                Link(
                    "GitHub 隐私声明",
                    destination: URL(
                        string:
                            "https://docs.github.com/site-policy/privacy-policies/github-general-privacy-statement")!)
                Link("ClickHouse 隐私政策", destination: URL(string: "https://clickhouse.com/legal/privacy-policy")!)
            }
            Section("GitHub 登录与公开操作") {
                Text("登录可选。个人访问和续期凭据保存在此设备的钥匙串。连接后会同步关注，并可查看 Star。确认标星或回复后，相关内容会发送到 GitHub 并可能公开。断开连接可移除本机凭据和同步的作者。")
                Link("在 GitHub 撤销授权", destination: URL(string: "https://github.com/settings/applications")!)
            }
            Section("联系我们") {
                Text("GitBook 无自建账号服务，不接入广告或跨应用追踪。请求次数统计只保存在本机内存中。")
                Link("开发者 zhulin025", destination: URL(string: "https://github.com/zhulin025")!)
            }
        }.navigationTitle("隐私与数据使用").navigationBarTitleDisplayMode(.inline)
    }
}

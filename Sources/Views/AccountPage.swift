import SwiftUI
import UniformTypeIdentifiers

struct AccountPage: View {
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var login = GitHubSignIn.appLogin()
    @State private var showDevice = false
    @State private var logout = false
    @State private var disconnecting = false
    @State private var disconnectFailure: String?
    private var account: Account? { library.data.account }

    private var usesReynard: Bool {
        #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--test-reynard") { return true }
        #endif
        if #available(iOS 16, *) { return false }
        return true
    }

    private var useWebLogin: Bool { !usesReynard && login.supportsWebLogin }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 20) {
                    switch login.phase {
                    case .idle: intro
                    case .web: progress("请在 GitHub 窗口中确认登录…")
                    case .exchanging: progress("正在完成 GitHub 授权…")
                    case .requesting: progress("正在获取 GitHub 授权码…")
                    case .code:
                        if let code = login.challenge { waiting(code) }
                    case .verifying: progress("GitHub 已授权，正在读取账号…")
                    case .retryVerification:
                        Label("GitHub 已授权", systemImage: "checkmark.shield.fill")
                            .font(.title2.bold()).foregroundStyle(.green)
                    case .connected:
                        Label("已连接 @\(account?.login ?? "")", systemImage: "checkmark.circle.fill")
                            .font(.title2.bold()).foregroundStyle(.green).padding(.top, 72)
                    }
                    if login.phase != .code, let message = login.phase == .idle ? disconnectFailure : login.message {
                        Text(message).font(.subheadline)
                            .foregroundStyle(Color.red)
                            .multilineTextAlignment(.center)
                    }
                    if login.phase == .retryVerification {
                        primaryButton("重试读取账号", symbol: "arrow.clockwise") {
                            login.retryVerification(in: library)
                        }
                    }
                    if login.phase == .idle {
                        if account != nil && !disconnecting {
                            Button("断开 GitHub 连接", role: .destructive) { logout = true }
                            Link(
                                "管理 GitHub 已授权的应用",
                                destination: URL(string: "https://github.com/settings/applications")!
                            )
                            .font(.footnote)
                        }
                        Text(account == nil ? "不登录也能浏览公开项目，收藏和笔记保存在本机。" : "断开连接会移除本机登录凭据，保留你的收藏和笔记。")
                            .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    } else if login.phase != .connected {
                        Button(login.phase == .retryVerification ? "重新开始" : "取消授权") { login.cancel() }
                            .foregroundStyle(.secondary).frame(minHeight: 44)
                    }
                }.padding(.horizontal, 20).padding(.bottom, 24)
            }
            // iOS 15 can retain an invalid offset when the authorization content changes height.
            .id(login.phase)
        }
        .background(Color.mist).navigationTitle("GitHub 账号").navigationBarTitleDisplayMode(.inline)
        .navigationBarHidden(false)
        .confirmationDialog("在此设备断开 GitHub 连接？", isPresented: $logout, titleVisibility: .visible) {
            Button("断开连接", role: .destructive) { disconnect() }
        }
        .onAppear { login.inBackground = scenePhase == .background }.onChange(of: scenePhase) { _ in login.inBackground = scenePhase == .background }

        .task(id: login.phase) {
            if login.phase == .connected {
                try? await Task.sleep(nanoseconds: 650_000_000)
                if !Task.isCancelled { dismiss() }
            }
        }
        .onDisappear { login.cancel() }
    }

    @ViewBuilder
    private var intro: some View {
        VStack(spacing: 10) {
            Picture(url: account?.avatar_url.flatMap(URL.init(string:)) ?? Resources.url("kitten.png"), limit: 220)
                .frame(width: 76, height: 76).clipShape(.rect(cornerRadius: 22))
            Text(account.map { "@\($0.login)" } ?? "连接 GitHub 账号")
                .font(.title2.bold()).multilineTextAlignment(.center)
            if account != nil {
                Label("账号已连接", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else {
                Text("同步关注和 Star，参与项目讨论。").foregroundStyle(.secondary).font(.subheadline)
            }
        }
        if disconnecting {
            progress("正在断开连接…")
        } else {
            VStack(alignment: .leading, spacing: 12) {
                if useWebLogin {
                    Label("网页登录", systemImage: "safari").font(.headline)
                    Text("在系统窗口登录 GitHub，请核对授权应用名称和开发者。确认后自动返回，无需粘贴设备码。")
                        .font(.subheadline).lineSpacing(3)
                } else if login.supportsDeviceLogin {
                    Label("设备授权", systemImage: "key").font(.headline)
                    Text(usesReynard ? "先获取一次性授权码，再用 Reynard 打开 GitHub 完成授权。" : "先获取一次性授权码，再到 GitHub 完成授权。")
                        .font(.subheadline).lineSpacing(3)
                } else {
                    Label("此版本未配置 GitHub 授权", systemImage: "info.circle")
                        .font(.headline)
                        .accessibilityIdentifier("oauth-unconfigured")
                        .foregroundStyle(.secondary)
                    Text("你仍可浏览公开项目，也可以使用本机收藏。")
                        .font(.subheadline)
                }
                if let message = login.message {
                    Text(message).font(.subheadline).foregroundStyle(.red)
                }
                if useWebLogin {
                    primaryButton(account == nil ? "使用 GitHub 登录" : "重新授权 GitHub", symbol: "arrow.up.forward.app") {
                        disconnectFailure = nil
                        login.startWeb(in: library)
                    }.accessibilityIdentifier("web-login")
                } else if login.supportsDeviceLogin {
                    primaryButton("获取一次性授权码", symbol: "key") {
                        requestDeviceCode()
                    }.accessibilityIdentifier("request-device-code")
                }
            }
            .padding(18).background(Color.paper, in: .rect(cornerRadius: 18))
            if useWebLogin {
                deviceLoginOption
            }
            if login.supportsDeviceLogin {
                Text("登录将读取关注列表。标星和回复需要公开仓库读写权限（public_repo），该权限也涵盖其他公开仓库写操作。凭据仅保存在本机钥匙串。")
                    .font(.footnote).foregroundStyle(.secondary).lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var deviceLoginOption: some View {
        VStack(spacing: 12) {
            Button {
                withAnimation { showDevice.toggle() }
            } label: {
                HStack {
                    Label("设备授权", systemImage: "key").font(.subheadline.weight(.medium))
                    Spacer()
                    Text("一次性短码").font(.caption).foregroundStyle(.secondary)
                    Image(systemName: "chevron.down").font(.caption.bold()).rotationEffect(
                        .degrees(showDevice ? 180 : 0))
                }.frame(minHeight: 44).contentShape(.rect)
            }.buttonStyle(.plain).accessibilityIdentifier("device-method")
                .accessibilityValue(showDevice ? "已展开" : "已折叠")
            if showDevice {
                Text("网页登录遇到问题时，可获取一次性授权码，再复制到 GitHub 设备验证页面。")
                    .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                Button("获取一次性授权码", action: requestDeviceCode)
                    .frame(maxWidth: .infinity, minHeight: 44).buttonStyle(.bordered)
                    .accessibilityIdentifier("request-device-code")
            }
        }.padding(.horizontal, 18).padding(.vertical, 6).background(Color.paper, in: .rect(cornerRadius: 18))
    }

    private func requestDeviceCode() {
        disconnectFailure = nil
        login.start(in: library)
    }

    private func progress(_ text: String) -> some View {
        ProgressView(text).font(.subheadline).frame(maxWidth: .infinity, minHeight: 146)
    }

    private func primaryButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).frame(maxWidth: .infinity, minHeight: 38).font(.headline)
        }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
    }

    private var codeInstructions: String {
        if usesReynard {
            return "在 Reynard 中登录 GitHub，粘贴授权码并确认。完成后请切回 GitBook，应用会自动检查授权结果。"
        }
        return login.copied
            ? "授权码已复制到本机剪贴板。在 GitHub 的设备验证页面粘贴即可。"
            : "点下方按钮后，授权码会复制到本机剪贴板。登录 GitHub 后，在设备验证页面粘贴这个码。"
    }

    @ViewBuilder
    private func waiting(_ code: GitHubOAuth.Challenge) -> some View {
        VStack(spacing: 14) {
            Text("你的 GitHub 一次性授权码").font(.headline)
            Text(code.userCode)
                .font(.system(size: 37, weight: .bold, design: .monospaced))
                .lineLimit(1).minimumScaleFactor(0.6).padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 80)
                .background(Color.mist, in: .rect(cornerRadius: 14))
                .accessibilityIdentifier("github-user-code").privacySensitive()
            HStack {
                Text(code.expiration, style: .timer)
                    .monospacedDigit().fixedSize()
                Text("后失效")
                Spacer()
                Button {
                    login.copyCode(andOpen: false, write: writeCode)
                } label: {
                    Label(login.copied ? "已复制" : "复制授权码", systemImage: login.copied ? "checkmark" : "doc.on.doc")
                        .frame(minHeight: 44)
                }.foregroundStyle(login.copied ? Color.secondary : Color.pop)
            }.font(.subheadline).foregroundStyle(.secondary)
            Divider()
            Text(login.message ?? codeInstructions)
                .font(.subheadline).lineSpacing(4).frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .accessibilityIdentifier("device-code-instructions")
            Text("只在 github.com 使用此码，请勿转发给他人。")
                .font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }.padding(18).background(Color.paper, in: .rect(cornerRadius: 20))
        if usesReynard {
            primaryButton("复制并用 Reynard 打开", symbol: "arrow.up.forward.app") {
                login.openInReynard(write: writeCode) { url, completion in
                    UIApplication.shared.open(url, options: [:], completionHandler: completion)
                }
            }
        } else {
            primaryButton(login.opened ? "重新复制并打开 GitHub" : "复制并打开 GitHub", symbol: "arrow.up.forward.app") {
                login.copyCode(andOpen: true, write: writeCode)
            }
        }
        if login.offline {
            Label("连接暂时中断，正在自动重试。授权码仍然有效。", systemImage: "wifi.exclamationmark")
                .foregroundStyle(.orange).font(.footnote)
        } else if !usesReynard {
            Text(login.opened ? "正在等待 GitHub 确认，完成后会自动登录。" : "确认授权后，窗口会自动关闭并返回 GitBook。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func writeCode(_ code: String, expiration: Date) {
        #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--ui-tests") { return }
        #endif
        UIPasteboard.general.setItems(
            [[UTType.utf8PlainText.identifier: code]],
            options: [.localOnly: true, .expirationDate: expiration])
    }

    private func disconnect() {
        disconnecting = true
        disconnectFailure = nil
        Task {
            defer { disconnecting = false }
            do {
                try await GitHub.shared.disconnect()
                library.edit { $0.account = nil }
            } catch { disconnectFailure = error.userMessage }
        }
    }
}

#if DEBUG
    @MainActor private final class WebLoginFixture: LoginWindow {
        func present(url: URL, completion: @escaping @MainActor (URL?) -> Void) throws {
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            guard let state = query?.first(where: { $0.name == "state" })?.value else {
                throw ServiceError("missing state")
            }
            completion(URL(string: GitHubOAuth.callback + "?state=" + state + "&code=fixture"))
        }
        func close() {}
    }
#endif
extension GitHubSignIn {
    static func appLogin() -> GitHubSignIn {
        #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--oauth-unconfigured") {
                return GitHubSignIn(oauth: GitHubOAuth(clientID: ""))
            }
            if ProcessInfo.processInfo.arguments.contains("--web-fixture") {
                let flow = GitHubOAuth(
                    clientSecret: "fixture", clientID: "fixture",
                    send: { _ in
                        Data(#"{"access_token":"test"}"#.utf8)
                    })
                return GitHubSignIn(
                    oauth: flow, window: WebLoginFixture(), verify: { _ in Account(login: "gitbook-ui-test") })
            }
            if ProcessInfo.processInfo.arguments.contains("--oauth-fixture") {
                let window = GitHubLoginWindow()
                let exerciseWindow = ProcessInfo.processInfo.arguments.contains("--oauth-window-test")
                let flow = GitHubOAuth(
                    clientID: "fixture",
                    send: { request in
                        if request.url?.path == "/login/device/code" {
                            return Data(
                                #"{"user_code":"DEMO-CODE","device_code":"demo","verification_uri":"https://github.com/login/device","expires_in":90,"interval":5}"#
                                    .utf8)
                        }
                        if exerciseWindow, await window.isPresented {
                            try await Task.sleep(nanoseconds: 18_000_000_000)
                            return Data(#"{"access_token":"fixture-value"}"#.utf8)
                        }
                        return Data(#"{"error":"authorization_pending"}"#.utf8)
                    })
                return GitHubSignIn(oauth: flow, window: window, verify: { _ in Account(login: "gitbook-ui-test") })
            }
        #endif
        return GitHubSignIn()
    }
}

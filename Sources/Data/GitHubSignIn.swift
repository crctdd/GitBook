import Foundation
import Combine

@MainActor
protocol LoginWindow: AnyObject {
    func present(url: URL, completion: @escaping @MainActor (URL?) -> Void) throws
    func close()
}

@MainActor
final class GitHubSignIn: ObservableObject {
    enum Phase: Equatable {
        case idle, web, exchanging, requesting, code, verifying, retryVerification, connected
    }

    @Published private(set) var phase = Phase.idle
    @Published private(set) var challenge: GitHubOAuth.Challenge?
    @Published private(set) var message: String?
    @Published private(set) var copied = false
    @Published private(set) var opened = false
    @Published private(set) var offline = false
    @Published var inBackground = false

    private let oauth: GitHubOAuth
    private let window: any LoginWindow
    private let verify: @Sendable (GitHubCredential) async throws -> Account
    var supportsDeviceLogin: Bool { !oauth.clientID.isEmpty }
    var supportsWebLogin: Bool { supportsDeviceLogin && oauth.clientSecret?.nonempty != nil }
    private var pending: GitHubCredential?
    private var work: Task<Void, Never>?
    private var generation = UUID()

    init(
        oauth: GitHubOAuth = .live, window: any LoginWindow = GitHubLoginWindow(),
        verify: @escaping @Sendable (GitHubCredential) async throws -> Account = {
            try await GitHub.shared.connect($0)
        }
    ) {
        self.oauth = oauth
        self.window = window
        self.verify = verify
    }

    func startWeb(in library: Library) {
        cancel()
        let id = generation
        phase = .web
        do {
            let session = try oauth.webSession()
            try window.present(url: session.url) { [weak self] url in
                guard let self, self.generation == id, self.phase == .web else { return }
                guard let url else {
                    self.cancel()
                    return
                }
                self.phase = .exchanging
                self.work = Task {
                    do {
                        let grant = try await self.oauth.exchange(url, session: session)
                        guard self.generation == id, !Task.isCancelled else { return }
                        self.pending = grant
                        self.phase = .verifying
                        await self.verifyPending(in: library, id: id)
                    } catch {
                        guard self.generation == id, !Task.isCancelled else { return }
                        self.cancel()
                        self.message = error.userMessage
                    }
                }
            }
        } catch {
            cancel()
            message = error.userMessage
        }
    }

    func start(in library: Library) {
        cancel()
        let id = generation
        phase = .requesting
        work = Task {
            do {
                let code = try await oauth.begin()
                guard generation == id, !Task.isCancelled else { return }
                challenge = code
                phase = .code
                // Don't open a browser or overwrite the clipboard until the user taps the next button.
                let grant = try await oauth.authorize(
                    code,
                    isBackground: { [weak self] in
                        self?.inBackground ?? true
                    },
                    connectionChanged: { [weak self] online in
                        if self?.generation == id { self?.offline = !online }
                    })
                guard generation == id, !Task.isCancelled else { return }
                pending = grant
                challenge = nil
                phase = .verifying
                window.close()
                await verifyPending(in: library, id: id)
            } catch {
                guard generation == id, !Task.isCancelled else { return }
                let requesting = phase == .requesting
                cancel()
                message =
                    requesting && error.temporaryLoginFailure
                    ? "暂时无法获取授权码，请稍候再试。如果仍失败，请检查能否访问 GitHub。" : error.userMessage
            }
        }
    }

    private func copyActiveCode(_ write: (String, Date) -> Void) -> Bool {
        guard let challenge, challenge.expiration > Date(), phase == .code else { return false }
        write(challenge.userCode, challenge.expiration)
        copied = true
        message = nil
        return true
    }

    func openInReynard(
        write: (String, Date) -> Void,
        open: (URL, @escaping @MainActor @Sendable (Bool) -> Void) -> Void
    ) {
        guard copyActiveCode(write) else { return }
        let id = generation
        // The external browser only needs the public verification page. GitBook polls for the grant.
        var link = URLComponents()
        link.scheme = "reynard"
        link.host = "open"
        link.queryItems = [URLQueryItem(name: "url", value: GitHubOAuth.verificationURL.absoluteString)]
        guard let url = link.url else { return }
        open(url) { [weak self] success in
            guard let self, self.generation == id, self.phase == .code else { return }
            if !success {
                self.message = "无法打开 Reynard。请确认已安装，或在其他浏览器访问 github.com/login/device 并输入上面的授权码。"
            }
        }
    }

    func copyCode(andOpen: Bool, write: (String, Date) -> Void) {
        guard copyActiveCode(write), andOpen else { return }
        let id = generation
        do {
            try window.present(url: GitHubOAuth.verificationURL) { [weak self] _ in
                // Closing the sheet is not proof of success or denial. Only the token endpoint decides.
                guard let self, self.generation == id, self.phase == .code else { return }
                self.message = "验证窗口已关闭。如果你已确认授权，请稍候，GitBook 正在检查结果。"
            }
            opened = true
        } catch { message = error.userMessage }
    }

    func retryVerification(in library: Library) {
        guard phase == .retryVerification, pending != nil else { return }
        let id = generation
        phase = .verifying
        work = Task { await verifyPending(in: library, id: id) }
    }

    private func verifyPending(in library: Library, id: UUID) async {
        guard let grant = pending, generation == id else { return }
        message = nil
        for attempt in 0...2 {
            do {
                try Task.checkCancellation()
                if attempt > 0 { try await oauth.wait(attempt * 2) }
                try Task.checkCancellation()
                let account = try await verify(grant)
                guard generation == id else { return }
                let same = library.data.account == account
                if !library.edit({ $0.account = account }) {
                    try? await GitHub.shared.disconnect()
                    guard generation == id else { return }
                    phase = .retryVerification
                    message = "GitHub 已授权，但未能保存账号。请检查本机存储后重试。"
                    return
                }
                if same { Task { await library.syncFollowing() } }
                pending = nil
                message = nil
                phase = .connected
                return
            } catch {
                guard generation == id, !Task.isCancelled else { return }
                if error.temporaryLoginFailure, attempt < 2 {
                    message = "GitHub 已授权，正在重试读取账号…"
                    continue
                }
                message =
                    error.temporaryLoginFailure
                    ? "GitHub 已授权，但暂时无法读取账号。网络恢复后可直接重试，无需再次授权。"
                    : "GitHub 已授权，读取账号时遇到问题。\(error.userMessage)"
                phase = .retryVerification
                return
            }
        }
    }

    func cancel() {
        generation = UUID()
        work?.cancel()
        work = nil
        window.close()
        challenge = nil
        pending = nil
        phase = .idle
        copied = false
        opened = false
        offline = false
        message = nil
    }
}

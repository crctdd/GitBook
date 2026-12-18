import AuthenticationServices
import UIKit

/// Keep the browser owned by the requesting view, so a late completion cannot close a newer sign-in.
@MainActor
final class GitHubLoginWindow: NSObject, LoginWindow, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var anchor: UIWindow?
    private var identifier: UUID?
    #if DEBUG
        var isPresented: Bool { session != nil }
    #endif

    func present(
        url: URL, completion: @escaping @MainActor (URL?) -> Void
    ) throws {
        guard
            let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive })?.keyWindow
        else { throw ServiceError("暂时无法打开登录窗口，请回到 GitBook 重试。") }
        close()
        let id = UUID()
        identifier = id
        anchor = window
        let session = ASWebAuthenticationSession(url: url, callback: .customScheme("app.starleaf.explore")) {
            [weak self] callback, _ in
            Task { @MainActor in
                guard let self, self.identifier == id else { return }
                self.identifier = nil
                self.session = nil
                self.anchor = nil
                completion(callback)
            }
        }
        // Use Safari's existing sign-in when the user permits it.
        session.prefersEphemeralWebBrowserSession = false
        session.presentationContextProvider = self
        self.session = session
        guard session.start() else {
            close()
            throw ServiceError("无法打开 GitHub 登录窗口，请重试。")
        }
    }

    func close() {
        identifier = nil
        session?.cancel()
        session = nil
        anchor = nil
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        // ASWebAuthenticationSession requests its anchor synchronously during presentation.
        anchor ?? ASPresentationAnchor()
    }
}

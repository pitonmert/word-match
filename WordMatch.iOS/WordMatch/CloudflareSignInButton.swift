import AuthenticationServices
import SwiftUI

struct CloudflareSignInButton: View {
    let access: CloudflareAccess
    let onSuccess: () -> Void

    @State private var working = false
    @State private var message: LocalizedStringKey?

    var body: some View {
        VStack(spacing: 12) {
            if let message {
                Text(message)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(MatchTheme.error)
            }
            Button(working ? "Cloudflare açılıyor…" : "Cloudflare ile devam et") {
                start()
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(working)
        }
    }

    private func start() {
        guard !working else { return }
        working = true
        message = nil
        Task {
            defer { working = false }
            do {
                try await access.signIn { url in
                    try await OAuthBrowser().open(url)
                }
                onSuccess()
            } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
                message = "Cloudflare girişi iptal edildi."
            } catch APIError.accessRequired {
                message = "Cloudflare erişimi onaylanmadı."
            } catch {
                message = "Cloudflare bağlantısı kurulamadı. Yeniden dene."
            }
        }
    }
}

@MainActor
private final class OAuthBrowser: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var window: ASPresentationAnchor?
    private var session: ASWebAuthenticationSession?

    func open(_ url: URL) async throws -> URL {
        window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
            .compactMap(\.keyWindow)
            .first
        guard window != nil else { throw APIError.accessResponseInvalid }
        defer { session = nil }

        return try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callback: .customScheme(
                CloudflareAccess.callback.scheme!
            )) { callback, error in
                if let callback {
                    continuation.resume(returning: callback)
                } else {
                    continuation.resume(throwing: error ?? APIError.accessResponseInvalid)
                }
            }
            self.session = session
            session.presentationContextProvider = self
            session.start()
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        window ?? ASPresentationAnchor()
    }
}

import SwiftUI

struct AuthView: View {
    let client: APIClient

    @State private var state = SessionState.checking
    @State private var sessionAttempt = 0
    @State private var identifier = ""
    @State private var password = ""
    @State private var loginError: LocalizedStringKey?
    @State private var isSubmitting = false
    @FocusState private var focusedField: LoginField?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        ZStack {
            if case .signedIn(let user) = state {
                StudyHomeView(
                    client: client,
                    username: user.username,
                    isSigningOut: isSubmitting,
                    onSignOut: signOut,
                    onSessionExpired: {
                        client.removeAuthCookies()
                        state = .signedOut
                    }
                )
            } else {
                signInScreen
            }
        }
        .task(id: sessionAttempt) {
            await restoreSession()
        }
    }

    private var signInScreen: some View {
        ScrollView {
            VStack(spacing: 32) {
                VStack(spacing: 16) {
                    BrandMark(size: focusedField == nil ? 100 : 62)
                        .shadow(color: MatchTheme.petrol.opacity(0.16), radius: 12, y: 6)
                    Text("Word Match")
                        .font(.largeTitle.weight(.heavy))
                        .accessibilityAddTraits(.isHeader)
                }

                switch state {
                case .checking:
                    ProgressView("Oturum kontrol ediliyor…")
                case .unavailable(let message):
                    Text(message).foregroundStyle(MatchTheme.muted).multilineTextAlignment(.center)
                    Button("Yeniden dene") { sessionAttempt += 1 }
                        .buttonStyle(PrimaryButtonStyle())
                case .accessRequired:
                    if let access = client.access {
                        CloudflareSignInButton(access: access) { sessionAttempt += 1 }
                    }
                case .signedOut:
                    loginForm
                case .signedIn:
                    EmptyView()
                }
            }
            .frame(maxWidth: 400)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .defaultScrollAnchor(.center, for: .alignment)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if pinsSignInButton {
                signInButton.actionArea()
            }
        }
        .matchScreen()
    }

    private var loginForm: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(spacing: 12) {
                loginField("E-posta veya kullanıcı adı", symbol: "person", focus: .identifier) {
                    TextField("E-posta veya kullanıcı adı", text: $identifier)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.next)
                        .focused($focusedField, equals: .identifier)
                        .onSubmit { focusedField = .password }
                }
                loginField("Parola", symbol: "lock", focus: .password) {
                    SecureField("Parola", text: $password)
                        .textContentType(.password)
                        .submitLabel(.go)
                        .focused($focusedField, equals: .password)
                        .onSubmit(signIn)
                }
            }

            if let loginError {
                Text(loginError)
                    .font(.subheadline)
                    .foregroundStyle(MatchTheme.error)
            }

            if !pinsSignInButton { signInButton }
        }
        .disabled(isSubmitting)
    }

    private func loginField<Content: View>(
        _ label: LocalizedStringKey, symbol: String, focus: LoginField, @ViewBuilder field: () -> Content
    ) -> some View {
        HStack(spacing: 12) {
            if !dynamicTypeSize.isAccessibilitySize {
                Image(systemName: symbol)
                    .foregroundStyle(focusedField == focus ? MatchTheme.accent : MatchTheme.muted)
                    .frame(width: 22)
                    .accessibilityHidden(true)
            }
            field().accessibilityLabel(label)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(minHeight: 58)
        .surface(border: focusedField == focus ? MatchTheme.accent : nil)
        .contentShape(Rectangle())
        .onTapGesture { focusedField = focus }
    }

    private var pinsSignInButton: Bool {
        dynamicTypeSize.isAccessibilitySize && focusedField != nil
    }

    private var signInButton: some View {
        Button(isSubmitting ? "Giriş yapılıyor…" : "Giriş yap", action: signIn)
            .buttonStyle(PrimaryButtonStyle())
            .disabled(!canSignIn)
    }

    private var canSignIn: Bool {
        !isSubmitting
            && !identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func restoreSession() async {
        state = .checking
        do {
            let user = try await client.sessionUser()
            try Task.checkCancellation()
            state = user.map { .signedIn($0) } ?? .signedOut
        } catch APIError.accessRequired {
            if !Task.isCancelled { state = .accessRequired }
        } catch {
            guard !Task.isCancelled else { return }
            state = .unavailable(errorMessage(for: error))
        }
    }

    private func signIn() {
        guard canSignIn else { return }
        let submittedIdentifier = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        let submittedPassword = password
        password = ""
        focusedField = nil
        loginError = nil
        isSubmitting = true

        Task {
            defer { isSubmitting = false }
            do {
                let user = try await client.signIn(identifier: submittedIdentifier, password: submittedPassword)
                identifier = ""
                state = .signedIn(user)
            } catch APIError.accessRequired {
                state = .accessRequired
            } catch APIError.httpStatus(401) {
                loginError = "E-posta, kullanıcı adı veya parola hatalı."
            } catch {
                loginError = errorMessage(for: error)
            }
        }
    }

    private func signOut() {
        guard !isSubmitting else { return }
        isSubmitting = true

        Task {
            await client.signOut()
            state = .signedOut
            isSubmitting = false
        }
    }

    private func errorMessage(for error: Error) -> LocalizedStringKey {
        switch error {
        case APIError.httpStatus(429):
            "Çok fazla deneme yapıldı. Biraz bekleyip yeniden dene."
        case APIError.invalidResponse:
            "Oturum bilgileri okunamadı."
        case is APIError:
            "İşlem tamamlanamadı. Yeniden dene."
        default:
            "Bağlantını kontrol edip yeniden dene."
        }
    }

    private enum SessionState {
        case checking
        case signedOut
        case accessRequired
        case signedIn(AuthenticatedUser)
        case unavailable(LocalizedStringKey)
    }

    private enum LoginField: Hashable {
        case identifier
        case password
    }
}

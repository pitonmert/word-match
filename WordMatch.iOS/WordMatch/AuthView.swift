import SwiftUI

struct AuthView: View {
    let client: APIClient

    @State private var state = SessionState.checking
    @State private var sessionAttempt = 0
    @State private var isRegistering = false
    @State private var email = ""
    @State private var username = ""
    @State private var identifier = ""
    @State private var password = ""
    @State private var formError: LocalizedStringKey?
    @State private var isSubmitting = false
    @FocusState private var focusedField: LoginField?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        ZStack {
            if case .signedIn(let user) = state {
                StudyHomeView(
                    client: client,
                    user: user,
                    isSigningOut: isSubmitting,
                    onSignOut: signOut,
                    onSessionExpired: {
                        client.removeAuthCookies()
                        state = .signedOut
                    }
                )
            } else {
                authScreen
            }
        }
        .task(id: sessionAttempt) {
            await restoreSession()
        }
    }

    private var authScreen: some View {
        let padding: CGFloat = 24
        return GeometryReader { viewport in
            ScrollView {
                CenteredContent(viewportHeight: viewport.size.height - 2 * padding, spacing: 20) {
                    VStack(spacing: 32) {
                        VStack(spacing: 16) {
                            BrandMark(size: 100)
                                .shadow(color: .black.opacity(0.1), radius: 12, y: 6)
                            Text("Word Match")
                                .font(.largeTitle.weight(.heavy))
                                .accessibilityAddTraits(.isHeader)
                        }
                        authContent
                    }
                    VStack {
                        if case .signedOut = state, let formError {
                            Text(formError)
                                .font(.subheadline)
                                .foregroundStyle(MatchTheme.error)
                                .multilineTextAlignment(.center)
                        }
                    }
                }
                .frame(maxWidth: 400)
                .padding(padding)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if case .signedOut = state {
                authActions.actionArea()
            }
        }
        .matchScreen()
    }

    @ViewBuilder
    private var authContent: some View {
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
            if isRegistering {
                registrationForm
            } else {
                loginForm
            }
        case .signedIn:
            EmptyView()
        }
    }

    private var loginForm: some View {
        VStack(spacing: 12) {
            authField("E-posta veya kullanıcı adı", symbol: "person", focus: .identifier) { prompt in
                TextField("", text: $identifier, prompt: prompt)
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.next)
                    .focused($focusedField, equals: .identifier)
                    .onSubmit { focusedField = .password }
            }
            authField("Parola", symbol: "lock", focus: .password) { prompt in
                SecureField("", text: $password, prompt: prompt)
                    .textContentType(.password)
                    .submitLabel(.go)
                    .focused($focusedField, equals: .password)
                    .onSubmit(signIn)
            }
        }
        .disabled(isSubmitting)
    }

    private var registrationForm: some View {
        VStack(spacing: 12) {
            authField("E-posta", symbol: "envelope", focus: .email) { prompt in
                TextField("", text: $email, prompt: prompt)
                    .textContentType(.emailAddress)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.next)
                    .focused($focusedField, equals: .email)
                    .onSubmit { focusedField = .username }
            }
            authField("Kullanıcı adı", symbol: "person", focus: .username) { prompt in
                TextField("", text: $username, prompt: prompt)
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.next)
                    .focused($focusedField, equals: .username)
                    .onSubmit { focusedField = .password }
            }
            authField("Parola", symbol: "lock", focus: .password) { prompt in
                SecureField("", text: $password, prompt: prompt)
                    .textContentType(.newPassword)
                    .submitLabel(.go)
                    .focused($focusedField, equals: .password)
                    .onSubmit(register)
            }
            Text("En az 8 karakter, bir büyük harf, bir küçük harf ve bir rakam kullanın.")
                .font(.footnote)
                .foregroundStyle(MatchTheme.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .disabled(isSubmitting)
    }

    private func authField<Content: View>(
        _ label: LocalizedStringKey, symbol: String, focus: LoginField, @ViewBuilder field: (Text) -> Content
    ) -> some View {
        HStack(spacing: 12) {
            if !dynamicTypeSize.isAccessibilitySize {
                Image(systemName: symbol)
                    .foregroundStyle(focusedField == focus ? MatchTheme.accent : MatchTheme.muted)
                    .frame(width: 22)
                    .accessibilityHidden(true)
            }
            field(Text(label).foregroundStyle(MatchTheme.muted))
                .accessibilityLabel(label)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(minHeight: 58)
        .surface(border: focusedField == focus ? MatchTheme.accent : nil)
        .contentShape(Rectangle())
        .onTapGesture { focusedField = focus }
    }

    private var authActions: some View {
        VStack(spacing: 12) {
            Button(isRegistering ? "Hesap oluştur" : "Giriş yap") {
                if isRegistering { register() }
                else { signIn() }
            }
            .buttonStyle(PrimaryButtonStyle(isBusy: isSubmitting))
            .accessibilityValue(isSubmitting ? Text(isRegistering ? "Hesap oluşturuluyor…" : "Giriş yapılıyor…") : Text(""))
            .disabled(isRegistering ? !canRegister : !canSignIn)

            Button(isRegistering ? "Giriş yap" : "Hesap oluştur") {
                focusedField = nil
                password = ""
                formError = nil
                isRegistering.toggle()
            }
            .secondaryAction()
            .frame(minHeight: 44)
            .disabled(isSubmitting)
        }
    }

    private var canSignIn: Bool {
        !isSubmitting
            && !identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var canRegister: Bool {
        !isSubmitting
            && !email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func registrationError(email: String, username: String, password: String) -> LocalizedStringKey? {
        if email.range(of: #"^[^\s@]+@[^\s@]+$"#, options: .regularExpression) == nil {
            return "Geçerli bir e-posta adresi girin."
        }
        if username.range(of: "^[A-Za-z0-9._-]{3,30}$", options: .regularExpression) == nil {
            return "Kullanıcı adı 3-30 karakter olmalı ve yalnızca harf, rakam, nokta, alt çizgi veya kısa çizgi içermelidir."
        }
        if password.utf16.count < 8
            || password.range(of: "[A-Z]", options: .regularExpression) == nil
            || password.range(of: "[a-z]", options: .regularExpression) == nil
            || password.range(of: "[0-9]", options: .regularExpression) == nil {
            return "Parola en az 8 karakter, bir büyük harf, bir küçük harf ve bir rakam içermelidir."
        }
        return nil
    }

    private func register() {
        guard canRegister else { return }
        let submittedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let submittedUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let submittedPassword = password
        focusedField = nil
        if let error = registrationError(email: submittedEmail, username: submittedUsername, password: submittedPassword) {
            formError = error
            return
        }
        formError = nil
        isSubmitting = true

        Task {
            defer { isSubmitting = false }
            do {
                let user = try await client.register(
                    email: submittedEmail, username: submittedUsername, password: submittedPassword
                )
                completeAuthentication(user)
            } catch APIError.accessRequired {
                password = ""
                state = .accessRequired
            } catch {
                // A lost response may still have established the authenticated cookie.
                if error is URLError, let restored = try? await client.sessionUser() {
                    completeAuthentication(restored)
                } else {
                    formError = errorMessage(for: error)
                }
            }
        }
    }

    private func completeAuthentication(_ user: AuthenticatedUser) {
        email = ""
        username = ""
        password = ""
        identifier = ""
        isRegistering = false
        state = .signedIn(user)
    }

    private func restoreSession() async {
        state = .checking
        do {
            let user = try await client.sessionUser()
            try Task.checkCancellation()
            if let user {
                completeAuthentication(user)
            } else {
                state = .signedOut
            }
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
        formError = nil
        isSubmitting = true

        Task {
            defer { isSubmitting = false }
            do {
                let user = try await client.signIn(identifier: submittedIdentifier, password: submittedPassword)
                completeAuthentication(user)
            } catch APIError.accessRequired {
                state = .accessRequired
            } catch APIError.httpStatus(401) {
                formError = "E-posta, kullanıcı adı veya parola hatalı."
            } catch {
                formError = errorMessage(for: error)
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
        case APIError.validation(let message):
            LocalizedStringKey(message)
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
        case email
        case username
        case password
    }
}

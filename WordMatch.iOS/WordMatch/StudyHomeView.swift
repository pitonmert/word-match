import SwiftUI

struct StudyHomeView: View {
    let client: APIClient
    let username: String
    let isSigningOut: Bool
    let onSignOut: () -> Void
    let onSessionExpired: () -> Void

    @State private var answerQueue: StudyAnswerQueue
    @State private var reportQueue: StudyReportQueue
    @State private var state = LoadState.loading
    @State private var isOpeningSession = false
    @State private var actionError: String?
    @State private var refreshError: String?
    @State private var isConfirmingTakeover = false
    @State private var openedSession: StudySession?
    @State private var isRefreshing = false
    @Environment(\.scenePhase) private var scenePhase

    init(
        client: APIClient, user: AuthenticatedUser, isSigningOut: Bool,
        onSignOut: @escaping () -> Void, onSessionExpired: @escaping () -> Void
    ) {
        self.client = client
        self.username = user.username
        self.isSigningOut = isSigningOut
        self.onSignOut = onSignOut
        self.onSessionExpired = onSessionExpired
        _answerQueue = State(initialValue: StudyAnswerQueue(client: client, userId: user.userId))
        _reportQueue = State(initialValue: StudyReportQueue(client: client, userId: user.userId))
    }

    var body: some View {
        let padding: CGFloat = 28
        return GeometryReader { viewport in
            ScrollView {
                let contentHeight = max(0, viewport.size.height - 2 * padding)
                Group {
                    if case .ready(let overview) = state {
                        overviewContent(overview, viewportHeight: contentHeight)
                    } else {
                        VStack(spacing: 20) { overviewStatus }
                            .frame(minHeight: contentHeight)
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
                .padding(.horizontal, 20)
                .padding(.vertical, padding)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .refreshable { await refresh() }
        }
        .safeAreaInset(edge: .top, spacing: 0) { header }
        .matchScreen()
        .task { await refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refresh() } }
        }
        .onChange(of: answerQueue.issue) { _, issue in
            if issue == .signedOut { expireSession() }
            if issue == .conflict { openedSession = nil }
        }
        .alert("Çalışma bu cihaza aktarılsın mı?", isPresented: $isConfirmingTakeover) {
            Button("Vazgeç", role: .cancel) {}
            Button("Devral") { openSession(replacing: true) { try await client.takeOverStudy() } }
        } message: {
            Text("İlerlemen korunur.")
        }
        .fullScreenCover(item: $openedSession, onDismiss: { Task { await refresh() } }) { session in
            StudySessionView(
                session: session,
                client: client,
                answerQueue: answerQueue,
                reportQueue: reportQueue,
                onClose: { openedSession = nil },
                onSessionExpired: expireSession
            )
        }
    }

    private var isBusy: Bool {
        isRefreshing || isOpeningSession || isSigningOut
    }

    private var header: some View {
        HStack(spacing: 10) {
            BrandMark(size: 40)
            Text("Word Match")
                .font(.title2.weight(.heavy))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Menu {
                Text(username)
                Button("Çıkış yap", systemImage: "rectangle.portrait.and.arrow.right") {
                    answerQueue.pause()
                    reportQueue.pause()
                    onSignOut()
                }
            } label: {
                Image(systemName: "person.fill")
                    .font(.headline)
                    .foregroundStyle(MatchTheme.ink)
                    .frame(width: 44, height: 44)
                    .surface(corner: 22)
                    .contentShape(Circle())
            }
            .accessibilityLabel("Hesap")
            .disabled(isBusy)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .frame(maxWidth: 520)
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(MatchTheme.canvas)
        .accessibilityIdentifier("study.home.bar")
    }

    @ViewBuilder
    private var overviewStatus: some View {
        switch state {
        case .loading:
            ProgressView("Çalışma yükleniyor…")
        case .failed(let message):
            Image(systemName: "exclamationmark.circle")
                .font(.largeTitle)
                .foregroundStyle(MatchTheme.error)
            Text(message).foregroundStyle(MatchTheme.muted)
            Button("Yeniden dene") { Task { await refresh() } }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(isBusy)
        case .accessRequired:
            if let access = client.access {
                CloudflareSignInButton(access: access) { Task { await refresh() } }
            }
        case .ready:
            EmptyView()
        }
    }

    private func overviewContent(_ overview: StudyOverview, viewportHeight: CGFloat) -> some View {
        let action = overview.nextAction
        let hasReview = overview.reviewQuestionCount > 0
        let canStudy = action != nil || hasReview
        let pendingResults = action?.pendingResults
        let topic = pendingResults == nil
            ? action?.topic ?? (canStudy ? nil : overview.curriculumTopic)
            : pendingResults?.topic
        let hasTopics = overview.levels.contains { !$0.topics.isEmpty }

        return CenteredContent(viewportHeight: viewportHeight, spacing: 20) {
            VStack(spacing: 20) {
                if canStudy || topic != nil {
                    topicCard(action: action, topic: topic, reviewCount: overview.reviewQuestionCount)
                } else if !hasTopics {
                    Text("Çalışılacak konu bulunamadı.").font(.title2.bold())
                } else if overview.curriculumCompleted {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 56))
                        .foregroundStyle(MatchTheme.accent)
                        .accessibilityHidden(true)
                    Text("Tüm konuları tamamladın.").font(.title2.bold())
                } else {
                    Text("Şu anda başlanabilecek yeni bir çalışma yok.").foregroundStyle(MatchTheme.muted)
                }
            }
            VStack(spacing: 20) {
                if action?.kind == .unavailable {
                    Label("Çalışma başka bir cihazda açık", systemImage: "rectangle.on.rectangle")
                        .font(.subheadline)
                        .foregroundStyle(MatchTheme.muted)
                }
                if let topic {
                    let remaining = topic.recognitionWordCount - topic.introducedWordCount
                    if remaining > 0 && pendingResults == nil {
                        Label("\(remaining) kelimeyi yazman kaldı", systemImage: "pencil")
                            .font(.subheadline)
                            .foregroundStyle(MatchTheme.muted)
                    }
                    if hasReview {
                        Label("\(overview.reviewQuestionCount) soru tekrar bekliyor", systemImage: "arrow.clockwise")
                            .font(.subheadline)
                            .foregroundStyle(MatchTheme.muted)
                    }
                }
                if let error = actionError ?? refreshError {
                    Text(error).foregroundStyle(MatchTheme.error)
                }
                if refreshError != nil {
                    Button("Yeniden dene") { Task { await refresh() } }
                        .secondaryAction()
                        .disabled(isBusy)
                }
                if answerQueue.issue == .conflict {
                    Text("Çalışma başka bir cihazda güncellendi.").foregroundStyle(MatchTheme.muted)
                }
            }
        }
    }

    private func topicCard(action: StudyNextAction?, topic: StudyTopic?, reviewCount: Int) -> some View {
        VStack(spacing: 28) {
            HStack {
                Text(cardHeading(for: action))
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                if let topic {
                    Text(topic.level)
                        .font(.subheadline.bold())
                        .fixedSize()
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(MatchTheme.canvas, in: Capsule())
                }
            }
            .foregroundStyle(MatchTheme.muted)

            VStack(spacing: 16) {
                Image(systemName: topic?.symbol ?? "arrow.triangle.2.circlepath")
                    .font(.system(size: 54, weight: .medium))
                    .accessibilityHidden(true)
                Text(topic?.title ?? "Pekiştirme")
                    .font(.largeTitle.weight(.bold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                if let topic, topic.wordCount > 0 {
                    TopicProgress(topic: topic)
                        .padding(.top, 4)
                } else if topic == nil && reviewCount > 0 && action?.pendingResults == nil {
                    Text("\(reviewCount) soru tekrar bekliyor")
                }
            }
            .frame(maxWidth: .infinity)

            Group {
                if let action {
                    primaryAction(action)
                } else if reviewCount > 0 {
                    Button("Tekrarı başlat") { openSession { try await client.startReview() } }
                } else {
                    Text("Şu anda başlanabilecek yeni bir çalışma yok.").font(.subheadline)
                }
            }
            .buttonStyle(PrimaryButtonStyle(isBusy: isOpeningSession))
            .accessibilityValue(isOpeningSession ? Text("Oturum açılıyor…") : Text(""))
        }
        .disabled(isBusy)
        .padding(24)
        .studyCard(stacked: true)
    }

    private func cardHeading(for action: StudyNextAction?) -> LocalizedStringKey {
        if action?.pendingResults != nil { return "Oturum tamamlandı" }
        return action?.kind == .resume ? "Kaldığın yer" : "Sıradaki çalışma"
    }

    @ViewBuilder
    private func primaryAction(_ action: StudyNextAction) -> some View {
        switch action.kind {
        case .startTopic:
            Button("Başla") { openSession { try await client.continueStudy() } }
        case .resume:
            if let id = action.sessionId {
                Button(action.pendingResults == nil ? "Devam et" : "Sonuçları gör") {
                    openSession { try await client.studySession(id: id) }
                }
            } else {
                Button("Çalışmayı yenile") { Task { await refresh() } }
            }
        case .unavailable:
            Button("Bu cihazdan devam et") { isConfirmingTakeover = true }
        }
    }

    private func refresh() async {
        guard !isBusy, openedSession == nil else { return }
        isRefreshing = true
        actionError = nil
        defer { isRefreshing = false }
        await loadOverview()
    }

    private func loadOverview(openResumableSession: Bool = false) async {
        do {
            var overview = try await client.studyOverview()
            try Task.checkCancellation()
            answerQueue.synchronizeIfOwned(overview)
            reportQueue.retry()
            if openResumableSession, overview.nextAction?.kind == .resume,
                let id = overview.nextAction?.sessionId
            {
                do {
                    let session = try await client.studySession(id: id)
                    try Task.checkCancellation()
                    try answerQueue.open(session)
                    openedSession = session
                } catch APIError.httpStatus(404) {
                    overview = try await client.studyOverview()
                }
            }
            try Task.checkCancellation()
            refreshError = nil
            state = .ready(overview)
        } catch APIError.accessRequired {
            if !Task.isCancelled { state = .accessRequired }
        } catch APIError.httpStatus(401) {
            expireSession()
        } catch {
            guard !Task.isCancelled else { return }
            if case .ready = state {
                refreshError = message(for: error)
            } else {
                state = .failed(message(for: error))
            }
        }
    }

    private func openSession(replacing: Bool = false, _ request: @escaping () async throws -> StudySession) {
        guard !isBusy else { return }
        isOpeningSession = true
        actionError = nil
        Task {
            defer { isOpeningSession = false }
            do {
                let session = try await request()
                try answerQueue.open(session, replacing: replacing)
                openedSession = session
            } catch APIError.httpStatus(401) {
                expireSession()
            } catch {
                let unavailable = (error as? APIError)?.isOwnedByAnotherDevice == true
                actionError = unavailable ? nil : message(for: error)
                await loadOverview(openResumableSession: !unavailable)
            }
        }
    }

    private func expireSession() {
        answerQueue.pause()
        reportQueue.pause()
        onSessionExpired()
    }

    private func message(for error: Error) -> String {
        switch error {
        case APIError.studyRejected(_, _, let message?):
            message
        case APIError.httpStatus(404):
            "Oturum artık açık değil."
        case APIError.invalidResponse:
            "Çalışma bilgileri okunamadı."
        case is URLError:
            "Bağlantını kontrol edip yeniden dene."
        default:
            "Çalışma açılamadı. Yeniden dene."
        }
    }

    private enum LoadState {
        case loading
        case failed(String)
        case accessRequired
        case ready(StudyOverview)
    }
}

private extension StudyTopic {
    var symbol: String {
        switch topic {
        case "Actions": "figure.walk"
        case "Animals": "pawprint.fill"
        case "ArtsAndEntertainment": "theatermasks.fill"
        case "BodyAndHealth": "heart.fill"
        case "CalendarAndTime", "Days", "Months": "calendar"
        case "Clothing": "tshirt.fill"
        case "Colors": "paintpalette.fill"
        case "Countries": "globe.europe.africa.fill"
        case "Descriptions": "text.quote"
        case "Education": "graduationcap.fill"
        case "EmotionsAndPersonality": "face.smiling"
        case "FamilyAndPeople": "person.2.fill"
        case "FoodAndDrink": "fork.knife"
        case "HomeAndObjects": "house.fill"
        case "JobsAndWork": "briefcase.fill"
        case "NatureAndWeather": "cloud.sun.fill"
        case "Numbers": "number"
        case "Places": "map.fill"
        case "ShoppingAndMoney": "bag.fill"
        case "SocietyAndPolitics": "building.columns.fill"
        case "SportsAndLeisure": "soccerball"
        case "TechnologyAndMedia": "desktopcomputer"
        case "Transportation": "car.fill"
        case "TravelAndHolidays": "airplane"
        default: "book.fill"
        }
    }
}

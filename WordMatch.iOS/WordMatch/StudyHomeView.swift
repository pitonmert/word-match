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
    @State private var selectedID: Int?
    @State private var replacementID: Int?
    @State private var showsTopics = false
    @State private var showsCatalog = false
    @State private var openedSession: StudySession?
    @State private var isRefreshing = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
                        overviewContent(overview, viewportHeight: contentHeight, width: min(440, max(1, viewport.size.width - 40)))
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
        .sheet(isPresented: $showsCatalog) {
            WordCatalogView(client: client, onSessionExpired: expireSession)
        }
        .alert("Konu değiştirilsin mi?", isPresented: Binding(
            get: { replacementID != nil }, set: { if !$0 { replacementID = nil } }
        ), presenting: replacementID) { id in
            Button("Vazgeç", role: .cancel) {}
            Button("Konuyu değiştir", role: .destructive) { startTopic(id, replacing: true) }
        } message: { _ in
            Text("Açık oturum sona erecek. Kaydedilen cevapların korunacak.")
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
            Button("Kelimeler", systemImage: "book") { showsCatalog = true }
                .labelStyle(.iconOnly)
                .font(.title3)
                .foregroundStyle(MatchTheme.ink)
                .frame(width: 44, height: 44)
                .disabled(isSigningOut)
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

    private static func cards(_ topics: [StudyTopic], including home: StudyTopic?) -> [StudyTopic] {
        // A suspended topic may still have an active session or pending results.
        guard let home, !topics.contains(where: { $0.id == home.id }) else { return topics }
        return [home] + topics
    }

    private func overviewContent(_ overview: StudyOverview, viewportHeight: CGFloat, width: CGFloat) -> some View {
        let action = overview.nextAction
        let hasReview = overview.reviewQuestionCount > 0
        let canStudy = action != nil || hasReview
        let pendingResults = action?.pendingResults
        let homeTopic = overview.homeTopic
        let topics = overview.levels.flatMap(\.topics)
        let cards = Self.cards(topics, including: homeTopic)
        let topicsByID = Dictionary(uniqueKeysWithValues: cards.compactMap { topic in
            topic.id.map { ($0, topic) }
        })
        let topic = selectedID.flatMap { topicsByID[$0] } ?? homeTopic
        let showSpecialCard = homeTopic == nil
        let pageIDs = (showSpecialCard ? [0] : []) + cards.compactMap(\.id)
        let selectedIndex = pageIDs.firstIndex(of: selectedID ?? homeTopic?.id ?? 0) ?? 0

        return CenteredContent(viewportHeight: viewportHeight, spacing: 20) {
            VStack(spacing: 20) {
                if pageIDs.count > 1 && !topics.isEmpty {
                    Button("Tüm konular", systemImage: "list.bullet") { showsTopics = true }
                        .secondaryAction()
                        .disabled(isBusy)
                        .sheet(isPresented: $showsTopics) { topicList(overview.levels) }
                }
                ScrollView(.horizontal) {
                    HStack(spacing: 16) {
                        if showSpecialCard {
                            if canStudy {
                                topicCard(action: action, topic: nil, reviewCount: overview.reviewQuestionCount)
                                    .frame(width: width).accessibilityHidden(selectedID != 0).id(0)
                            } else {
                                Text(topics.isEmpty ? "Çalışılacak konu bulunamadı." :
                                     overview.curriculumCompleted ? "Tüm konuları tamamladın." :
                                     "Şu anda başlanabilecek yeni bir çalışma yok.")
                                    .font(.title2.bold())
                                    .frame(width: width).accessibilityHidden(selectedID != 0).id(0)
                            }
                        }
                        ForEach(cards.compactMap(\.id), id: \.self) { id in
                            if let item = topicsByID[id] {
                                topicCard(action: action, topic: item, reviewCount: overview.reviewQuestionCount,
                                          isPreview: id != homeTopic?.id)
                                    .frame(width: width)
                                    .accessibilityHidden(selectedID != id)
                                    .id(id)
                            }
                        }
                    }
                    .scrollTargetLayout()
                }
                .frame(width: width)
                .scrollTargetBehavior(.viewAligned(limitBehavior: .alwaysByOne))
                .scrollPosition(id: $selectedID, anchor: .center)
                .scrollIndicators(.hidden)
                .scrollDisabled(isBusy)
                .accessibilityIdentifier("study.topics")
                if pageIDs.count > 1 {
                    HStack(spacing: 12) {
                        Button("Önceki konu", systemImage: "chevron.left") {
                            if selectedIndex > 0 { select(pageIDs[selectedIndex - 1]) }
                        }
                        .frame(minWidth: 44, minHeight: 44)
                        .disabled(selectedIndex == 0)
                        Text("\(selectedIndex + 1) / \(pageIDs.count)").monospacedDigit()
                        Button("Sonraki konu", systemImage: "chevron.right") {
                            if selectedIndex + 1 < pageIDs.count { select(pageIDs[selectedIndex + 1]) }
                        }
                        .frame(minWidth: 44, minHeight: 44)
                        .disabled(selectedIndex + 1 == pageIDs.count)
                    }
                    .labelStyle(.iconOnly)
                    .font(.subheadline)
                    .foregroundStyle(MatchTheme.muted)
                    .disabled(isBusy)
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

    private func select(_ id: Int) {
        withAnimation(reduceMotion ? nil : .snappy) { selectedID = id }
    }

    private func topicList(_ levels: [StudyLevel]) -> some View {
        NavigationStack {
            List {
                ForEach(levels.indices, id: \.self) { index in
                    let topics = levels[index].topics
                    if let first = topics.first {
                        Section(first.level) {
                            ForEach(topics, id: \.id) { topic in
                                Button {
                                    if let id = topic.id { select(id) }
                                    showsTopics = false
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading) {
                                            Text(topic.title).foregroundStyle(MatchTheme.ink)
                                            Text("\(topic.introducedWordCount) / \(topic.wordCount) kelime")
                                                .font(.caption).foregroundStyle(MatchTheme.muted)
                                        }
                                        Spacer()
                                        if topic.isCompleted == true {
                                            Image(systemName: "checkmark.circle.fill")
                                                .accessibilityLabel("Tamamlandı")
                                        }
                                        if topic.id == selectedID {
                                            Image(systemName: "checkmark").accessibilityLabel("Seçili")
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Tüm konular")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Kapat") { showsTopics = false } }
        }
        .tint(MatchTheme.accent)
    }

    private func startTopic(_ id: Int, replacing: Bool) {
        guard !answerQueue.hasPendingAnswers else {
            answerQueue.retry()
            actionError = "Cevapların eşitlenince konuyu değiştirebilirsin."
            return
        }
        openSession(replacing: replacing) { try await client.startTopic(id: id, replacing: replacing) }
    }

    private func topicCard(action: StudyNextAction?, topic: StudyTopic?, reviewCount: Int,
                           isPreview: Bool = false) -> some View {
        VStack(spacing: 28) {
            HStack {
                Text(isPreview ? "Konu" : cardHeading(for: action))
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
                if isPreview, let topic, let id = topic.id {
                    if topic.isCompleted == true {
                        Label("Tamamlandı", systemImage: "checkmark.circle")
                    } else if action?.kind == .unavailable {
                        Button("Bu cihazdan devam et") { isConfirmingTakeover = true }
                    } else if answerQueue.hasPendingAnswers {
                        Button("Cevapları eşitle") { answerQueue.retry() }
                    } else {
                        Button("Başla") {
                            if action?.kind == .resume && action?.pendingResults == nil {
                                replacementID = id
                            } else {
                                startTopic(id, replacing: false)
                            }
                        }
                    }
                } else if let action {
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
            selectedID = overview.homeTopic?.id ?? 0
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
                if case APIError.studyRejected = error {
                    await loadOverview()
                } else {
                    await loadOverview(openResumableSession: !unavailable)
                }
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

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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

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
        let homeTopic = overview.homeTopic
        let topics = overview.levels.flatMap(\.topics)
        let cards = Self.cards(topics, including: homeTopic)
        let topicsByID = Dictionary(uniqueKeysWithValues: cards.compactMap { topic in
            topic.id.map { ($0, topic) }
        })
        let homeID = homeTopic?.id ?? 0
        let showSpecialCard = homeTopic == nil || (hasReview && action?.kind == .startTopic)
        let selectedTopic = selectedID.flatMap { topicsByID[$0] }
        let selectedAction = cardAction(
            for: action, topic: selectedTopic, reviewCount: overview.reviewQuestionCount,
            isPreview: selectedID != homeID
        )
        let pageCount = cards.compactMap(\.id).count + (showSpecialCard ? 1 : 0)
        let sideInset: CGFloat = 40
        let cardWidth = max(1, width - 2 * sideInset)
        let reduceMotion = self.reduceMotion

        return CenteredContent(viewportHeight: viewportHeight, spacing: 20) {
            VStack(spacing: 20) {
                if pageCount > 1 && !topics.isEmpty {
                    Button("Tüm konular", systemImage: "list.bullet") { showsTopics = true }
                        .secondaryAction()
                        .disabled(isBusy)
                        .sheet(isPresented: $showsTopics) { topicList(overview.levels) }
                }
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            if showSpecialCard {
                                topicCard(
                                    id: 0, action: homeTopic == nil ? action : nil, topic: nil, reviewCount: overview.reviewQuestionCount,
                                    emptyTitle: canStudy ? nil : overview.curriculumCompleted
                                        ? "Tüm konular tamamlandı" : "Çalışma yok"
                                )
                                .frame(width: cardWidth).accessibilityHidden(selectedID != 0).id(0)
                                .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                                    Self.cardTransition(content, phase: phase, reduceMotion: reduceMotion)
                                }
                            }
                            ForEach(cards.compactMap(\.id), id: \.self) { id in
                                if let item = topicsByID[id] {
                                    topicCard(id: id, action: action, topic: item, reviewCount: overview.reviewQuestionCount,
                                              isPreview: id != homeTopic?.id)
                                        .frame(width: cardWidth)
                                        .accessibilityHidden(selectedID != id)
                                        .id(id)
                                        .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                                            Self.cardTransition(content, phase: phase, reduceMotion: reduceMotion)
                                        }
                                }
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .frame(width: width)
                    .contentMargins(.horizontal, sideInset, for: .scrollContent)
                    .scrollTargetBehavior(.viewAligned(limitBehavior: .alwaysByOne))
                    .scrollPosition(id: $selectedID, anchor: .center)
                    .scrollIndicators(.hidden)
                    .scrollDisabled(isBusy)
                    .accessibilityIdentifier("study.topics")
                    .task(id: homeID) {
                        // Target the server-selected card after the scroll view has mounted.
                        await Task.yield()
                        guard !Task.isCancelled else { return }
                        selectedID = homeID
                        proxy.scrollTo(homeID, anchor: .center)
                    }
                }
            }
            VStack(spacing: 20) {
                if action?.kind == .unavailable {
                    Label("Çalışma başka bir cihazda açık", systemImage: "rectangle.on.rectangle")
                        .font(.subheadline)
                        .foregroundStyle(MatchTheme.muted)
                }
                if let selectedAction, selectedAction.showsLabel {
                    Text(selectedAction.title)
                        .font(.subheadline)
                        .foregroundStyle(MatchTheme.muted)
                } else if selectedID == homeID && action?.pendingResults != nil {
                    Text("Oturum tamamlandı")
                        .font(.subheadline)
                        .foregroundStyle(MatchTheme.muted)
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

    nonisolated private static func cardTransition(_ content: some VisualEffect, phase: ScrollTransitionPhase,
                                                   reduceMotion: Bool) -> some VisualEffect {
        content
            .scaleEffect(reduceMotion ? 1 : 1 - 0.08 * abs(phase.value))
            .opacity(1 - 0.22 * abs(phase.value))
    }

    private struct CardAction {
        let title: String
        var showsLabel = false
        let perform: () -> Void
    }

    private var titleLines: Int {
        switch dynamicTypeSize {
        case .accessibility4, .accessibility5: 7
        case .accessibility1, .accessibility2, .accessibility3: 5
        case .xxLarge, .xxxLarge: 3
        default: 2
        }
    }

    private var detailLines: Int {
        dynamicTypeSize.isAccessibilitySize ? 4 : 2
    }

    @ViewBuilder
    private func topicCard(id: Int, action: StudyNextAction?, topic: StudyTopic?, reviewCount: Int,
                           isPreview: Bool = false, emptyTitle: String? = nil) -> some View {
        let cardAction = cardAction(for: action, topic: topic, reviewCount: reviewCount, isPreview: isPreview)
        let title = topic?.title ?? emptyTitle ?? "Pekiştirme"
        let isSelected = selectedID == id
        let isCompleted = topic?.isCompleted == true
        let progressDescription = topic.map { "\(title), \($0.introducedWordCount) / \($0.wordCount) kelime" }
            ?? (action?.pendingResults == nil && emptyTitle == nil && reviewCount > 0
                ? "\(title), Daha önce çalıştığın kelimeleri hatırla." : title)
        let content = VStack(spacing: 16) {
            HStack {
                Spacer(minLength: 0)
                Text(topic?.level ?? "A1")
                    .font(.subheadline.bold())
                    .fixedSize()
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(MatchTheme.canvas, in: Capsule())
                    .opacity(topic == nil ? 0 : 1)
                    .accessibilityHidden(topic == nil)
            }
            .foregroundStyle(MatchTheme.muted)

            Image(systemName: topic?.symbol ?? "arrow.triangle.2.circlepath")
                .font(.system(size: 54, weight: .medium))
                .frame(width: 64, height: 64)
                .opacity(isOpeningSession && isSelected ? 0 : 1)
                .overlay {
                    if isOpeningSession && isSelected {
                        ProgressView()
                    }
                }
                .accessibilityHidden(true)

            Text(title)
                .font(.largeTitle.weight(.bold))
                .lineLimit(titleLines, reservesSpace: true)
                .frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)

            TopicProgress(
                topic: topic,
                reviewCount: action?.pendingResults == nil && emptyTitle == nil ? reviewCount : 0,
                detailLines: detailLines
            )
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .surface(corner: 28)
        .contentShape(RoundedRectangle(cornerRadius: 28))

        if !isSelected || cardAction != nil {
            Button {
                if isSelected {
                    cardAction?.perform()
                } else {
                    select(id)
                }
            } label: {
                content
            }
            .buttonStyle(.plain)
            .disabled(isBusy)
            .accessibilityLabel(cardAction?.title ?? title)
            .accessibilityValue(isOpeningSession && isSelected ? "Oturum açılıyor…" :
                                isCompleted ? "\(progressDescription), Tamamlandı" : progressDescription)
            .accessibilityIdentifier("study.topic.\(id)")
        } else {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(title)
                .accessibilityValue(isCompleted ? "\(progressDescription), Tamamlandı" : progressDescription)
                .accessibilityIdentifier("study.topic.\(id)")
        }
    }

    private func cardAction(for action: StudyNextAction?, topic: StudyTopic?, reviewCount: Int,
                            isPreview: Bool) -> CardAction? {
        if isPreview, let topic, let id = topic.id {
            if topic.isCompleted == true { return nil }
            if action?.kind == .unavailable {
                return CardAction(title: "Bu cihazdan devam et", showsLabel: true) { isConfirmingTakeover = true }
            }
            if answerQueue.hasPendingAnswers {
                return CardAction(title: "Cevapları eşitle", showsLabel: true) { answerQueue.retry() }
            }
            return CardAction(title: "Başla") {
                if action?.kind == .resume && action?.pendingResults == nil {
                    replacementID = id
                } else {
                    startTopic(id, replacing: false)
                }
            }
        }
        switch action?.kind {
        case .startTopic:
            return CardAction(title: "Başla") { openSession { try await client.continueStudy() } }
        case .resume:
            if let id = action?.sessionId {
                return CardAction(title: action?.pendingResults == nil ? "Devam et" : "Sonuçları gör") {
                    openSession { try await client.studySession(id: id) }
                }
            }
            return CardAction(title: "Çalışmayı yenile", showsLabel: true) { Task { await refresh() } }
        case .unavailable:
            return CardAction(title: "Bu cihazdan devam et", showsLabel: true) { isConfirmingTakeover = true }
        case nil:
            if reviewCount > 0 {
                return CardAction(title: "Pekiştir") { openSession { try await client.startReview() } }
            }
            return nil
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

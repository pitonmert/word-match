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
    @State private var isResolvingAnswerConflict = false
    @State private var selectedID: Int?
    @State private var showsTopics = false
    @State private var showsCatalog = false
    @State private var showsReviewPanel = false
    @State private var openedSession: StudySession?
    @State private var isRefreshing = false
    @State private var lastClosedTopicID: Int?
    @State private var navigationRevision = 0
    @State private var refreshAfterSync = false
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
        GeometryReader { screen in
            let screenCenterY = screen.frame(in: .global).midY
                + (screen.safeAreaInsets.bottom - screen.safeAreaInsets.top) / 2

            VStack(spacing: 0) {
                homeContent(screenCenterY: screenCenterY)
                    .safeAreaInset(edge: .top, spacing: 0) { header }
                    .accessibilityHidden(showsReviewPanel && canOfferReview)
                    .overlay {
                        if showsReviewPanel && canOfferReview {
                            reviewDismissArea
                        }
                    }

                reviewFooter
            }
        }
        .onChange(of: selectedID) { _, _ in navigationRevision += 1 }
        .onChange(of: canOfferReview) { _, available in
            if !available { showsReviewPanel = false }
        }
        .matchScreen()
        .task { await refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refresh() } }
        }
        .onChange(of: answerQueue.hasPendingAnswers) { _, pending in
            guard !pending, openedSession == nil else { return }
            if isRefreshing {
                refreshAfterSync = true
            } else {
                Task { await refresh() }
            }
        }
        .onChange(of: answerQueue.issue) { _, issue in
            if issue == .signedOut { expireSession() }
            if issue == .conflict { openedSession = nil }
        }
        .alert("Çalışma bu cihaza aktarılsın mı?", isPresented: $isConfirmingTakeover) {
            Button("Vazgeç", role: .cancel) {}
            Button("Devral") { openSession(replacing: true, openReview: false) { try await client.takeOverStudy() } }
        } message: {
            Text("İlerlemen korunur.")
        }
        .alert("Cevaplar eşitlenemedi", isPresented: $isResolvingAnswerConflict) {
            Button("Vazgeç", role: .cancel) {}
            Button("Sunucudan devam et", role: .destructive) {
                do {
                    try answerQueue.discardConflictedAnswers()
                    Task { await refresh() }
                } catch {
                    actionError = message(for: error)
                }
            }
        } message: {
            Text("Çalışma başka bir cihazda değişti. Gönderilemeyen cevaplar silinecek.")
        }
        .sheet(isPresented: $showsCatalog) {
            WordCatalogView(client: client, onSessionExpired: expireSession)
        }
        .fullScreenCover(item: $openedSession, onDismiss: { Task { await refresh() } }) { session in
            StudySessionView(
                session: session,
                client: client,
                answerQueue: answerQueue,
                reportQueue: reportQueue,
                onClose: {
                    lastClosedTopicID = session.topic?.id
                    openedSession = nil
                },
                onSessionExpired: expireSession
            )
        }
    }

    private func homeContent(screenCenterY: CGFloat) -> some View {
        let padding: CGFloat = 28
        return GeometryReader { viewport in
            ScrollView {
                let contentHeight = max(0, viewport.size.height - padding)
                let cardCenterY = screenCenterY - viewport.frame(in: .global).minY - padding
                Group {
                    if case .ready(let overview) = state {
                        overviewContent(overview, viewportHeight: contentHeight, cardCenterY: cardCenterY,
                                        width: min(440, max(1, viewport.size.width - 40)))
                    } else {
                        VStack(spacing: 20) { overviewStatus }
                            .frame(minHeight: contentHeight)
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
                .padding(.horizontal, 20)
                .padding(.top, padding)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .refreshable { await refresh() }
        }
        .clipped()
    }

    private var isBusy: Bool {
        isOpeningSession || isSigningOut
    }

    private enum ReviewAction: CaseIterable, Hashable {
        case start, takeOver, sync, refresh

        var title: String {
            switch self {
            case .start: "Pekiştir"
            case .takeOver: "Bu cihazdan devam et"
            case .sync: "Cevapları eşitle"
            case .refresh: "Yeniden dene"
            }
        }

        var prompt: String {
            switch self {
            case .start: "Daha önce çalıştığın kelimeleri pekiştirmek ister misin?"
            case .takeOver: "Pekiştirme başka bir cihazda açık."
            case .sync: "Cevapların eşitlenince pekiştirmeye başlayabilirsin."
            case .refresh: "Pekiştirme durumu yenilenemedi."
            }
        }
    }

    private var reviewAction: ReviewAction? {
        guard case .ready(let overview) = state, openedSession == nil else { return nil }
        if let work = overview.reviewWork, work.pendingResults != nil {
            if work.kind == .unavailable { return .takeOver }
            return answerQueue.hasPendingAnswers ? .sync : .refresh
        }
        guard overview.reviewQuestionCount > 0 else { return nil }
        if overview.nextAction?.kind == .unavailable { return .takeOver }
        return answerQueue.hasPendingAnswers ? .sync : .start
    }

    private var canOfferReview: Bool { reviewAction != nil }

    private func performReviewAction(_ action: ReviewAction) {
        toggleReviewPanel(false)
        switch action {
        case .start:
            guard canSwitchWork() else { return }
            openSession { try await client.startReview() }
        case .takeOver:
            isConfirmingTakeover = true
        case .sync:
            _ = canSwitchWork()
        case .refresh:
            Task { await refresh() }
        }
    }

    private func toggleReviewPanel(_ visible: Bool) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.28)) {
            showsReviewPanel = visible
        }
    }

    private var reviewDismissArea: some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture { toggleReviewPanel(false) }
            .accessibilityHidden(true)
    }

    private var reviewFooter: some View {
        reviewPanel
            .opacity(canOfferReview ? 1 : 0)
            .allowsHitTesting(canOfferReview)
            .accessibilityHidden(!canOfferReview)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.top, 12)
            .padding(.bottom, 20)
            .background {
                if canOfferReview && showsReviewPanel { reviewDismissArea }
            }
            .background(MatchTheme.canvas)
    }

    private var reviewPanel: some View {
        let tabWidth: CGFloat = 48
        let panelWidth: CGFloat = 280
        let shape = UnevenRoundedRectangle(topLeadingRadius: 20, bottomLeadingRadius: 20)

        return VStack(spacing: 16) {
            if let action = reviewAction, showsReviewPanel {
                if dynamicTypeSize.isAccessibilitySize {
                    ScrollView { reviewPrompt }
                        .scrollBounceBehavior(.basedOnSize)
                        .accessibilityIdentifier("study.review.prompt")
                } else {
                    reviewPrompt
                }
                Button {
                    performReviewAction(action)
                } label: {
                    reviewActionLabel
                }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityLabel(action.title)
                .accessibilityIdentifier("study.review.start")
                .disabled(isBusy)
            } else {
                if dynamicTypeSize.isAccessibilitySize {
                    Color.clear.accessibilityHidden(true)
                } else {
                    reviewPrompt.hidden()
                        .accessibilityHidden(true)
                }
                PrimaryButtonStyle.labelLayout(reviewActionLabel)
                    .hidden()
                    .accessibilityHidden(true)
            }
        }
        .padding(16)
        .frame(width: panelWidth, height: dynamicTypeSize.isAccessibilitySize ? 232 : nil)
        .allowsHitTesting(showsReviewPanel)
        .accessibilityHidden(!showsReviewPanel)
        .overlay(alignment: .trailing) {
            if canOfferReview && !showsReviewPanel {
                Button {
                    toggleReviewPanel(true)
                } label: {
                    Text("Pekiştir")
                        .font(.subheadline.weight(.semibold))
                        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                        .foregroundStyle(MatchTheme.reinforcement)
                        .fixedSize()
                        .rotationEffect(.degrees(-90))
                        .frame(width: tabWidth)
                        .frame(maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Pekiştirme seçeneklerini açar")
                .accessibilityIdentifier("study.review.tab")
                .disabled(isBusy)
                .transition(.opacity)
            }
        }
        .frame(width: showsReviewPanel ? panelWidth : tabWidth, alignment: .trailing)
        .background(MatchTheme.reinforcementSurface, in: shape)
        .overlay { shape.strokeBorder(MatchTheme.reinforcement.opacity(0.25), lineWidth: 1) }
        .clipShape(shape)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("study.review.surface")
        .accessibilityAddTraits(showsReviewPanel ? .isModal : [])
        .accessibilityAction(.escape) { toggleReviewPanel(false) }
    }

    private var reviewActionLabel: some View {
        ZStack {
            if !dynamicTypeSize.isAccessibilitySize {
                ForEach(ReviewAction.allCases, id: \.self) { action in
                    Text(action.title).hidden().accessibilityHidden(true)
                }
            }
            Text((reviewAction ?? .start).title)
        }
    }

    private var reviewPrompt: some View {
        ZStack {
            if !dynamicTypeSize.isAccessibilitySize {
                ForEach(ReviewAction.allCases, id: \.self) { action in
                    Text(action.prompt).hidden().accessibilityHidden(true)
                }
            }
            Text((reviewAction ?? .start).prompt)
        }
        .font(.subheadline)
        .foregroundStyle(MatchTheme.reinforcement)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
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

    private func overviewContent(_ overview: StudyOverview, viewportHeight: CGFloat,
                                 cardCenterY: CGFloat, width: CGFloat) -> some View {
        let action = overview.nextAction
        let hasReviewWork = overview.reviewWork != nil
        let topicAction = hasReviewWork ? nil : action
        let homeTopic = homeTopic(for: overview)
        let topics = overview.levels.flatMap(\.topics)
        let cards = Self.cards(topics, including: homeTopic).map(displayTopic)
        let topicsByID = Dictionary(uniqueKeysWithValues: cards.compactMap { topic in
            topic.id.map { ($0, topic) }
        })
        let homeID = homeTopic?.id ?? 0
        let actionTopicID = topicAction?.pendingResults?.topic?.id ?? topicAction?.topic?.id ?? homeID
        let showSpecialCard = homeTopic == nil
        let selectedTopic = selectedID.flatMap { topicsByID[$0] }
        let selectedAction = cardAction(
            for: action, topic: selectedTopic,
            isPreview: hasReviewWork || selectedID != actionTopicID, hasReviewWork: hasReviewWork
        )
        let pageCount = cards.compactMap(\.id).count + (showSpecialCard ? 1 : 0)
        let canReturnToTopic = homeTopic != nil && pageCount > 1
        let showsReturn = canReturnToTopic && selectedID != nil && selectedID != homeID
        let sideInset: CGFloat = 40
        let cardWidth = max(1, width - 2 * sideInset)
        let reduceMotion = self.reduceMotion
        let returnSpacing: CGFloat = 18
        let returnSpace: CGFloat = canReturnToTopic ? returnSpacing + 44 : 0
        let availableCardHeight = 2 * min(cardCenterY, viewportHeight - cardCenterY - returnSpace)
        let compactCard = !dynamicTypeSize.isAccessibilitySize && availableCardHeight < 340

        return ScrollViewReader { proxy in
            TopicHomeLayout(viewportHeight: viewportHeight, cardCenterY: cardCenterY, detailsSpacing: canReturnToTopic ? returnSpacing : 20) {
                VStack {
                    if pageCount > 1 && !topics.isEmpty {
                        Button("Tüm konular", systemImage: "list.bullet") { showsTopics = true }
                            .secondaryAction()
                            .disabled(isBusy)
                            .sheet(isPresented: $showsTopics) { topicList(overview.levels) }
                    }
                }
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        if showSpecialCard {
                            topicCard(
                                id: 0, action: topicAction, topic: nil, compact: compactCard,
                                emptyTitle: topicAction?.pendingResults != nil ? "Çalışma tamamlandı"
                                    : topicAction != nil ? "Devam eden çalışma"
                                    : overview.curriculumCompleted ? "Tüm konular tamamlandı" : "Çalışma yok"
                            )
                            .frame(width: cardWidth).accessibilityHidden(selectedID != 0).id(0)
                            .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                                Self.cardTransition(content, phase: phase, reduceMotion: reduceMotion)
                            }
                        }
                        ForEach(cards.compactMap(\.id), id: \.self) { id in
                            if let item = topicsByID[id] {
                                topicCard(id: id, action: action, topic: item, compact: compactCard,
                                          isPreview: hasReviewWork || id != actionTopicID, hasReviewWork: hasReviewWork)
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
                .task {
                    // Target the server-selected card after the scroll view has mounted.
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    selectedID = homeID
                    proxy.scrollTo(homeID, anchor: .center)
                }
                VStack(spacing: 20) {
                    if canReturnToTopic {
                        Button {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.4)) {
                                selectedID = homeID
                            }
                        } label: {
                            Label("Kaldığın yere dön", systemImage: "arrow.uturn.backward")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(MatchTheme.accent)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 8)
                                .frame(minHeight: 44)
                                .background(MatchTheme.accent.opacity(0.12), in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Kaldığın yere dön")
                        .accessibilityIdentifier("study.returnToTopic")
                        .opacity(showsReturn ? 1 : 0)
                        .allowsHitTesting(showsReturn)
                        .accessibilityHidden(!showsReturn)
                        .disabled(isBusy)
                    }
                    if topicAction?.kind == .unavailable {
                        Label("Çalışma başka bir cihazda açık", systemImage: "rectangle.on.rectangle")
                            .font(.subheadline)
                            .foregroundStyle(MatchTheme.muted)
                    }
                    if let selectedAction, selectedAction.showsLabel {
                        Text(selectedAction.title)
                            .font(.subheadline)
                            .foregroundStyle(MatchTheme.muted)
                    } else if selectedID == homeID && topicAction?.pendingResults != nil {
                        Text("Çalışma tamamlandı")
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
                                            Text(displayTopic(topic).progressLabel)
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

    private func canSwitchWork() -> Bool {
        guard answerQueue.hasPendingAnswers else { return true }
        if answerQueue.issue == .conflict {
            isResolvingAnswerConflict = true
        } else {
            answerQueue.retry()
            actionError = "Cevapların eşitlenince başka bir çalışmaya geçebilirsin."
        }
        return false
    }

    private func startTopic(_ id: Int, replacing: Bool) {
        guard canSwitchWork() else { return }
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

    @ViewBuilder
    private func topicCard(id: Int, action: StudyNextAction?, topic: StudyTopic?, compact: Bool,
                           isPreview: Bool = false, hasReviewWork: Bool = false, emptyTitle: String? = nil) -> some View {
        let cardAction = cardAction(for: action, topic: topic, isPreview: isPreview, hasReviewWork: hasReviewWork)
        let title = topic?.title ?? emptyTitle ?? "Çalışma"
        let isSelected = selectedID == id
        let isCompleted = topic?.isCompleted == true
        let percentage = topic?.percentage ?? 0
        let progressDescription = topic.map { "\(title), \($0.level), yüzde \(percentage), \($0.progressLabel)" }
            ?? title
        let content = VStack(spacing: compact ? 10 : 16) {
            HStack {
                Text(topic?.level ?? "A1")
                    .font(.subheadline.bold())
                    .fixedSize()
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(MatchTheme.canvas, in: Capsule())
                    .opacity(topic == nil ? 0 : 1)
                    .accessibilityHidden(topic == nil)
                Spacer(minLength: 0)
                Text("%\(percentage)")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .opacity(topic == nil ? 0 : 1)
            }
            .foregroundStyle(MatchTheme.muted)

            Image(systemName: topic?.symbol ?? "arrow.triangle.2.circlepath")
                .font(.system(size: compact ? 42 : 54, weight: .medium))
                .frame(width: compact ? 52 : 64, height: compact ? 52 : 64)
                .opacity(isOpeningSession && isSelected ? 0 : 1)
                .overlay {
                    if isOpeningSession && isSelected {
                        ProgressView()
                    }
                }
                .accessibilityHidden(true)

            Text(title)
                .font((compact ? Font.title : Font.largeTitle).weight(.bold))
                .lineLimit(titleLines, reservesSpace: true)
                .frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)

            MatchProgress(count: topic?.correctQuestionCount ?? 0, total: topic?.questionCount ?? 0)
                .opacity(topic == nil ? 0 : 1)
        }
        .padding(compact ? 16 : 24)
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
            .disabled(isBusy || (isSelected && isRefreshing))
            .accessibilityLabel(cardAction?.title ?? title)
            .accessibilityValue(isOpeningSession && isSelected ? "Çalışma açılıyor…" :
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

    private func cardAction(for action: StudyNextAction?, topic: StudyTopic?,
                            isPreview: Bool, hasReviewWork: Bool = false) -> CardAction? {
        if hasReviewWork && topic == nil { return nil }
        if isPreview, let topic, let id = topic.id {
            let isSuspended = isSuspendedTopic(id)
            if topic.isCompleted == true && !isSuspended { return nil }
            if action?.kind == .unavailable {
                return CardAction(title: "Bu cihazdan devam et", showsLabel: true) { isConfirmingTakeover = true }
            }
            if answerQueue.hasPendingAnswers {
                return CardAction(title: "Cevapları eşitle", showsLabel: true) { _ = canSwitchWork() }
            }
            return CardAction(title: isSuspended ? "Devam et" : "Başla") {
                startTopic(id, replacing: false)
            }
        }
        switch action?.kind {
        case .startTopic, nil:
            if let topic, let id = topic.id, isSuspendedTopic(id) {
                return CardAction(title: "Devam et") { startTopic(id, replacing: false) }
            }
            if let topic, let id = topic.id, topic.isCompleted != true {
                return CardAction(title: "Başla") {
                    if action?.topic?.id == id {
                        guard canSwitchWork() else { return }
                        openSession { try await client.continueStudy() }
                    } else {
                        startTopic(id, replacing: false)
                    }
                }
            }
            return nil
        case .resume:
            if let id = action?.sessionId {
                let title = action?.pendingResults != nil ? "Sonuçları gör"
                    : action?.hasAnswers == false && !answerQueue.hasPendingAnswers(for: id) ? "Başla" : "Devam et"
                return CardAction(title: title) {
                    openSession { try await client.studySession(id: id) }
                }
            }
            return CardAction(title: "Çalışmayı yenile", showsLabel: true) { Task { await refresh() } }
        case .unavailable:
            return CardAction(title: "Bu cihazdan devam et", showsLabel: true) { isConfirmingTakeover = true }
        }
    }

    private func displayTopic(_ topic: StudyTopic) -> StudyTopic {
        guard answerQueue.issue != .conflict, topic.id == lastClosedTopicID,
              let projected = answerQueue.projectedTopic,
              projected.id == topic.id, projected.correctQuestionCount >= topic.correctQuestionCount
        else { return topic }
        return projected
    }

    private func homeTopic(for overview: StudyOverview) -> StudyTopic? {
        if let action = overview.nextAction, let id = action.sessionId,
           action.hasAnswers == false, answerQueue.hasPendingAnswers(for: id),
           let topic = action.topic {
            return topic
        }
        return overview.homeTopic
    }

    private func isSuspendedTopic(_ id: Int) -> Bool {
        guard case .ready(let overview) = state else { return false }
        return overview.suspendedTopicIds?.contains(id) == true
    }

    private func refresh() async {
        guard !isBusy, !isRefreshing, openedSession == nil else { return }
        isRefreshing = true
        actionError = nil
        defer { isRefreshing = false }
        repeat {
            refreshAfterSync = false
            await loadOverview()
        } while refreshAfterSync && openedSession == nil && !Task.isCancelled
    }

    private func loadOverview(openResumableSession: Bool = false) async {
        let revision = navigationRevision
        do {
            var overview = try await client.studyOverview()
            try Task.checkCancellation()
            answerQueue.synchronizeIfOwned(overview)
            reportQueue.retry()
            if let work = overview.reviewWork, work.pendingResults != nil,
               work.kind == .resume, let id = work.sessionId, !answerQueue.hasPendingAnswers {
                do {
                    try await client.releaseResults(sessionID: id)
                } catch APIError.httpStatus(404) {
                    // The reservation was already released.
                }
                overview = try await client.studyOverview()
            }
            if openResumableSession, overview.reviewWork == nil,
               overview.nextAction?.kind == .resume,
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
            let home = homeTopic(for: overview)
            let homeID = home?.id ?? 0
            let selectedExists = selectedID.map { id in
                id == homeID || overview.levels.flatMap(\.topics).contains { $0.id == id }
            } ?? false
            let previousHomeID: Int?
            if case .ready(let previous) = state {
                previousHomeID = homeTopic(for: previous)?.id ?? 0
            } else {
                previousHomeID = nil
            }
            if !selectedExists || (previousHomeID != homeID && revision == navigationRevision) {
                selectedID = homeID
            }
            if !answerQueue.hasPendingAnswers && !refreshAfterSync { lastClosedTopicID = nil }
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

    private func openSession(replacing: Bool = false, openReview: Bool = true, _ request: @escaping () async throws -> StudySession) {
        guard !isBusy, !isRefreshing else { return }
        if !replacing, answerQueue.issue == .conflict, !canSwitchWork() { return }
        isOpeningSession = true
        actionError = nil
        Task {
            defer { isOpeningSession = false }
            do {
                let session = try await request()
                try answerQueue.open(session, replacing: replacing)
                if session.mode == .review, session.status == .completed, !answerQueue.hasPendingAnswers {
                    try await client.releaseResults(sessionID: session.id)
                    await loadOverview()
                } else if session.mode == .review && !openReview {
                    await loadOverview()
                } else {
                    openedSession = session
                }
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
            "Çalışma artık açık değil."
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


private struct TopicHomeLayout: Layout {
    let viewportHeight: CGFloat
    let cardCenterY: CGFloat
    let detailsSpacing: CGFloat
    private let spacing: CGFloat = 20

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        let contentProposal = ProposedViewSize(width: width, height: nil)
        let sizes = subviews.map { $0.sizeThatFits(contentProposal) }
        let cardTop = cardTop(pickerHeight: sizes[0].height, cardHeight: sizes[1].height)
        let detailsHeight = sizes[2].height == 0 ? 0 : detailsSpacing + sizes[2].height
        return CGSize(width: width, height: max(viewportHeight, cardTop + sizes[1].height + detailsHeight))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let contentProposal = ProposedViewSize(width: bounds.width, height: nil)
        let sizes = subviews.map { $0.sizeThatFits(contentProposal) }
        let cardTop = cardTop(pickerHeight: sizes[0].height, cardHeight: sizes[1].height)
        subviews[0].place(at: CGPoint(x: bounds.midX, y: bounds.minY + cardTop - pickerSpace(sizes[0].height)),
                          anchor: .top, proposal: contentProposal)
        subviews[1].place(at: CGPoint(x: bounds.midX, y: bounds.minY + cardTop),
                          anchor: .top, proposal: contentProposal)
        subviews[2].place(at: CGPoint(x: bounds.midX, y: bounds.minY + cardTop + sizes[1].height + detailsSpacing),
                          anchor: .top, proposal: contentProposal)
    }

    private func pickerSpace(_ height: CGFloat) -> CGFloat {
        height > 0 ? height + spacing : 0
    }

    private func cardTop(pickerHeight: CGFloat, cardHeight: CGFloat) -> CGFloat {
        let minimumTop = pickerSpace(pickerHeight)
        let maximumTop = max(minimumTop, viewportHeight - cardHeight)
        return min(maximumTop, max(minimumTop, cardCenterY - cardHeight / 2))
    }
}

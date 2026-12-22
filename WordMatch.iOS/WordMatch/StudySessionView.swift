import SwiftUI

struct StudySessionView: View {
    private let access: CloudflareAccess?
    @State private var model: StudySessionModel
    @State private var isConfirmingDeferral = false
    @State private var restoreFocusAfterDeferral = false
    @State private var scrollPosition = ScrollPosition(edge: .top)
    @State private var isWriting = false
    @State private var accessoryHeight: CGFloat = 0
    @State private var writtenFieldWidth: CGFloat = 0
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(
        session: StudySession,
        client: APIClient,
        answerQueue: StudyAnswerQueue,
        reportQueue: StudyReportQueue,
        onClose: @escaping () -> Void,
        onSessionExpired: @escaping () -> Void
    ) {
        access = client.access
        _model = State(initialValue: StudySessionModel(
            session: session,
            client: client,
            answerQueue: answerQueue,
            reportQueue: reportQueue,
            onClose: onClose,
            onSessionExpired: onSessionExpired
        ))
    }

    var body: some View {
        let advanceKey = automaticAdvanceKey
        VStack(spacing: 0) {
            if !model.isShowingResults { questionHeader }
            GeometryReader { viewport in
                let padding: CGFloat = 16
                let scrollHeight = max(0, viewport.size.height - (showsSessionAccessory ? accessoryHeight : 0))
                ScrollView {
                    CenteredContent(
                        viewportHeight: scrollHeight - 2 * padding,
                        spacing: 20,
                        // Keep the question and summary anchored when the accessory disappears.
                        centeringHeight: viewport.size.height - accessoryHeight - 2 * padding
                    ) {
                        VStack(spacing: 20) {
                            sessionContent
                        }
                        VStack(spacing: 20) {
                            sessionDetails
                            sessionStatus
                        }
                    }
                    .frame(maxWidth: 520)
                    .padding(.horizontal, 20)
                    .padding(.vertical, padding)
                    .frame(maxWidth: .infinity)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.never)
                .scrollPosition($scrollPosition)
                .frame(height: scrollHeight)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .overlay(alignment: .bottom) {
                    VStack(spacing: 0) { sessionAccessory }
                        .frame(maxWidth: 520)
                        .padding(.horizontal, 20)
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                            accessoryHeight = height
                        }
                        .allowsHitTesting(showsSessionAccessory)
                }
            }

            sessionActions
                .actionArea()
        }
        .matchScreen()
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.isShowingResults)
        .onChange(of: model.displayedQuestion?.position) { _, _ in
            scrollPosition.scrollTo(edge: .top)
        }
        .onChange(of: model.isShowingResults) { _, _ in
            scrollPosition.scrollTo(edge: .top)
        }
        .alert("Yazma soruları ertelensin mi?", isPresented: $isConfirmingDeferral) {
            Button("Vazgeç", role: .cancel) {
                if restoreFocusAfterDeferral, isDisplayingWrittenQuestion {
                    isWriting = true
                }
            }
            Button("Ertele", action: model.deferWriting)
                .disabled(model.hasPendingAnswers)
        } message: {
            Text("Bu çalışma sonuçlanır. Yazma soruları 10 dakika sonra yeniden açılır.")
        }
        .onChange(of: isDisplayingWrittenQuestion, initial: true) { _, isWritten in
            isWriting = isWritten
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.requestSync() }
        }
        .task(id: advanceKey) {
            guard let advanceKey else { return }
            do {
                try await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, automaticAdvanceKey == advanceKey else { return }
                model.advance()
            } catch {
                // The question, visibility or eligibility changed during feedback.
            }
        }
    }

    private struct AutomaticAdvanceKey: Equatable {
        let sessionId: UUID
        let position: Int
    }

    private var automaticAdvanceKey: AutomaticAdvanceKey? {
        guard scenePhase == .active, !voiceOverEnabled,
              !model.isBlocked, model.errorMessage == nil,
              let feedback = model.feedback, feedback.outcome == .correct,
              model.session.status == .active, let next = model.session.question,
              isDisplayingRetry == isRetryQuestion(next),
              !model.reportQueue.contains(sessionId: model.session.id, position: feedback.question.position)
        else { return nil }

        return AutomaticAdvanceKey(sessionId: model.session.id, position: feedback.question.position)
    }

    private var isDisplayingWrittenQuestion: Bool {
        model.displayedQuestion?.kind == .written
    }

    private var showsSessionAccessory: Bool {
        if model.isShowingResults { return model.session.summary.canReview || model.session.summary.canStartTopic }
        return isDisplayingWrittenQuestion && !dynamicTypeSize.isAccessibilitySize
            && (model.feedback == nil || automaticAdvanceKey != nil) && !model.operationInProgress
    }

    @ViewBuilder
    private var sessionContent: some View {
        if model.isShowingResults {
            StudyResultsView(session: model.session)
                .id(model.session.id)
        } else if let question = model.displayedQuestion {
            questionContent(question)
        } else {
            Text("Çalışma artık açık değil.")
        }
    }

    private var writtenDifference: WrittenAnswerDifference? {
        guard let feedback = model.feedback, feedback.question.kind == .written,
              feedback.outcome == .wrong, let answer = feedback.selectedAnswer
        else { return nil }

        let candidates = feedback.acceptedAnswers
            ?? (feedback.correctAnswer.contains(", ") ? [] : [feedback.correctAnswer])
        return .compare(answer, acceptedAnswers: candidates)
    }

    private var writtenDifferenceFits: Bool {
        guard let difference = writtenDifference, writtenFieldWidth > 0 else { return false }
        let text = difference.givenSegments.map(\.text).joined()
        return (text as NSString).size(withAttributes: [.font: WrittenAnswerField.answerFont]).width
            <= writtenFieldWidth - 2
    }

    private func correctionText(_ segments: [WrittenAnswerDifference.Segment]) -> Text {
        var result = AttributedString()
        for segment in segments {
            var part = AttributedString(segment.text)
            switch segment.kind {
            case .unchanged: part.foregroundColor = MatchTheme.ink
            case .inserted: part.foregroundColor = MatchTheme.success
            case .removed: part.foregroundColor = MatchTheme.error
            }
            result += part
        }
        return Text(result)
    }

    @ViewBuilder
    private var sessionDetails: some View {
        if model.isShowingResults {
            if model.hasPendingAnswers {
                Text("Cevaplar eşitleniyor…").font(.footnote).foregroundStyle(MatchTheme.muted)
            } else if model.operationInProgress {
                Text("Çalışma güncelleniyor…").font(.footnote).foregroundStyle(MatchTheme.muted)
            }
        } else if let question = model.displayedQuestion {
            if let feedback = model.feedback {
                if question.kind == .written {
                    if let difference = writtenDifference, !writtenDifferenceFits {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Cevabın")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(MatchTheme.muted)
                            correctionText(difference.givenSegments)
                                .font(.system(.title3, design: .rounded))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .surface()
                        .accessibilityIdentifier("study.writtenDifference")
                    }
                    let corrections = feedback.writtenCorrections
                    if !corrections.isEmpty {
                        writtenCorrections(corrections, difference: writtenDifference)
                    }
                } else if feedback.correctIndex == nil {
                    correctAnswer(feedback.correctAnswer)
                }
            }
            if question.kind == .written && dynamicTypeSize.isAccessibilitySize
                && (model.feedback == nil || automaticAdvanceKey != nil) {
                writingSecondaryActions(question)
                    .padding(.top, 6)
            }
        }
    }

    @ViewBuilder
    private var sessionStatus: some View {
        if let errorMessage = model.errorMessage {
            Text(errorMessage)
                .multilineTextAlignment(.center)
                .foregroundStyle(MatchTheme.error)
        }
        if model.needsSync {
            if model.needsAccess, let access {
                CloudflareSignInButton(access: access, onSuccess: model.requestSync)
                    .disabled(model.operationInProgress)
            } else {
                Button("Yeniden dene", action: model.requestSync)
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(model.operationInProgress)
            }
        } else if model.queueIssue == .conflict {
            Text("Çalışma güncellendi. Ana ekrandan yeniden açabilirsin.")
                .multilineTextAlignment(.center)
                .foregroundStyle(MatchTheme.muted)
            Button("Çalışmayı kapat", action: model.close)
                .secondaryAction()
        } else if model.hasPendingAnswers, model.queueIssue == .access, let access {
            CloudflareSignInButton(access: access, onSuccess: model.requestSync)
        } else if model.hasPendingAnswers, model.queueIssue == .storage {
            Button("Cevapları yeniden eşitle", action: model.requestSync)
                .secondaryAction()
        }
    }

    private var questionHeader: some View {
        let progress = model.session.progress
        let firstRoundTotal = model.session.firstRoundQuestionCount ?? progress.totalCount
        let isRetry = isDisplayingRetry
        let isReview = !isRetry && (model.session.mode == .review || model.displayedQuestion?.isIntroduction == false)
        let tint = isRetry ? MatchTheme.warning : isReview ? MatchTheme.reinforcement : MatchTheme.muted
        let total = isRetry ? max(0, progress.totalCount - firstRoundTotal) : firstRoundTotal
        let answered = isRetry ? max(0, progress.answeredCount - firstRoundTotal) : min(progress.answeredCount, firstRoundTotal)
        let stage = isRetry ? "Yeniden dene" : isReview ? "Pekiştirme" : "Pratik"
        return HStack(spacing: 12) {
            Button(action: model.close) {
                Image(systemName: "xmark")
                    .frame(width: 44, height: 44)
                    .surface(corner: 22)
                    .contentShape(Circle())
            }
            .accessibilityLabel("Kapat")
            .disabled(model.operationInProgress)

            Image(systemName: isRetry ? "arrow.uturn.backward" : isReview ? "arrow.clockwise" : "book")
                .foregroundStyle(tint)
                .frame(width: 20)
                .accessibilityLabel(stage)
                .accessibilityIdentifier(isRetry ? "study.retry" : isReview ? "study.reinforcement" : "study.normal")

            VStack(alignment: .leading, spacing: 4) {
                Text(stage)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .accessibilityIdentifier(isRetry ? "study.retry.remaining" : "study.stage")
                    .accessibilityValue("\(total) sorudan \(answered) tanesi cevaplandı")

                MatchProgress(count: answered, total: total, tint: tint)

            }

            if let question = model.displayedQuestion {
                let marked = model.reportQueue.contains(sessionId: model.session.id, position: question.position)
                let sent = model.reportQueue.isSent(sessionId: model.session.id, position: question.position)
                Button(action: model.reportQuestion) {
                    Image(systemName: marked ? "flag.fill" : "flag")
                        .foregroundStyle(marked ? MatchTheme.accent : MatchTheme.ink)
                        .frame(width: 44, height: 44)
                        .surface(corner: 22)
                        .contentShape(Circle())
                }
                .accessibilityLabel("Soruyu incelemeye ekle")
                .accessibilityValue(marked ? (sent ? "Kaydedildi" : "Gönderilmeyi bekliyor") : "")
                .accessibilityIdentifier("study.report")
                .disabled(marked || model.operationInProgress)
            }
        }
        .buttonStyle(.plain)
        .font(.body.weight(.semibold))
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .frame(maxWidth: 520)
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func questionContent(_ question: StudyQuestion) -> some View {
        Text(question.prompt)
            .font(question.prompt.count > 26 ? .title2.bold() : .largeTitle.bold())
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
            .accessibilityHint(question.dimension.direction)
            .padding(.horizontal, 18)
            .padding(.vertical, question.kind == .written ? 14 : 24)
            .frame(maxWidth: .infinity, minHeight: question.kind == .written ? 88 : 120)
            .studyCard()

        if question.kind == .multipleChoice {
            options(question)
                .disabled(model.isBlocked)
        } else {
            writtenContent(question)
        }
    }

    private func options(_ question: StudyQuestion) -> some View {
        VStack(spacing: 12) {
            ForEach(question.options.indices, id: \.self) { index in
                let label = question.options[index]
                if let feedback = model.feedback {
                    let outcome = feedback.optionOutcome(at: index)
                    answerRow(label, index: index, outcome: outcome)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(answerLabel(label, outcome: outcome))
                        .accessibilityValue(outcome?.title ?? "")
                        .accessibilityIdentifier("study.optionResult.\(index)")
                } else {
                    Button {
                        model.submit(question, selectedIndex: index)
                    } label: {
                        answerRow(label, index: index)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("study.option.\(index)")
                }
            }
        }
    }

    private func answerRow(_ label: String, index: Int? = nil, outcome: StudyOutcome? = nil) -> some View {
        let isMuted = model.feedback != nil && outcome == nil
        let highlight = outcome?.color
        let shape = RoundedRectangle(cornerRadius: 18)
        return HStack(spacing: 14) {
            if let index, !dynamicTypeSize.isAccessibilitySize {
                Text(String(UnicodeScalar(65 + index) ?? "?"))
                    .font(.subheadline.bold())
                    .foregroundStyle(highlight ?? MatchTheme.muted)
                    .frame(width: 32, height: 32)
                    .background((highlight ?? MatchTheme.muted).opacity(0.09), in: Circle())
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                if outcome == .review, index == nil {
                    Text("Doğru cevap")
                        .font(.caption.bold())
                        .foregroundStyle(MatchTheme.warning)
                        .accessibilityHidden(true)
                }
                Text(label)
                    .font(.title3.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(isMuted ? MatchTheme.muted : MatchTheme.ink)
                    .accessibilityLabel(answerLabel(label, outcome: outcome))
                    .accessibilityValue(outcome?.title ?? "")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if index != nil || outcome != nil {
                Image(systemName: "eye.fill")
                    .font(.title2)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .hidden()
                    .overlay {
                        if let outcome {
                            Image(systemName: outcome == .review ? "eye.fill" : outcome.symbol)
                                .font(.title2)
                                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                                .foregroundStyle(outcome.color)
                        }
                    }
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(minHeight: 62)
        .background(highlight?.opacity(0.09) ?? .clear, in: shape)
        .surface(border: highlight)
        .contentShape(shape)
    }

    private func answerLabel(_ label: String, outcome: StudyOutcome?) -> String {
        switch outcome {
        case .wrong: "Verdiğin cevap: \(label)"
        case .correct, .review: "Doğru cevap: \(label)"
        case nil: label
        }
    }

    private func writtenContent(_ question: StudyQuestion) -> some View {
        let feedback = model.feedback
        let outcome = feedback?.outcome
        let text = feedback.map {
            $0.outcome == .review ? $0.outcome.title : ($0.selectedAnswer ?? "")
        } ?? model.draft
        let canEdit = feedback == nil && !model.isBlocked
        return WrittenAnswerField(
            text: text,
            isFocused: $isWriting,
            outcome: outcome,
            canEdit: canEdit,
            onEdit: model.updateDraft,
            onSubmit: { model.submit(question, writtenAnswer: model.trimmedDraft) }
        )
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width in
            writtenFieldWidth = width
        }
        .overlay {
            if let difference = writtenDifference {
                correctionText(difference.givenSegments)
                    .font(.system(.title3, design: .rounded))
                    .lineLimit(1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .allowsHitTesting(canEdit)
        .overlay {
            if let outcome {
                Color.clear
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isStaticText)
                    .accessibilityLabel(text)
                    .accessibilityValue(outcome == .review ? "" : outcome.title)
                    .accessibilityIdentifier("study.writtenFeedback")
            }
        }
        .padding(.horizontal, 40)
        .padding(.vertical, 16)
        .frame(minHeight: 58)
        .surface(border: outcome?.color ?? (isWriting ? MatchTheme.accent : nil))
        .overlay(alignment: .trailing) {
            if let outcome {
                Image(systemName: outcome == .review ? "eye.fill" : outcome.symbol)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(outcome.color)
                    .padding(.trailing, 16)
                    .accessibilityHidden(true)
            }
        }
    }

    private func writingSecondaryActions(_ question: StudyQuestion, isVisible: Bool = true) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 28) { writingActions(question, isVisible: isVisible) }
            VStack(spacing: 10) { writingActions(question, isVisible: isVisible) }
        }
        .disabled(model.isBlocked || automaticAdvanceKey != nil)
    }

    @ViewBuilder
    private func writingActions(_ question: StudyQuestion, isVisible: Bool) -> some View {
        revealButton(question, isVisible: isVisible)
        if question.dimension == .writtenRecall, model.session.firstRoundQuestionCount == nil {
            secondaryButton("Şimdi yazamam", symbol: "clock", isVisible: isVisible && model.feedback == nil, muted: true) {
                restoreFocusAfterDeferral = isWriting
                isWriting = false
                isConfirmingDeferral = true
            }
            .disabled(model.hasPendingAnswers)
        }
    }

    private func writtenCorrections(_ answers: [String], difference: WrittenAnswerDifference?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(answers.count == 1 ? "Doğru cevap" : "Kabul edilen cevaplar")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(MatchTheme.muted)
                .accessibilityAddTraits(.isHeader)
            ForEach(answers.indices, id: \.self) { index in
                let answer = answers[index]
                let display = difference.flatMap { $0.matchedAnswer == answer ? $0.correctedSegments : nil }
                (display.map { correctionText($0) } ?? Text(answer))
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(answer)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .surface()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("study.writtenCorrections")
    }

    private func correctAnswer(_ answer: String) -> some View {
        Label("Doğru cevap: \(answer)", systemImage: StudyOutcome.correct.symbol)
            .labelStyle(.titleAndIcon)
            .font(.headline)
            .foregroundStyle(MatchTheme.success)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(MatchTheme.success.opacity(0.09), in: RoundedRectangle(cornerRadius: 18))
    }

    private func revealButton(_ question: StudyQuestion, isVisible: Bool = true) -> some View {
        secondaryButton("Cevabı göster", symbol: "eye", isVisible: isVisible) {
            model.submit(question)
        }
        .disabled(model.isBlocked || automaticAdvanceKey != nil)
        .opacity(automaticAdvanceKey != nil ? 0.45 : 1)
    }

    @ViewBuilder
    private func secondaryButton(
        _ title: LocalizedStringKey, symbol: String, isVisible: Bool, muted: Bool = false, action: @escaping () -> Void
    ) -> some View {
        let label = Label(title, systemImage: symbol)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        if isVisible {
            Button(action: action) { label }.secondaryAction(muted: muted)
        } else {
            label.secondaryAction(muted: muted).hidden()
        }
    }

    @ViewBuilder
    private var sessionActions: some View {
        if model.isShowingResults {
            Button("Ana ekrana dön", action: model.returnHome)
                .buttonStyle(PrimaryButtonStyle(isProminent: !model.session.summary.canContinue))
                .disabled(model.operationInProgress)
        } else if let question = model.displayedQuestion, question.kind == .written {
            Button {
                if model.feedback != nil {
                    model.advance()
                } else {
                    model.submit(question, writtenAnswer: model.trimmedDraft)
                }
            } label: {
                ZStack {
                    Text("Cevabı gönder").hidden()
                    Text("Sonraki soru").hidden()
                    Text("Bitir").hidden()
                    Text("Tekrar dene").hidden()
                    Text(model.feedback == nil || automaticAdvanceKey != nil ? "Cevabı gönder" : feedbackActionTitle)
                }
            }
            .buttonStyle(PrimaryButtonStyle(isBusy: model.operationInProgress))
            .accessibilityLabel(Text(model.feedback == nil || automaticAdvanceKey != nil ? "Cevabı gönder" : feedbackActionTitle))
            .accessibilityValue(model.operationInProgress ? Text("Çalışma güncelleniyor…") : Text(""))
            .disabled(model.isBlocked || automaticAdvanceKey != nil || (model.feedback == nil && model.trimmedDraft.isEmpty))
        } else if let question = model.displayedQuestion {
            ZStack {
                revealButton(question)
                    .visibleInLayout(!model.operationInProgress && (model.feedback == nil || automaticAdvanceKey != nil))
                    .disabled(model.needsSync)
                if automaticAdvanceKey == nil && (model.operationInProgress || model.feedback != nil) {
                    Button(action: model.advance) {
                        feedbackButtonLabel
                    }
                    .buttonStyle(PrimaryButtonStyle(isBusy: model.operationInProgress))
                    .accessibilityLabel(Text(model.operationInProgress ? "Çalışma güncelleniyor…" : feedbackActionTitle))
                    .disabled(model.isBlocked)
                } else {
                    PrimaryButtonStyle.labelLayout(feedbackButtonLabel)
                        .hidden()
                        .accessibilityHidden(true)
                }
            }
        } else {
            Button("Ana ekrana dön", action: model.close)
                .buttonStyle(PrimaryButtonStyle())
                .disabled(model.operationInProgress)
        }
    }

    private var feedbackButtonLabel: some View {
        ZStack {
            Text("Sonraki soru").hidden()
            Text("Bitir").hidden()
            Text("Tekrar dene").hidden()
            Text(feedbackActionTitle)
        }
    }

    private var feedbackActionTitle: LocalizedStringKey {
        if model.session.status == .completed {
            return "Bitir"
        }
        if !isDisplayingRetry, isRetryQuestion(model.session.question) { return "Tekrar dene" }
        return "Sonraki soru"
    }

    private var isDisplayingRetry: Bool {
        isRetryQuestion(model.displayedQuestion)
    }

    private func isRetryQuestion(_ question: StudyQuestion?) -> Bool {
        guard let question, let firstRoundCount = model.session.firstRoundQuestionCount else { return false }
        return question.position >= firstRoundCount
    }

    @ViewBuilder
    private var sessionAccessory: some View {
        if model.isShowingResults {
            Group {
                if showsSessionAccessory {
                    VStack(spacing: 8) {
                        if model.session.summary.canReview {
                            Text("Daha önce çalıştığın kelimeleri hatırla.")
                                .font(.subheadline)
                                .foregroundStyle(MatchTheme.muted)
                            Button("Pekiştir") { model.continueStudy(review: true) }
                                .buttonStyle(PrimaryButtonStyle())
                                .accessibilityIdentifier("study.results.review")
                        }
                        if model.session.summary.canStartTopic {
                            Button("Pratiğe devam et") { model.continueStudy() }
                                .buttonStyle(PrimaryButtonStyle(isProminent: !model.session.summary.canReview))
                                .accessibilityIdentifier("study.results.continue")
                        }
                    }
                    .disabled(model.operationInProgress || model.needsSync || model.hasPendingAnswers)
                } else {
                    PrimaryButtonStyle.labelLayout(Text("Pratiğe devam et")).hidden()
                }
            }
            .padding(.bottom, 4)
        } else if let question = model.displayedQuestion, question.kind == .written, !dynamicTypeSize.isAccessibilitySize {
            writingSecondaryActions(question, isVisible: showsSessionAccessory)
                .padding(.bottom, 4)
        }
    }
}

private struct WrittenAnswerField: UIViewRepresentable {
    let text: String
    @Binding var isFocused: Bool
    let outcome: StudyOutcome?
    let canEdit: Bool
    let onEdit: (String) -> Void
    let onSubmit: () -> Void

    static var answerFont: UIFont {
        let font = UIFont.preferredFont(forTextStyle: .title3)
        return font.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: 0) } ?? font
    }

    func makeUIView(context: Context) -> Field {
        let field = Field()
        field.font = Self.answerFont
        field.adjustsFontForContentSizeCategory = true
        field.textAlignment = .center
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.returnKeyType = .send
        field.accessibilityLabel = String(localized: "İngilizce karşılığını yaz")
        field.accessibilityIdentifier = "study.writtenAnswer"
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.edit), for: .editingChanged)
        return field
    }

    func updateUIView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        if field.text != text { field.text = text }
        let placeholder = outcome == nil ? field.accessibilityLabel : nil
        if field.placeholder != placeholder {
            field.attributedPlaceholder = placeholder.map {
                NSAttributedString(string: $0, attributes: [.foregroundColor: UIColor(MatchTheme.muted)])
            }
        }
        field.textColor = outcome == .wrong ? .clear : UIColor(outcome == .review ? MatchTheme.warning : MatchTheme.ink)
        field.adjustsFontSizeToFitWidth = outcome == .review
        field.minimumFontSize = 14
        field.tintColor = outcome == nil ? UIColor(MatchTheme.accent) : .clear
        field.isAccessibilityElement = outcome == nil
        field.wantsFocus = isFocused
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Field, context: Context) -> CGSize? {
        let size = uiView.intrinsicContentSize
        return CGSize(width: proposal.width ?? size.width, height: size.height)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Field: UITextField {
        var wantsFocus = false {
            didSet {
                if wantsFocus != oldValue { scheduleFocusUpdate() }
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            scheduleFocusUpdate()
        }

        private func scheduleFocusUpdate() {
            // UIKit can query the SwiftUI responder graph while changing focus.
            DispatchQueue.main.async { [weak self] in self?.updateFocus() }
        }

        private func updateFocus() {
            guard window != nil, wantsFocus != isFirstResponder else { return }
            if wantsFocus {
                becomeFirstResponder()
            } else {
                resignFirstResponder()
            }
        }
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: WrittenAnswerField

        init(_ parent: WrittenAnswerField) { self.parent = parent }

        @objc func edit(_ field: UITextField) {
            parent.onEdit(field.text ?? "")
        }

        func textFieldDidBeginEditing(_ textField: UITextField) {
            if !parent.isFocused { parent.isFocused = true }
        }

        func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
            parent.canEdit
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            if parent.canEdit { parent.onSubmit() }
            return false
        }
    }
}

private extension View {
    func visibleInLayout(_ isVisible: Bool) -> some View {
        opacity(isVisible ? 1 : 0)
            .allowsHitTesting(isVisible)
            .accessibilityHidden(!isVisible)
    }
}

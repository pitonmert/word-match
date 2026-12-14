import SwiftUI

struct StudySessionView: View {
    private let access: CloudflareAccess?
    @State private var model: StudySessionModel
    @State private var isConfirmingDeferral = false
    @State private var restoreFocusAfterDeferral = false
    @State private var scrollPosition = ScrollPosition(edge: .top)
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @FocusState private var isWriting: Bool

    init(
        session: StudySession,
        client: APIClient,
        answerQueue: StudyAnswerQueue,
        onClose: @escaping () -> Void,
        onSessionExpired: @escaping () -> Void
    ) {
        access = client.access
        _model = State(initialValue: StudySessionModel(
            session: session,
            client: client,
            answerQueue: answerQueue,
            onClose: onClose,
            onSessionExpired: onSessionExpired
        ))
    }

    var body: some View {
        VStack(spacing: 0) {
            if !model.isShowingResults { questionHeader }
            GeometryReader { geometry in
                ScrollView {
                    VStack(spacing: isWriting ? 12 : 20) {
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
                        }
                        if model.hasPendingAnswers, model.queueIssue == .access, let access {
                            CloudflareSignInButton(access: access, onSuccess: model.requestSync)
                        } else if model.hasPendingAnswers, model.queueIssue == .storage {
                            Button("Cevapları yeniden eşitle", action: model.requestSync)
                                .secondaryAction()
                        }

                        Group {
                            if model.isShowingResults {
                                StudyResultsView(session: model.session)
                                    .id(model.session.id)
                                if model.hasPendingAnswers {
                                    Text("Cevaplar eşitleniyor…").font(.footnote).foregroundStyle(MatchTheme.muted)
                                }
                            } else if let question = model.displayedQuestion {
                                questionContent(question)
                            } else {
                                Text("Çalışma artık açık değil.")
                            }
                        }
                    }
                    .frame(maxWidth: 520)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height)
                    .background { keyboardDismissArea }
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)
                .scrollPosition($scrollPosition)
                .onChange(of: geometry.size.height) { previous, height in
                    if isWriting, height < previous {
                        scrollPosition.scrollTo(id: "writtenAnswer", anchor: .center)
                    }
                }
            }
            sessionActions
                .buttonStyle(PrimaryButtonStyle())
                .actionArea()
        }
        .background { keyboardDismissArea }
        .matchScreen()
        .animation(
            reduceMotion || model.displayedQuestion?.kind == .multipleChoice ? nil : .easeInOut(duration: 0.18),
            value: model.feedback != nil
        )
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.isShowingResults)
        .onChange(of: model.displayedQuestion?.position) { _, _ in
            scrollPosition.scrollTo(edge: .top)
        }
        .onChange(of: model.isShowingResults) { _, _ in
            scrollPosition.scrollTo(edge: .top)
        }
        .onChange(of: model.errorMessage) { _, message in
            if message != nil { scrollPosition.scrollTo(edge: .top) }
        }
        .alert("Yazma soruları ertelensin mi?", isPresented: $isConfirmingDeferral) {
            Button("Vazgeç", role: .cancel) {
                if restoreFocusAfterDeferral, writingQuestion != nil {
                    isWriting = true
                }
            }
            Button("Ertele", action: model.deferWriting)
                .disabled(model.hasPendingAnswers)
        } message: {
            Text("Bu çalışma sonuçlanır. Yazma soruları 10 dakika sonra yeniden açılır.")
        }
        .task(id: writingQuestion) {
            if writingQuestion != nil, !model.isBlocked {
                isWriting = true
            }
        }
        .onChange(of: keepsWritingFocus) { _, keepsFocus in
            if !keepsFocus { isWriting = false }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.requestSync() }
        }
    }

    private var writingQuestion: WritingQuestion? {
        guard let question = model.currentQuestion, question.kind == .written else { return nil }
        return WritingQuestion(sessionID: model.session.id, position: question.position)
    }

    private var keepsWritingFocus: Bool {
        !model.needsSync && model.session.status == .active && model.session.question?.kind == .written
    }

    private struct WritingQuestion: Equatable {
        let sessionID: UUID
        let position: Int
    }

    private var keyboardDismissArea: some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture { isWriting = false }
            .allowsHitTesting(isWriting)
            .accessibilityHidden(true)
    }

    private var questionHeader: some View {
        let progress = model.session.progress
        return HStack(spacing: 12) {
            Button(action: model.close) {
                Image(systemName: "xmark")
                    .frame(width: 44, height: 44)
                    .surface(corner: 22)
                    .contentShape(Circle())
            }
            .accessibilityLabel("Kapat")
            .disabled(model.operationInProgress)

            if model.session.mode == .review {
                Image(systemName: "arrow.clockwise")
                    .foregroundStyle(MatchTheme.accent)
                    .accessibilityLabel("Pekiştirme")
                    .accessibilityIdentifier("study.reinforcement")
            }

            MatchProgress(count: progress.answeredCount, total: progress.totalCount)
            Text("\(progress.answeredCount) / \(progress.totalCount)")
                .font(.subheadline.monospacedDigit().weight(.medium))
                .foregroundStyle(MatchTheme.muted)
                .fixedSize()
                .accessibilityLabel("\(progress.totalCount) sorudan \(progress.answeredCount) tanesi cevaplandı")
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
            if let feedback = model.feedback, feedback.correctIndex == nil {
                correctAnswer(feedback.correctAnswer)
            }
        } else {
            writtenContent(question)
            if dynamicTypeSize.isAccessibilitySize, model.currentQuestion != nil {
                writingSecondaryActions(question)
                    .padding(.top, 6)
            }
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
        let showsField = model.feedback == nil
        let answerDraft = Binding(
            get: { model.feedback == nil ? model.draft : "" },
            set: model.updateDraft
        )
        return ZStack {
            // Keep the same field focused across feedback between written questions.
            TextField("", text: answerDraft, prompt: Text(showsField ? "İngilizce karşılığını yaz" : ""))
                .font(.title3)
                .foregroundStyle(showsField ? MatchTheme.ink : .clear)
                .tint(showsField ? MatchTheme.accent : .clear)
                .multilineTextAlignment(.center)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.send)
                .focused($isWriting)
                .accessibilityLabel("İngilizce karşılığını yaz")
                .accessibilityIdentifier("study.writtenAnswer")
                .onSubmit {
                    if model.feedback == nil { model.submit(question, writtenAnswer: model.trimmedDraft) }
                }
                .padding(16)
                .frame(minHeight: 58)
                .background {
                    if showsField { Color.clear.surface(border: isWriting ? MatchTheme.accent : nil) }
                }
                .id("writtenAnswer")
                .allowsHitTesting(showsField && !model.isBlocked)
                .accessibilityHidden(!showsField)
            if let feedback = model.feedback {
                VStack(spacing: 12) {
                    if feedback.outcome == .wrong, let selected = feedback.selectedAnswer {
                        answerRow(selected, outcome: .wrong)
                        correctAnswer(feedback.correctAnswer)
                    } else {
                        answerRow(feedback.correctAnswer, outcome: feedback.outcome)
                    }
                }
            }
        }
    }

    private func writingSecondaryActions(_ question: StudyQuestion) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 28) { writingActions(question) }
            VStack(spacing: 10) { writingActions(question) }
        }
        .disabled(model.isBlocked)
    }

    @ViewBuilder
    private func writingActions(_ question: StudyQuestion) -> some View {
        revealButton(question)
        if question.dimension == .writtenRecall {
            Button {
                restoreFocusAfterDeferral = isWriting
                isWriting = false
                isConfirmingDeferral = true
            } label: {
                Label("Şimdi yazamam", systemImage: "clock")
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .secondaryAction(muted: true)
            .disabled(model.hasPendingAnswers)
        }
    }

    private func correctAnswer(_ answer: String) -> some View {
        Label("Doğru cevap: \(answer)", systemImage: StudyOutcome.correct.symbol)
            .labelStyle(.titleAndIcon)
            .font(.headline)
            .foregroundStyle(MatchTheme.accent)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(MatchTheme.accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 18))
    }

    private func revealButton(_ question: StudyQuestion) -> some View {
        Button {
            model.submit(question)
        } label: {
            Label("Cevabı göster", systemImage: "eye")
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .secondaryAction()
    }

    @ViewBuilder
    private var sessionActions: some View {
        if let question = model.displayedQuestion, question.kind == .multipleChoice {
            // Measure all three states so the question stays centered at the same height.
            ZStack {
                revealButton(question)
                    .visibleInLayout(!model.operationInProgress && model.feedback == nil)
                    .disabled(model.needsSync)
                ProgressView("Çalışma güncelleniyor…")
                    .frame(minHeight: 52)
                    .visibleInLayout(model.operationInProgress)
                Button {
                    model.advance()
                } label: {
                    ZStack {
                        Text("Sonraki soru").hidden()
                        Text("Sonuçları gör").hidden()
                        Text(feedbackActionTitle)
                    }
                }
                .visibleInLayout(!model.operationInProgress && model.feedback != nil)
                .disabled(model.needsSync)
            }
        } else {
            VStack(spacing: 4) {
                if model.operationInProgress {
                    ProgressView("Çalışma güncelleniyor…")
                        .frame(minHeight: model.isShowingResults && model.session.summary.canContinue ? 108 : 52)
                } else {
                    actions
                }
            }
        }
    }

    private var feedbackActionTitle: LocalizedStringKey {
        model.session.status == .completed ? "Sonuçları gör" : "Sonraki soru"
    }

    @ViewBuilder
    private var actions: some View {
        if model.isShowingResults {
            if model.session.summary.canContinue {
                Button("Devam et", action: model.continueStudy)
                    .disabled(model.needsSync)
                Button("Ana ekrana dön", action: model.returnHome)
                    .secondaryAction()
                    .padding(.vertical, 14)
            } else {
                Button("Ana ekrana dön", action: model.returnHome)
            }
        } else if model.feedback != nil {
            Button(feedbackActionTitle, action: model.advance)
                .disabled(model.isBlocked)
        } else if let question = model.currentQuestion {
            if !dynamicTypeSize.isAccessibilitySize {
                writingSecondaryActions(question)
            }
            Button("Cevabı gönder") { model.submit(question, writtenAnswer: model.trimmedDraft) }
                .disabled(model.trimmedDraft.isEmpty || model.isBlocked)
        } else {
            Button("Ana ekrana dön", action: model.close)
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

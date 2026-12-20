import Foundation
import Observation

@MainActor
@Observable
final class StudySessionModel {
    private let client: APIClient
    let answerQueue: StudyAnswerQueue
    let reportQueue: StudyReportQueue
    private let onClose: () -> Void
    private let onSessionExpired: () -> Void

    private var serverSession: StudySession
    private(set) var feedback: Feedback?
    private(set) var draft = ""
    private(set) var operationInProgress = false
    private(set) var errorMessage: String?
    private(set) var needsAccess = false
    private var retrySync: SyncIntent?
    private var refreshWhenIdle = false
    private var isClosing = false

    init(
        session: StudySession,
        client: APIClient,
        answerQueue: StudyAnswerQueue,
        reportQueue: StudyReportQueue,
        onClose: @escaping () -> Void,
        onSessionExpired: @escaping () -> Void
    ) {
        self.serverSession = session
        self.client = client
        self.answerQueue = answerQueue
        self.reportQueue = reportQueue
        self.onClose = onClose
        self.onSessionExpired = onSessionExpired
    }

    var needsSync: Bool { retrySync != nil }
    var session: StudySession { answerQueue.projectedSession(for: serverSession.id) ?? serverSession }
    var hasPendingAnswers: Bool { answerQueue.hasPendingAnswers(for: session.id) }
    var queueIssue: StudyAnswerQueue.Issue? { answerQueue.owns(session.id) ? answerQueue.issue : nil }

    var currentQuestion: StudyQuestion? {
        feedback == nil && session.status == .active ? session.question : nil
    }

    var displayedQuestion: StudyQuestion? {
        feedback?.question ?? currentQuestion
    }

    var isShowingResults: Bool {
        feedback == nil && session.status == .completed
    }

    var isBlocked: Bool {
        operationInProgress || needsSync || queueIssue == .conflict
    }

    func updateDraft(_ value: String) {
        guard feedback == nil, !isBlocked else { return }
        draft = value
    }

    func advance() {
        guard !isClosing, !isBlocked, feedback != nil else { return }
        feedback = nil
    }

    func reportQuestion() {
        guard let question = displayedQuestion,
              !reportQueue.contains(sessionId: session.id, position: question.position) else { return }
        do {
            try reportQueue.append(StudyQuestionReport(
                sessionId: session.id, position: question.position, wordId: question.wordId,
                capturedAtUtc: Date(), draft: feedback == nil && question.kind == .written ? draft : nil,
                writtenAnswer: question.kind == .written ? feedback?.selectedAnswer : nil,
                selectedIndex: feedback?.selectedIndex, outcome: feedback?.outcome
            ))
        } catch {
            errorMessage = "Soru işaretlenemedi. Yeniden dene."
        }
    }

    var trimmedDraft: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func submit(_ question: StudyQuestion, selectedIndex: Int? = nil, writtenAnswer: String? = nil) {
        guard !isBlocked, question.matches(currentQuestion) else { return }
        if let writtenAnswer, writtenAnswer.isEmpty { return }
        let submittedDraft = writtenAnswer.map { $0 == trimmedDraft ? draft : $0 }
        if answerQueue.owns(session.id) {
            do {
                let (packaged, result) = try answerQueue.append(
                    sessionId: session.id, question: question, selectedIndex: selectedIndex, writtenAnswer: writtenAnswer
                )
                draft = ""
                errorMessage = nil
                feedback = Feedback(
                    question: question, outcome: result.outcome,
                    correctAnswer: result.correctAnswer, selectedAnswer: submittedDraft ?? result.selectedAnswer,
                    correctIndex: packaged.correctIndex, selectedIndex: selectedIndex,
                    acceptedAnswers: packaged.acceptedAnswers
                )
            } catch {
                errorMessage = "Cevap cihazda kaydedilemedi. Yeniden dene."
            }
            return
        }
        mutate(syncIntent: .answer(question, submittedDraft: submittedDraft)) { [self] in
            let answer = try await client.answer(
                sessionID: session.id,
                question: question,
                selectedIndex: selectedIndex,
                writtenAnswer: writtenAnswer
            )
            let selected = answer.selectedIndex.flatMap { index in
                question.options.indices.contains(index) ? question.options[index] : nil
            } ?? answer.writtenAnswer
            try apply(answer.session)
            feedback = Feedback(
                question: question, outcome: answer.outcome,
                correctAnswer: answer.correctAnswer, selectedAnswer: submittedDraft ?? selected,
                correctIndex: answer.correctIndex ?? question.options.firstIndex(of: answer.correctAnswer),
                selectedIndex: answer.selectedIndex, acceptedAnswers: nil
            )
        }
    }

    func deferWriting() {
        guard session.firstRoundQuestionCount == nil, !hasPendingAnswers,
              currentQuestion?.dimension == .writtenRecall else { return }
        mutate { [self] in
            try apply(await client.deferSkill(sessionID: session.id, dimension: .writtenRecall))
        }
    }

    func continueStudy(review: Bool = false) {
        guard !hasPendingAnswers, isShowingResults,
              review ? session.summary.canReview : session.summary.canStartTopic else { return }
        mutate { [self] in try apply(await client.continueStudy(after: session.id, review: review)) }
    }

    func returnHome() {
        guard isShowingResults, !operationInProgress else { return }
        if needsSync || hasPendingAnswers {
            // Keep any server reservation so the results can be resumed.
            close()
            return
        }
        mutate(syncIntent: .leavingResults) { [self] in
            try await client.releaseResults(sessionID: session.id)
            close()
        }
    }

    private func mutate(syncIntent: SyncIntent = .resume, _ action: @escaping () async throws -> Void) {
        guard retrySync == nil else { return }
        run { [self] in
            errorMessage = nil
            do {
                try await action()
            } catch {
                guard !handleTerminal(error) else { return }
                await synchronize(syncIntent, mutationError: message(for: error))
            }
        }
    }

    func requestSync() {
        guard !isClosing else { return }
        reportQueue.retry()
        if hasPendingAnswers {
            answerQueue.retry()
            return
        }
        if operationInProgress {
            refreshWhenIdle = true
        } else {
            run { [self] in await synchronize(retrySync ?? .resume) }
        }
    }

    private func run(_ action: @escaping () async -> Void) {
        guard !operationInProgress, !isClosing else { return }
        operationInProgress = true
        Task {
            await action()
            operationInProgress = false
            if refreshWhenIdle {
                refreshWhenIdle = false
                requestSync()
            }
        }
    }

    private func synchronize(_ intent: SyncIntent, mutationError: String? = nil) async {
        let previous = session
        do {
            let updated = try await readCurrentSession(intent)
            retrySync = nil
            needsAccess = false
            guard let updated, updated.status != .abandoned else {
                close()
                return
            }
            let sameState = updated.id == previous.id && updated.status == previous.status
                && (previous.question?.matches(updated.question) ?? (updated.question == nil))
            if sameState {
                try answerQueue.open(updated)
                serverSession = updated
                errorMessage = mutationError
            } else {
                try apply(updated)
                if case .answer(let question, let submittedDraft) = intent,
                    updated.id == previous.id,
                    updated.progress.answeredCount == previous.progress.answeredCount + 1,
                    let result = updated.summary.results.last,
                    result.wordId == question.wordId, result.dimension == question.dimension
                {
                    feedback = Feedback(
                        question: question, outcome: result.outcome,
                        correctAnswer: result.correctAnswer, selectedAnswer: submittedDraft ?? result.selectedAnswer,
                        correctIndex: question.options.firstIndex(of: result.correctAnswer),
                        selectedIndex: result.selectedAnswer.flatMap { question.options.firstIndex(of: $0) },
                        acceptedAnswers: nil
                    )
                }
            }
        } catch APIError.httpStatus(404) {
            close()
        } catch {
            guard !handleTerminal(error) else { return }
            retrySync = intent
            if case APIError.accessRequired = error { needsAccess = true }
            errorMessage = message(for: error)
        }
    }

    private func readCurrentSession(_ intent: SyncIntent) async throws -> StudySession? {
        if session.status == .active {
            return try await client.studySession(id: session.id)
        }
        // A completed session is readable even after its continuation has been released.
        let overview = try await client.studyOverview()
        guard overview.nextAction?.kind == .resume, let id = overview.nextAction?.sessionId else {
            return nil
        }
        if case .leavingResults = intent, id != session.id { return nil }
        return try await client.studySession(id: id)
    }

    private func apply(_ updated: StudySession) throws {
        try answerQueue.open(updated)
        serverSession = updated
        draft = ""
        feedback = nil
        errorMessage = nil
    }

    private func handleTerminal(_ error: Error) -> Bool {
        switch error {
        case APIError.httpStatus(401):
            isClosing = true
            onSessionExpired()
        case let error as APIError where error.isOwnedByAnotherDevice:
            close()
        default:
            return false
        }
        return true
    }

    func close() {
        isClosing = true
        onClose()
    }

    private func message(for error: Error) -> String {
        switch error {
        case APIError.studyRejected(_, _, let message?): message
        case APIError.accessRequired: "Cloudflare oturumu yenilenmeli."
        case is URLError: "Bağlantı kesildi. Çalışmayı yeniden yüklemeyi dene."
        default: "Çalışma güncellenemedi. Yeniden dene."
        }
    }

    private enum SyncIntent {
        case resume
        case answer(StudyQuestion, submittedDraft: String?)
        case leavingResults
    }

    struct Feedback {
        let question: StudyQuestion
        let outcome: StudyOutcome
        let correctAnswer: String
        let selectedAnswer: String?
        let correctIndex: Int?
        let selectedIndex: Int?

        let acceptedAnswers: [String]?

        var writtenCorrections: [String] {
            guard outcome != .correct else { return [] }
            if let acceptedAnswers, !acceptedAnswers.isEmpty { return acceptedAnswers }
            return [correctAnswer]
        }

        func optionOutcome(at index: Int) -> StudyOutcome? {
            if index == correctIndex { return outcome == .review ? .review : .correct }
            if index == selectedIndex, outcome == .wrong { return .wrong }
            return nil
        }
    }
}

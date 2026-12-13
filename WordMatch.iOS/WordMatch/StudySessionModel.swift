import Foundation
import Observation

@MainActor
@Observable
final class StudySessionModel {
    private let client: APIClient
    private let onClose: () -> Void
    private let onSessionExpired: () -> Void

    private(set) var session: StudySession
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
        onClose: @escaping () -> Void,
        onSessionExpired: @escaping () -> Void
    ) {
        self.session = session
        self.client = client
        self.onClose = onClose
        self.onSessionExpired = onSessionExpired
    }

    var needsSync: Bool { retrySync != nil }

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
        operationInProgress || needsSync
    }

    func updateDraft(_ value: String) {
        guard feedback == nil, !isBlocked else { return }
        draft = value
    }

    func advance() {
        guard !isBlocked else { return }
        feedback = nil
    }

    var trimmedDraft: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func submit(_ question: StudyQuestion, selectedIndex: Int? = nil, writtenAnswer: String? = nil) {
        guard question.matches(currentQuestion) else { return }
        if let writtenAnswer, writtenAnswer.isEmpty { return }
        mutate(syncIntent: .answer(question)) { [self] in
            let answer = try await client.answer(
                sessionID: session.id,
                question: question,
                selectedIndex: selectedIndex,
                writtenAnswer: writtenAnswer
            )
            let selected = answer.selectedIndex.flatMap { index in
                question.options.indices.contains(index) ? question.options[index] : nil
            } ?? answer.writtenAnswer
            apply(answer.session)
            feedback = Feedback(
                question: question, outcome: answer.outcome,
                correctAnswer: answer.correctAnswer, selectedAnswer: selected,
                correctIndex: answer.correctIndex ?? question.options.firstIndex(of: answer.correctAnswer),
                selectedIndex: answer.selectedIndex
            )
        }
    }

    func deferWriting() {
        guard currentQuestion?.dimension == .writtenRecall else { return }
        mutate { [self] in
            apply(try await client.deferSkill(sessionID: session.id, dimension: .writtenRecall))
        }
    }

    func continueStudy() {
        guard isShowingResults, session.summary.canContinue else { return }
        mutate { [self] in apply(try await client.continueStudy(after: session.id)) }
    }

    func returnHome() {
        guard isShowingResults, !operationInProgress else { return }
        if needsSync {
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
                session = updated
                errorMessage = mutationError
            } else {
                apply(updated)
                if case .answer(let question) = intent,
                    updated.id == previous.id,
                    updated.progress.answeredCount == previous.progress.answeredCount + 1,
                    let result = updated.summary.results.last,
                    result.wordId == question.wordId, result.dimension == question.dimension
                {
                    feedback = Feedback(
                        question: question, outcome: result.outcome,
                        correctAnswer: result.correctAnswer, selectedAnswer: result.selectedAnswer,
                        correctIndex: question.options.firstIndex(of: result.correctAnswer),
                        selectedIndex: result.selectedAnswer.flatMap { question.options.firstIndex(of: $0) }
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

    private func apply(_ updated: StudySession) {
        session = updated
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
        case answer(StudyQuestion)
        case leavingResults
    }

    struct Feedback {
        let question: StudyQuestion
        let outcome: StudyOutcome
        let correctAnswer: String
        let selectedAnswer: String?
        let correctIndex: Int?
        let selectedIndex: Int?

        func optionOutcome(at index: Int) -> StudyOutcome? {
            if index == correctIndex { return outcome == .review ? .review : .correct }
            if index == selectedIndex, outcome == .wrong { return .wrong }
            return nil
        }
    }
}

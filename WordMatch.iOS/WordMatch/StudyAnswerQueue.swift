import CryptoKit
import Foundation
import Observation

@MainActor
@Observable
final class StudyAnswerQueue {
    enum Issue: Equatable {
        case retrying, storage, access, signedOut, conflict
    }

    private struct PendingAnswer: Codable {
        let question: StudyQuestion
        let selectedIndex: Int?
        let writtenAnswer: String?
        let result: StudySummary.Result
    }

    private struct Checkpoint: Codable {
        var confirmed: StudySession
        var questions: [StudyPackagedQuestion]
        var pending: [PendingAnswer]

        var remainingQuestions: ArraySlice<StudyPackagedQuestion> {
            var projected = questions[...]
            if let first = confirmed.question {
                projected = projected.drop(while: { $0.question.position < first.position })
            } else {
                projected = projected.dropFirst(projected.count)
            }
            for answer in pending {
                guard let current = projected.first, current.question.matches(answer.question) else {
                    break
                }
                projected.removeFirst()
                if confirmed.firstRoundQuestionCount != nil, answer.result.outcome != .correct {
                    let lastPosition = projected.last?.question.position ?? current.question.position
                    projected.append(current.repeated(at: lastPosition + 1))
                }
            }
            return projected
        }
    }

    private let client: APIClient
    private let file: URL
    private var checkpoint: Checkpoint?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var isPaused = false
    private(set) var issue: Issue?

    init(client: APIClient, userId: String) {
        self.client = client
        let identity = Data("\(client.baseURL.absoluteString)\n\(userId)".utf8)
        let identifier = SHA256.hash(data: identity).map { String(format: "%02x", $0) }.joined()
        file = URL.applicationSupportDirectory.appending(path: "StudyAnswers")
            .appending(path: identifier + ".json")
        do {
            checkpoint = try JSONDecoder().decode(Checkpoint.self, from: Data(contentsOf: file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            checkpoint = nil
        } catch {
            issue = .storage
        }
    }

    func owns(_ id: UUID) -> Bool { checkpoint?.confirmed.id == id }

    func hasPendingAnswers(for id: UUID) -> Bool {
        owns(id) && checkpoint?.pending.isEmpty == false
    }

    var hasPendingAnswers: Bool { checkpoint?.pending.isEmpty == false }

    func open(_ session: StudySession, replacing: Bool = false) throws {
        guard let questions = session.questionPackage, session.revision != nil else { return }
        if !replacing, issue != .conflict, hasPendingAnswers(for: session.id) {
            retry()
            return
        }
        pause()
        try save(Checkpoint(confirmed: session, questions: questions, pending: []))
        issue = nil
    }

    func synchronizeIfOwned(_ overview: StudyOverview) {
        guard let checkpoint, !checkpoint.pending.isEmpty else { return }
        if overview.nextAction?.sessionId == checkpoint.confirmed.id {
            retry()
        } else {
            pause()
            issue = .conflict
        }
    }

    func projectedSession(for id: UUID) -> StudySession? {
        guard let checkpoint, checkpoint.confirmed.id == id else { return nil }
        let confirmed = checkpoint.confirmed
        guard !checkpoint.pending.isEmpty else { return confirmed }
        let results = confirmed.summary.results + checkpoint.pending.map(\.result)
        let remaining = checkpoint.remainingQuestions
        let next = remaining.first?.question
        return StudySession(
            sessionId: id, status: next == nil ? .completed : .active, mode: confirmed.mode,
            topic: confirmed.topic,
            progress: StudySession.Progress(
                answeredCount: results.count, totalCount: results.count + remaining.count,
                correctCount: results.filter { $0.outcome == .correct }.count,
                reviewCount: results.filter { $0.outcome == .review }.count,
                wrongCount: results.filter { $0.outcome == .wrong }.count
            ),
            question: next, summary: StudySummary(canContinue: false, results: results),
            revision: confirmed.revision, questionPackage: nil,
            firstRoundQuestionCount: confirmed.firstRoundQuestionCount
        )
    }

    func append(
        sessionId: UUID, question: StudyQuestion, selectedIndex: Int?, writtenAnswer: String?
    ) throws -> (StudyPackagedQuestion, StudySummary.Result) {
        guard var checkpoint, checkpoint.confirmed.id == sessionId,
              let packaged = checkpoint.remainingQuestions.first,
              packaged.question.matches(question),
              selectedIndex.map(question.options.indices.contains) ?? true else {
            throw APIError.invalidResponse
        }
        let result = packaged.result(selectedIndex: selectedIndex, writtenAnswer: writtenAnswer)
        checkpoint.pending.append(PendingAnswer(
            question: question, selectedIndex: selectedIndex, writtenAnswer: writtenAnswer, result: result
        ))
        try save(checkpoint)
        retry()
        return (packaged, result)
    }

    func retry() {
        isPaused = false
        guard worker == nil, hasPendingAnswers, issue != .conflict, issue != .signedOut else { return }
        issue = nil
        worker = Task {
            await drain()
            worker = nil
            if !isPaused, issue == nil, hasPendingAnswers { retry() }
        }
    }

    func discardConflictedAnswers() throws {
        guard issue == .conflict, var checkpoint else { return }
        pause()
        checkpoint.pending.removeAll()
        try save(checkpoint)
        issue = nil
    }

    func pause() {
        isPaused = true
        worker?.cancel()
    }

    private func drain() async {
        var delay = 1
        while !Task.isCancelled, let current = checkpoint,
              let answer = current.pending.first, let revision = current.confirmed.revision {
            do {
                let receipt = try await client.answer(
                    sessionID: current.confirmed.id, question: answer.question,
                    selectedIndex: answer.selectedIndex, writtenAnswer: answer.writtenAnswer,
                    expectedRevision: revision,
                    includesRetryPackage: current.confirmed.firstRoundQuestionCount != nil
                )
                try Task.checkCancellation()
                guard receipt.session.id == current.confirmed.id,
                      receipt.session.revision != nil,
                      receipt.session.progress.answeredCount == current.confirmed.progress.answeredCount + 1,
                      var latest = checkpoint, latest.confirmed.id == current.confirmed.id,
                      latest.confirmed.revision == revision else {
                    throw APIError.invalidResponse
                }
                if current.confirmed.firstRoundQuestionCount != nil {
                    guard receipt.outcome == answer.result.outcome,
                          let questions = receipt.session.questionPackage,
                          latest.pending.dropFirst().first.map({
                              $0.question.matches(receipt.session.question)
                          }) ?? true else {
                        issue = .conflict
                        return
                    }
                    latest.questions = questions
                }
                latest.confirmed = receipt.session
                latest.pending.removeFirst()
                try save(latest)
                issue = nil
                delay = 1
            } catch {
                guard !Task.isCancelled else { return }
                switch error {
                case APIError.httpStatus(401):
                    issue = .signedOut
                    return
                case APIError.accessRequired:
                    issue = .access
                    return
                case APIError.httpStatus(404), APIError.studyRejected(409, _, _):
                    // Keep the checkpoint until an explicit takeover or a new verified session replaces it.
                    issue = .conflict
                    return
                case is URLError, APIError.httpStatus(429), APIError.httpStatus(500...599):
                    issue = .retrying
                    try? await Task.sleep(for: .seconds(delay))
                    delay = min(delay * 2, 30)
                default:
                    issue = .storage
                    return
                }
            }
        }
    }

    private func save(_ updated: Checkpoint) throws {
        var directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try directory.setResourceValues(attributes)
        try JSONEncoder().encode(updated).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        checkpoint = updated
    }
}

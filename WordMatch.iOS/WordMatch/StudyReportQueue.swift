import CryptoKit
import Foundation
import Observation

struct StudyQuestionReport: Codable, Sendable {
    let sessionId: UUID
    let position: Int
    let wordId: Int
    let capturedAtUtc: Date
    let draft: String?
    let writtenAnswer: String?
    let selectedIndex: Int?
    let outcome: StudyOutcome?
}

@MainActor
@Observable
final class StudyReportQueue {
    private struct Entry: Codable {
        let report: StudyQuestionReport
        var sent: Bool
    }

    private let client: APIClient
    private let file: URL
    private var entries: [Entry] = []
    private var storageError = false
    @ObservationIgnored private var worker: Task<Void, Never>?

    init(client: APIClient, userId: String) {
        self.client = client
        let identity = Data("\(client.baseURL.absoluteString)\n\(userId)".utf8)
        let identifier = SHA256.hash(data: identity).map { String(format: "%02x", $0) }.joined()
        file = URL.applicationSupportDirectory.appending(path: "StudyReports")
            .appending(path: identifier + ".json")
        do {
            entries = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            entries = []
        } catch {
            storageError = true
        }
    }

    func contains(sessionId: UUID, position: Int) -> Bool {
        entries.contains { $0.report.sessionId == sessionId && $0.report.position == position }
    }

    func isSent(sessionId: UUID, position: Int) -> Bool {
        entries.contains { $0.report.sessionId == sessionId && $0.report.position == position && $0.sent }
    }

    func append(_ report: StudyQuestionReport) throws {
        guard !storageError else { throw APIError.invalidResponse }
        guard !contains(sessionId: report.sessionId, position: report.position) else { return }
        try save(entries + [Entry(report: report, sent: false)])
        retry()
    }

    func retry() {
        guard worker == nil, entries.contains(where: { !$0.sent }) else { return }
        worker = Task {
            await drain()
            worker = nil
        }
    }

    func pause() {
        worker?.cancel()
    }

    private func drain() async {
        var delay = 1
        while !Task.isCancelled {
            let pending = entries.filter { !$0.sent }
            guard !pending.isEmpty else { return }
            var madeProgress = false
            // A projected question may not exist on the server yet. Keep it
            // pending without holding up other marked questions.
            for entry in pending {
                guard !Task.isCancelled else { return }
                do {
                    try await client.reportQuestion(entry.report)
                    try Task.checkCancellation()
                    var updated = entries
                    guard let index = updated.firstIndex(where: {
                        $0.report.sessionId == entry.report.sessionId &&
                        $0.report.position == entry.report.position
                    }) else { continue }
                    updated[index].sent = true
                    try save(updated)
                    madeProgress = true
                } catch APIError.httpStatus(401) {
                    return
                } catch APIError.accessRequired {
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                }
            }
            if madeProgress {
                delay = 1
            } else {
                try? await Task.sleep(for: .seconds(delay))
                delay = min(delay * 2, 30)
            }
        }
    }

    private func save(_ updated: [Entry]) throws {
        var directory = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try directory.setResourceValues(attributes)
        try JSONEncoder().encode(updated).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        entries = updated
    }
}

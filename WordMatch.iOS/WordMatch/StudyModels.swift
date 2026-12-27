import Foundation

struct StudyOverview: Decodable, Sendable {
    let curriculumTopic: StudyTopic?
    let curriculumCompleted: Bool
    let reviewQuestionCount: Int
    let nextAction: StudyNextAction?
    let levels: [StudyLevel]
    let preferredTopic: StudyTopic?
    let suspendedTopicIds: [Int]?
    let hasSuspendedReview: Bool?

    enum CodingKeys: String, CodingKey {
        case curriculumTopic, curriculumCompleted, reviewQuestionCount, nextAction, levels
        case preferredTopic = "homeTopic"
        case suspendedTopicIds, hasSuspendedReview
    }

    var reviewWork: StudyNextAction? {
        guard let action = nextAction, action.kind != .startTopic else { return nil }
        if let pending = action.pendingResults {
            return pending.topic == nil ? action : nil
        }
        return action.topic == nil ? action : nil
    }

    var homeTopic: StudyTopic? {
        if let pending = nextAction?.pendingResults, let topic = pending.topic { return topic }
        if let preferredTopic { return preferredTopic }
        if nextAction?.hasAnswers == false { return curriculumTopic }
        if reviewWork != nil { return curriculumTopic ?? nextAction?.topic }
        if let pending = nextAction?.pendingResults { return pending.topic }
        if let nextAction { return nextAction.topic }
        return reviewQuestionCount > 0 ? nil : curriculumTopic
    }
}

struct StudyLevel: Decodable, Sendable {
    let topics: [StudyTopic]
}

struct StudyNextAction: Decodable, Sendable {
    let kind: Kind
    let sessionId: UUID?
    let topic: StudyTopic?
    let pendingResults: PendingResults?
    let hasAnswers: Bool?

    struct PendingResults: Decodable, Sendable {
        let topic: StudyTopic?
    }

    enum Kind: String, Decodable, Sendable {
        case resume = "Resume"
        case startTopic = "StartTopic"
        case unavailable = "Unavailable"
    }
}

struct StudyTopic: Codable, Sendable {
    // Older on-device checkpoints predate these overview fields.
    let id: Int?
    let isCompleted: Bool?
    let level: String
    let topic: String
    let introducedWordCount: Int
    let recognitionWordCount: Int
    var writtenRecallWordCount: Int? = nil
    let wordCount: Int

    var questionCount: Int { wordCount * 2 }
    var correctQuestionCount: Int {
        recognitionWordCount + (writtenRecallWordCount ?? introducedWordCount)
    }
    var percentage: Int { questionCount == 0 ? 0 : correctQuestionCount * 100 / questionCount }
    var progressLabel: String { "\(correctQuestionCount) / \(questionCount) soru" }

    var title: String {
        Self.title(for: topic)
    }

    static func title(for topic: String) -> String {
        titles[topic]
            ?? topic.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
    }

    private static let titles = [
        "Actions": "Eylemler",
        "Animals": "Hayvanlar",
        "ArtsAndEntertainment": "Sanat ve Eğlence",
        "BodyAndHealth": "Vücut ve Sağlık",
        "CalendarAndTime": "Takvim ve Zaman",
        "Clothing": "Giyim",
        "Colors": "Renkler",
        "Countries": "Ülkeler",
        "Days": "Günler",
        "Descriptions": "Betimlemeler",
        "Education": "Eğitim",
        "EmotionsAndPersonality": "Duygular ve Kişilik",
        "FamilyAndPeople": "Aile ve İnsanlar",
        "FoodAndDrink": "Yiyecek ve İçecek",
        "General": "Genel",
        "HomeAndObjects": "Ev ve Eşyalar",
        "JobsAndWork": "Meslekler ve İş",
        "Months": "Aylar",
        "NatureAndWeather": "Doğa ve Hava Durumu",
        "Numbers": "Sayılar",
        "Places": "Yerler",
        "ShoppingAndMoney": "Alışveriş ve Para",
        "SocietyAndPolitics": "Toplum ve Siyaset",
        "SportsAndLeisure": "Spor ve Boş Zaman",
        "TechnologyAndMedia": "Teknoloji ve Medya",
        "Transportation": "Ulaşım",
        "TravelAndHolidays": "Seyahat ve Tatiller",
    ]
}

struct StudySession: Codable, Identifiable, Sendable {
    let sessionId: UUID
    let status: Status
    let mode: Mode
    let topic: StudyTopic?
    let progress: Progress
    let question: StudyQuestion?
    let summary: StudySummary
    let revision: String?
    let questionPackage: [StudyPackagedQuestion]?
    let firstRoundQuestionCount: Int?

    var id: UUID { sessionId }

    var title: String {
        guard mode == .topic, let topic else { return "Pekiştirme" }
        return "\(topic.level) · \(topic.title)"
    }

    enum Status: String, Codable, Sendable {
        case active = "Active"
        case completed = "Completed"
        case abandoned = "Abandoned"
    }

    enum Mode: String, Encodable, Decodable, Sendable {
        case topic = "Topic"
        case review = "Review"
    }

    struct Progress: Codable, Sendable {
        let answeredCount: Int
        let totalCount: Int
        let correctCount: Int
        let reviewCount: Int
        let wrongCount: Int
    }
}

struct StudyQuestion: Codable, Sendable {
    let position: Int
    let wordId: Int
    let dimension: StudyDimension
    let kind: Kind
    let prompt: String
    let options: [String]
    let isIntroduction: Bool?
    var groupIndex: Int? = nil
    var isRetry: Bool? = nil

    enum Kind: String, Codable, Sendable {
        case multipleChoice = "MultipleChoice"
        case written = "Written"
    }

    func matches(_ other: StudyQuestion?) -> Bool {
        position == other?.position && wordId == other?.wordId
    }
}

enum StudyDimension: String, Codable, Sendable {
    case writtenRecognition = "WrittenRecognition"
    case writtenRecall = "WrittenRecall"
    case auralRecognition = "AuralRecognition"
    case spokenRecall = "SpokenRecall"

    var direction: String {
        switch self {
        case .writtenRecognition: "İngilizceden Türkçeye"
        case .writtenRecall: "Türkçeden İngilizceye"
        case .auralRecognition: "Dinleyerek tanıma"
        case .spokenRecall: "Konuşarak hatırlama"
        }
    }
}

enum StudyOutcome: String, Codable, Sendable {
    case correct = "Correct"
    case review = "Review"
    case wrong = "Wrong"

    var title: String {
        switch self {
        case .correct: "Doğru"
        case .review: "Cevap gösterildi"
        case .wrong: "Yanlış"
        }
    }
}

struct StudyAnswer: Decodable, Sendable {
    let outcome: StudyOutcome
    let correctIndex: Int?
    let selectedIndex: Int?
    let writtenAnswer: String?
    let correctAnswer: String
    let session: StudySession
}

struct StudySummary: Codable, Sendable {
    let canContinue: Bool
    var reviewQuestionCount: Int? = nil
    var canContinueTopic: Bool? = nil
    let results: [Result]

    struct Result: Codable, Sendable {
        let wordId: Int
        let dimension: StudyDimension
        let prompt: String
        let correctAnswer: String
        let selectedAnswer: String?
        let outcome: StudyOutcome
    }
}

struct StudyPackagedQuestion: Codable, Sendable {
    let question: StudyQuestion
    let correctAnswer: String
    let correctIndex: Int?
    let acceptedAnswers: [String]?

    func repeated(at position: Int) -> Self {
        Self(
            question: StudyQuestion(
                position: position, wordId: question.wordId, dimension: question.dimension,
                kind: question.kind, prompt: question.prompt, options: question.options,
                isIntroduction: question.isIntroduction, groupIndex: question.groupIndex, isRetry: true
            ),
            correctAnswer: correctAnswer, correctIndex: correctIndex, acceptedAnswers: acceptedAnswers
        )
    }

    func result(selectedIndex: Int?, writtenAnswer: String?) -> StudySummary.Result {
        let selectedAnswer = selectedIndex.map { question.options[$0] } ?? writtenAnswer
        let outcome: StudyOutcome
        if let selectedIndex {
            outcome = selectedIndex == correctIndex ? .correct : .wrong
        } else if let writtenAnswer {
            let normalized = Self.normalized(writtenAnswer)
            outcome = acceptedAnswers?.contains { Self.normalized($0) == normalized } == true ? .correct : .wrong
        } else {
            outcome = .review
        }
        return StudySummary.Result(
            wordId: question.wordId, dimension: question.dimension, prompt: question.prompt,
            correctAnswer: correctAnswer, selectedAnswer: selectedAnswer, outcome: outcome
        )
    }

    private static func normalized(_ value: String) -> String {
        let canonical = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .precomposedStringWithCanonicalMapping
        // Ordinal case matching uses simple mappings, without expanding letters into multiple scalars.
        return String(String.UnicodeScalarView(canonical.unicodeScalars.map { scalar in
            let uppercase = scalar.properties.uppercaseMapping.unicodeScalars
            guard uppercase.count == 1, let mapped = uppercase.first,
                  scalar.isASCII == mapped.isASCII else { return scalar }
            return mapped
        }))
    }
}

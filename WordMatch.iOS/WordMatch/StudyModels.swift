import Foundation

struct StudyOverview: Decodable, Sendable {
    let curriculumTopic: StudyTopic?
    let curriculumCompleted: Bool
    let reviewQuestionCount: Int
    let nextAction: StudyNextAction?
    let levels: [StudyLevel]
}

struct StudyLevel: Decodable, Sendable {
    let topics: [StudyTopic]
}

struct StudyNextAction: Decodable, Sendable {
    let kind: Kind
    let sessionId: UUID?
    let topic: StudyTopic?
    let pendingResults: PendingResults?

    struct PendingResults: Decodable, Sendable {
        let topic: StudyTopic?
    }

    enum Kind: String, Decodable, Sendable {
        case resume = "Resume"
        case startTopic = "StartTopic"
        case unavailable = "Unavailable"
    }
}

struct StudyTopic: Decodable, Sendable {
    let level: String
    let topic: String
    let introducedWordCount: Int
    let recognitionWordCount: Int
    let wordCount: Int

    var title: String {
        Self.titles[topic]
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

struct StudySession: Decodable, Identifiable, Sendable {
    let sessionId: UUID
    let status: Status
    let mode: Mode
    let topic: StudyTopic?
    let progress: Progress
    let question: StudyQuestion?
    let summary: StudySummary

    var id: UUID { sessionId }

    var title: String {
        guard mode == .topic, let topic else { return "Pekiştirme" }
        return "\(topic.level) · \(topic.title)"
    }

    enum Status: String, Decodable, Sendable {
        case active = "Active"
        case completed = "Completed"
        case abandoned = "Abandoned"
    }

    enum Mode: String, Encodable, Decodable, Sendable {
        case topic = "Topic"
        case review = "Review"
    }

    struct Progress: Decodable, Sendable {
        let answeredCount: Int
        let totalCount: Int
        let correctCount: Int
        let reviewCount: Int
        let wrongCount: Int

        func count(for outcome: StudyOutcome) -> Int {
            switch outcome {
            case .correct: correctCount
            case .review: reviewCount
            case .wrong: wrongCount
            }
        }
    }
}

struct StudyQuestion: Decodable, Sendable {
    let position: Int
    let wordId: Int
    let dimension: StudyDimension
    let kind: Kind
    let prompt: String
    let options: [String]

    enum Kind: String, Decodable, Sendable {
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

enum StudyOutcome: String, Decodable, CaseIterable, Sendable {
    case correct = "Correct"
    case review = "Review"
    case wrong = "Wrong"

    var title: String {
        switch self {
        case .correct: "Doğru"
        case .review: "Bilmiyorum"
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

struct StudySummary: Decodable, Sendable {
    let canContinue: Bool
    let results: [Result]

    struct Result: Decodable, Sendable {
        let wordId: Int
        let dimension: StudyDimension
        let prompt: String
        let correctAnswer: String
        let selectedAnswer: String?
        let outcome: StudyOutcome
    }
}

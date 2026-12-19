import Foundation

struct WrittenAnswerDifference: Equatable {
    enum Kind: Equatable {
        case unchanged, inserted, removed
    }

    struct Segment: Equatable {
        var text: String
        let kind: Kind
    }

    let segments: [Segment]
    let matchedAnswer: String?

    var givenSegments: [Segment] {
        segments.filter { $0.kind != .inserted }
    }

    var correctedSegments: [Segment] {
        guard let matchedAnswer else { return [] }
        let characters = Array(matchedAnswer)
        var offset = 0
        return segments.filter { $0.kind != .removed }.map { segment in
            let end = offset + segment.text.count
            let text = String(characters[offset..<end])
            offset = end
            return Segment(text: text, kind: segment.kind)
        }
    }

    static func compare(_ answer: String, acceptedAnswers: [String]) -> Self {
        let fallback = Self(segments: [.init(text: answer, kind: .removed)], matchedAnswer: nil)
        guard !answer.isEmpty, answer.count <= 128 else { return fallback }

        let candidates = Set(acceptedAnswers.filter { !$0.isEmpty && $0.count <= 128 })
        let comparisons = candidates.map { candidate in
            let result = difference(Array(answer), Array(candidate))
            return (answer: candidate, distance: result.distance, segments: result.segments)
        }
        guard let closest = comparisons.min(by: { $0.distance < $1.distance }),
              comparisons.filter({ $0.distance == closest.distance }).count == 1,
              closest.distance > 0, closest.distance <= 2,
              closest.distance <= max(1, answer.count / 2),
              closest.segments.contains(where: {
                  $0.kind == .unchanged && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              })
        else { return fallback }

        return Self(segments: closest.segments, matchedAnswer: closest.answer)
    }

    private static func difference(_ answer: [Character], _ correct: [Character])
        -> (distance: Int, segments: [Segment]) {
        let source = answer.map { String($0).lowercased() }
        let target = correct.map { String($0).lowercased() }
        var distances = Array(repeating: Array(repeating: 0, count: target.count + 1), count: source.count + 1)
        for i in 0...source.count { distances[i][target.count] = source.count - i }
        for j in 0...target.count { distances[source.count][j] = target.count - j }

        for i in source.indices.reversed() {
            for j in target.indices.reversed() {
                let cost = source[i] == target[j] ? 0 : 1
                distances[i][j] = min(
                    distances[i + 1][j] + 1,
                    distances[i][j + 1] + 1,
                    distances[i + 1][j + 1] + cost
                )
                if i + 1 < source.count, j + 1 < target.count,
                   source[i] == target[j + 1], source[i + 1] == target[j] {
                    distances[i][j] = min(distances[i][j], distances[i + 2][j + 2] + 1)
                }
            }
        }

        var i = 0
        var j = 0
        var edits: [Segment] = []
        while i < source.count || j < target.count {
            let cost = distances[i][j]
            if i < source.count, j < target.count,
               source[i] == target[j], cost == distances[i + 1][j + 1] {
                edits.append(.init(text: String(answer[i]), kind: .unchanged))
                i += 1
                j += 1
            } else if i + 1 < source.count, j + 1 < target.count,
                      source[i] == target[j + 1], source[i + 1] == target[j],
                      cost == distances[i + 2][j + 2] + 1 {
                edits.append(.init(text: String(answer[i...i + 1]), kind: .removed))
                edits.append(.init(text: String(correct[j...j + 1]), kind: .inserted))
                i += 2
                j += 2
            } else if i < source.count, j < target.count, cost == distances[i + 1][j + 1] + 1 {
                edits.append(.init(text: String(answer[i]), kind: .removed))
                edits.append(.init(text: String(correct[j]), kind: .inserted))
                i += 1
                j += 1
            } else if i < source.count, cost == distances[i + 1][j] + 1 {
                edits.append(.init(text: String(answer[i]), kind: .removed))
                i += 1
            } else {
                edits.append(.init(text: String(correct[j]), kind: .inserted))
                j += 1
            }
        }

        var segments: [Segment] = []
        for segment in edits {
            if segments.last?.kind == segment.kind {
                segments[segments.count - 1].text += segment.text
            } else {
                segments.append(segment)
            }
        }
        return (distances[0][0], segments)
    }
}

import SwiftUI

struct StudyResultsView: View {
    let session: StudySession

    @State private var selectedOutcome: StudyOutcome?

    var body: some View {
        VStack(spacing: 24) {
            VStack(spacing: 12) {
                Image(systemName: "checkmark")
                    .font(.system(size: 32, weight: .heavy, design: .rounded))
                    .foregroundStyle(MatchTheme.accent)
                    .frame(width: 76, height: 76)
                    .background(MatchTheme.accent.opacity(0.1), in: Circle())
                    .padding(7)
                    .accessibilityHidden(true)
                Text("Oturum tamamlandı")
                    .font(.title.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(session.mode == .review ? "Pekiştirme çalışması" : session.title)
                    .foregroundStyle(MatchTheme.muted)
            }
            .multilineTextAlignment(.center)

            if session.firstRoundQuestionCount == nil {
                if session.mode == .topic, let topic = session.topic, topic.wordCount > 0 {
                    TopicProgress(topic: topic).padding(.horizontal, 24)
                }

                VStack(spacing: 0) {
                    ForEach(StudyOutcome.allCases) { outcome in
                        if outcome != .correct { Divider().padding(.leading, 64) }
                        categoryRow(outcome)
                    }
                }
                .surface(corner: 24)
            }
        }
        .sheet(item: $selectedOutcome) { outcome in
            AnswerList(
                outcome: outcome,
                results: session.summary.results.filter { $0.outcome == outcome }
            )
            .presentationBackground(MatchTheme.canvas)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    private func categoryRow(_ outcome: StudyOutcome) -> some View {
        let count = session.progress.count(for: outcome)
        return Button {
            selectedOutcome = outcome
        } label: {
            HStack(spacing: 12) {
                Image(systemName: outcome.symbol)
                    .font(.title3)
                    .foregroundStyle(outcome.color)
                    .frame(width: 36, height: 36)
                    .background(outcome.color.opacity(0.1), in: Circle())
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                Text(outcome.title)
                    .font(.body.weight(.medium))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Text(count.formatted())
                    .font(.title3.bold().monospacedDigit())
                    .fixedSize()
                Image(systemName: "chevron.right")
                    .font(.footnote.bold())
                    .foregroundStyle(MatchTheme.muted)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(outcome.title)
        .accessibilityValue("\(count) cevap")
        .accessibilityIdentifier("study.results.\(outcome.rawValue)")
    }
}

private struct AnswerList: View {
    let outcome: StudyOutcome
    let results: [StudySummary.Result]

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if results.isEmpty {
                    Text("Bu kategoride cevap yok.")
                        .foregroundStyle(MatchTheme.muted)
                        .multilineTextAlignment(.center)
                        .padding(24)
                } else {
                    List(results.indices, id: \.self) { index in
                        answerRow(results[index])
                            .listRowBackground(MatchTheme.canvas)
                            .listRowInsets(EdgeInsets(top: 16, leading: 20, bottom: 16, trailing: 20))
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .accessibilityIdentifier("study.results.list.\(outcome.rawValue)")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .matchScreen()
            .navigationTitle(outcome.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Kapat", systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly)
                }
            }
        }
    }

    private func answerRow(_ result: StudySummary.Result) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(result.prompt).font(.headline)
            if outcome == .wrong, let selected = result.selectedAnswer {
                Label {
                    Text(selected).strikethrough()
                } icon: {
                    Image(systemName: "xmark").foregroundStyle(MatchTheme.error)
                }
                .foregroundStyle(MatchTheme.muted)
                .accessibilityLabel("Verdiğin cevap: \(selected)")
            }
            Label {
                Text(result.correctAnswer)
            } icon: {
                Image(systemName: "checkmark").foregroundStyle(MatchTheme.success)
            }
            .accessibilityLabel("Doğru cevap: \(result.correctAnswer)")
        }
        .font(.subheadline)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

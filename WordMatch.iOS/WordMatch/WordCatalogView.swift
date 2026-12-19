import SwiftUI

struct CatalogWord: Decodable, Identifiable {
    let id: Int
    let english: String
    let turkishTranslations: [String]
    let partOfSpeech: String
    let pastSimple: String?
    let pastParticiple: String?
    let level: String
    let topic: String

    var typeName: String {
        switch partOfSpeech {
        case "Adjective": "Sıfat"
        case "Noun": "İsim"
        case "Number": "Sayı"
        case "Pronoun": "Zamir"
        case "ProperNoun": "Özel isim"
        case "Verb": "Fiil"
        default: partOfSpeech
        }
    }
}

struct WordCatalogView: View {
    let client: APIClient
    let onSessionExpired: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var words: [CatalogWord]?
    @State private var search = ""
    @State private var level = ""
    @State private var topic = ""
    @State private var failed = false
    @State private var needsAccess = false

    var body: some View {
        NavigationStack {
            Group {
                if let words {
                    catalog(words)
                } else if needsAccess, let access = client.access {
                    CloudflareSignInButton(access: access) { Task { await load() } }
                } else if failed {
                    ContentUnavailableView {
                        Label("Kelimeler yüklenemedi", systemImage: "wifi.exclamationmark")
                    } actions: {
                        Button("Yeniden dene") { Task { await load() } }
                    }
                } else {
                    ProgressView("Kelimeler yükleniyor…")
                }
            }
            .navigationTitle("Kelimeler")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Kapat") { dismiss() } }
        }
        .tint(MatchTheme.accent)
        .task { await load() }
    }

    private func load() async {
        failed = false
        needsAccess = false
        do {
            words = try await client.words().sorted { $0.english.localizedStandardCompare($1.english) == .orderedAscending }
        } catch APIError.httpStatus(401) {
            dismiss()
            onSessionExpired()
        } catch APIError.accessRequired {
            needsAccess = true
        } catch {
            failed = true
        }
    }

    private func catalog(_ words: [CatalogWord]) -> some View {
        let levels = Set(words.map(\.level)).sorted()
        let levelWords = words.filter { level.isEmpty || $0.level == level }
        let topics = Set(levelWords.map(\.topic)).sorted {
            StudyTopic.title(for: $0).localizedStandardCompare(StudyTopic.title(for: $1)) == .orderedAscending
        }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = levelWords.filter { word in
            (topic.isEmpty || topic == word.topic) &&
            (query.isEmpty || word.english.localizedStandardContains(query) ||
                word.turkishTranslations.contains { $0.localizedStandardContains(query) } ||
                word.pastSimple?.localizedStandardContains(query) == true ||
                word.pastParticiple?.localizedStandardContains(query) == true)
        }

        return List {
            Section {
                Picker("Seviye", selection: Binding(
                    get: { level },
                    set: { newLevel in
                        guard newLevel != level else { return }
                        level = newLevel
                        topic = ""
                    }
                )) {
                    Text("Tümü").tag("")
                    ForEach(levels, id: \.self) { Text($0).tag($0) }
                }
                .accessibilityIdentifier("catalog.level")
                Picker("Konu", selection: $topic) {
                    Text("Tümü").tag("")
                    ForEach(topics, id: \.self) { Text(StudyTopic.title(for: $0)).tag($0) }
                }
                .accessibilityIdentifier("catalog.topic")
            }
            if matches.isEmpty {
                Text("Kelime bulunamadı.").foregroundStyle(.secondary)
            }
            ForEach(matches) { word in
                DisclosureGroup {
                    LabeledContent("Tür", value: word.typeName)
                    LabeledContent("Seviye", value: word.level)
                    LabeledContent("Konu", value: StudyTopic.title(for: word.topic))
                    if let past = word.pastSimple, !past.isEmpty {
                        LabeledContent("Past simple", value: past)
                    }
                    if let participle = word.pastParticiple, !participle.isEmpty {
                        LabeledContent("Past participle", value: participle)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(word.english).font(.headline)
                        Text(word.turkishTranslations.joined(separator: ", "))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "İngilizce veya Türkçe ara")
    }
}

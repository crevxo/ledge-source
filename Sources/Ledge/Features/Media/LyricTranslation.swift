import NaturalLanguage
import SwiftUI
import Translation

enum LyricTranslationMode: String, CaseIterable {
    case off, sideBySide, translatedOnly
}

struct LyricTranslationJob: Identifiable {
    let id = UUID()
    let source: String
    let target: String
    let texts: [String]

    // Match timestamps rather than line numbers so one omitted line cannot
    // shift the rest of a song. Repeated verses may have different wording.
    static func align(_ originals: [TimedLyricLine], with translated: [TimedLyricLine],
                      target: String) -> [String: String] {
        guard !originals.isEmpty,
              let language = NLLanguageRecognizer.dominantLanguage(for: translated.prefix(80).map(\.text).joined(separator: "\n")),
              Locale.Language(identifier: language.rawValue).languageCode == Locale.Language(identifier: target).languageCode
        else { return [:] }
        var result: [String: String] = [:]
        var index = 0
        for line in originals {
            while index < translated.count && translated[index].time < line.time - 0.8 { index += 1 }
            guard index < translated.count else { break }
            while index + 1 < translated.count &&
                    abs(translated[index + 1].time - line.time) < abs(translated[index].time - line.time) {
                index += 1
            }
            if abs(translated[index].time - line.time) <= 0.8 {
                result[line.id] = translated[index].text
                index += 1
            }
        }
        return result.count * 4 >= originals.count * 3 ? result : [:]
    }

    @available(macOS 15, *)
    func translate(using session: TranslationSession) async throws -> [String: String] {
        let requests = texts.enumerated().map {
            TranslationSession.Request(sourceText: $0.element, clientIdentifier: String($0.offset))
        }
        let responses = try await session.translations(from: requests)
        var result: [String: String] = [:]
        for response in responses {
            guard let index = response.clientIdentifier.flatMap(Int.init),
                  texts.indices.contains(index) else { continue }
            let text = response.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { result[texts[index]] = text }
        }
        return result
    }

    init?(lines: [TimedLyricLine], target: String) {
        var seen = Set<String>()
        let texts = lines.map(\.text).filter { seen.insert($0).inserted }
        guard !texts.isEmpty,
              let language = NLLanguageRecognizer.dominantLanguage(for: texts.prefix(80).joined(separator: "\n")),
              language != .undetermined,
              Locale.Language(identifier: language.rawValue).languageCode != Locale.Language(identifier: target).languageCode
        else { return nil }
        self.source = language.rawValue
        self.target = target
        self.texts = texts
    }
}

@available(macOS 15, *)
struct LyricTranslator: View {
    let job: LyricTranslationJob
    let manager: LyricsManager

    var body: some View {
        Color.clear.translationTask(source: Locale.Language(identifier: job.source),
                                    target: Locale.Language(identifier: job.target)) { session in
            do {
                let result = try await job.translate(using: session)
                guard !Task.isCancelled else { return }
                manager.finishTranslation(job.id, result: result)
            } catch {
                guard !Task.isCancelled else { return }
                manager.finishTranslation(job.id, result: [:])
            }
        }
    }
}

@available(macOS 15, *)
struct LyricTranslationSettings: View {
    @ObservedObject var lyrics: LyricsManager
    @State private var download: TranslationSession.Configuration?
    @State private var downloadFailed = false
    @State private var languages: [String] = []

    var body: some View {
        Picker("Lyric translation", selection: $lyrics.translationMode) {
            Text("Off").tag(LyricTranslationMode.off)
            Text("Side by side").tag(LyricTranslationMode.sideBySide)
            Text("Translation only").tag(LyricTranslationMode.translatedOnly)
        }
        .resettable($lyrics.translationMode, to: .off)
        .translationTask(download) { session in
            do {
                try await session.prepareTranslation()
                if !Task.isCancelled { lyrics.prepareTranslation() }
            } catch {
                downloadFailed = !Task.isCancelled
            }
            download = nil
        }
        if lyrics.translationMode != .off {
            Picker("Translate to", selection: $lyrics.translationTarget) {
                ForEach(languages.contains(lyrics.translationTarget) ? languages : [lyrics.translationTarget] + languages, id: \.self) {
                    Text(Self.name($0)).tag($0)
                }
            }
            .resettable($lyrics.translationTarget, to: "en")
            .task {
                let supported = await LanguageAvailability().supportedLanguages
                languages = Set(supported.map(\.minimalIdentifier)).sorted {
                    Self.name($0).localizedStandardCompare(Self.name($1)) == .orderedAscending
                }
            }
            Text("Ledge looks for synced translations on LRCLIB first, then uses languages already installed on your Mac. If neither is available, the original lyrics stay visible.")
                .font(.caption).foregroundStyle(.secondary)
            if let pair = lyrics.missingLanguages {
                Button("Download \(Self.name(pair.source)) and \(Self.name(pair.target))…") {
                    downloadFailed = false
                    download = .init(source: Locale.Language(identifier: pair.source),
                                     target: Locale.Language(identifier: pair.target))
                }
                .disabled(download != nil)
                if downloadFailed {
                    Text("Download didn’t finish. Try again.").font(.caption)
                }
            }
            if lyrics.translationFailed {
                HStack {
                    Text("No matching translation or installed language pair.").font(.caption)
                    Button("Retry") { lyrics.prepareTranslation() }.controlSize(.small)
                }
            }
        }
    }

    static func name(_ id: String) -> String {
        Locale.current.localizedString(forIdentifier: id) ?? id
    }
}

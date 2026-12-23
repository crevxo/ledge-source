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
    let needsNativeScript: Bool
    /// Identifies the languages, not the song: tracks can share a download.
    var languagePair: String { "\(source)>\(target)" }
    private let nativeByID: [String: String]?

    // Distinctive scripts can outweigh an English chorus. For shared
    // scripts, keep language detection so e.g. Ukrainian stays Ukrainian.
    static func scriptLanguage(_ text: String) -> NLLanguage? {
        var kana = 0, hangul = 0, han = 0
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x3041...0x3096, 0x30A1...0x30FA: kana += 1
            case 0xAC00...0xD7A3: hangul += 1
            case 0x4E00...0x9FFF: han += 1
            default: continue
            }
            if kana >= 4 { return .japanese }
            if hangul >= 4 { return .korean }
        }
        if han >= 6 && kana == 0 {
            return NLLanguageRecognizer.dominantLanguage(for: text) == .traditionalChinese
                ? .traditionalChinese : .simplifiedChinese
        }
        return nil
    }

    // Hints only. Require a matching timed version in the expected script.
    private static let hints: [(NLLanguage, Set<String>)] = [
        (.japanese, ["watashi","boku","kimi","anata","kono","sono","ima","koto","toki","suki","shite","dake","mou","mada","yume","kokoro","sekai","sora","yoru","nani","ano"]),
        (.korean, ["naneun","neoneun","naega","nega","neol","nal","neoreul","nareul","sarang","saranghae","eopseo","isseo","geudae","uri","naui","neoui","mameul","jigeum","dasi","ije","oneul"]),
        (.simplifiedChinese, ["wo","ni","ta","de","ai","shi","le","bu","zai","xiang","xin","zhe","you","mei","shuo","zhege","yong","shenme","nihao","women","nide","wode"]),
        (.hindi, ["mujhe","tujhe","mera","meri","tera","teri","dil","hai","hain","hoon","tum","kya","nahi","nahin","pyar","pyaar","tere","mere","aankhon","mujhko"]),
        (.arabic, ["ana","enta","inti","habibi","habibti","albi","qalbi","eini","ayni","ma3ak","ma3aya","ya","rouhi","wallah","layl","leil","bahebak","bhebak","3ala","mish","keda"]),
        (.russian, ["ya","ty","menya","tebya","mne","moy","moya","lyubov","lyublyu","serdtse","eto","kak","chto","tvoi","tvoey","moey","toboy","toboi","vse","zhizn","byla"])
    ]

    static func romanizedLanguage(_ sample: String) -> NLLanguage? {
        guard !sample.unicodeScalars.contains(where: { $0.value >= 0x370 && CharacterSet.letters.contains($0) }) else { return nil }
        let text = sample.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let words = Set(text.split { !$0.isLetter && !$0.isNumber }.map(String.init))
        for (language, clues) in hints {
            let hits = clues.intersection(words)
            if language == .simplifiedChinese && hits.isDisjoint(with: ["wo","shi","zai","xiang","xin","zhe","shuo","shenme","wode","nide"]) { continue }
            if hits.count >= 4 && hits.contains(where: { $0.count >= 3 }) { return language }
            if language == .japanese, hits.count >= 2,
               words.intersection(["wa","wo","ga","ni","mo","kara","kedo","demo","desu"]).count >= 3 {
                return language
            }
        }
        return nil
    }

    func translatedLines(_ lines: [TimedLyricLine], result: [String: String]) -> [String: String] {
        var byLine: [String: String] = [:]
        for line in lines {
            if let nativeByID {
                guard let native = nativeByID[line.id] else { continue }
                byLine[line.id] = result[native]
            } else {
                byLine[line.id] = result[line.text]
            }
        }
        return byLine
    }

    // Match timestamps rather than line numbers so one omitted line cannot
    // shift the rest of a song. Repeated verses may have different wording.
    static func align(_ originals: [TimedLyricLine], with translated: [TimedLyricLine],
                      target: String) -> [String: String] {
        guard !originals.isEmpty else { return [:] }
        let sample = translated.prefix(80).map(\.text).joined(separator: "\n")
        let language = scriptLanguage(sample) ?? NLLanguageRecognizer.dominantLanguage(for: sample)
        guard let language, Locale.Language(identifier: language.rawValue).languageCode == Locale.Language(identifier: target).languageCode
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

    init?(lines: [TimedLyricLine], target: String, nativeByID: [String: String]? = nil) {
        var seen = Set<String>()
        let raw = lines.compactMap { line -> String? in
            if let nativeByID { return nativeByID[line.id] }
            return line.text
        }
        let texts = raw.filter { seen.insert($0).inserted }
        guard !texts.isEmpty else { return nil }
        let sample = texts.prefix(80).joined(separator: "\n")
        let native = Self.scriptLanguage(sample)
        let hint = native == nil && nativeByID == nil ? Self.romanizedLanguage(sample) : nil
        let detected = native ?? hint ?? NLLanguageRecognizer.dominantLanguage(for: sample)
        guard let language = detected, language != .undetermined,
              Locale.Language(identifier: language.rawValue).languageCode != Locale.Language(identifier: target).languageCode
        else { return nil }
        self.source = language.rawValue
        self.target = target
        self.texts = texts
        self.needsNativeScript = hint != nil
        self.nativeByID = nativeByID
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
    // The settings outlive the track, so remember which pair each attempt was for.
    @State private var downloadingPair: String?
    @State private var failedPair: String?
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
                if !Task.isCancelled { failedPair = downloadingPair }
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
                    failedPair = nil
                    downloadingPair = pair.languagePair
                    download = .init(source: Locale.Language(identifier: pair.source),
                                     target: Locale.Language(identifier: pair.target))
                }
                .disabled(download != nil)
                if failedPair == pair.languagePair {
                    Text("Download didn’t finish. Try again.").font(.caption)
                }
            }
            if lyrics.translationFailed {
                HStack {
                    Text("No matching translation or source lyrics available.").font(.caption)
                    Button("Retry") { lyrics.prepareTranslation() }.controlSize(.small)
                }
            }
        }
    }

    static func name(_ id: String) -> String {
        Locale.current.localizedString(forIdentifier: id) ?? id
    }
}

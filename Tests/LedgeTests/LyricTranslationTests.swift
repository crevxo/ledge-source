import XCTest
@testable import Ledge

final class LyricTranslationTests: XCTestCase {
    func testRomanizedJapaneseKeepsPhoneticsAlignedToNativeLines() throws {
        let lines = [
            TimedLyricLine(time: 1, text: "Watashi wa ima sora wo miru"),
            TimedLyricLine(time: 5, text: "Kimi ga koko ni iru"),
            TimedLyricLine(time: 9, text: "A line without a match")
        ]
        let hint = try XCTUnwrap(LyricTranslationJob(lines: lines, target: "en"))
        XCTAssertTrue(hint.needsNativeScript)
        let native = [lines[0].id: "私は今空を見る", lines[1].id: "君がここにいる"]
        let job = try XCTUnwrap(LyricTranslationJob(lines: lines, target: "en", nativeByID: native))
        XCTAssertEqual(job.source, "ja")
        XCTAssertFalse(job.needsNativeScript)
        XCTAssertEqual(job.texts, ["私は今空を見る", "君がここにいる"])
        let mapped = job.translatedLines(lines, result: ["君がここにいる": "You are here"])
        XCTAssertEqual(mapped, [lines[1].id: "You are here"])
    }

    func testJapaneseWithEnglishRefrainAndOrdinaryEnglish() throws {
        let english = [TimedLyricLine(time: 0, text: "The morning light is shining through my window")]
        XCTAssertNil(LyricTranslationJob(lines: english, target: "en"))
        let mixed = english + [TimedLyricLine(time: 2, text: "あしたもここで")]
        let job = try XCTUnwrap(LyricTranslationJob(lines: mixed, target: "en"))
        XCTAssertEqual(job.source, "ja")
        XCTAssertFalse(job.needsNativeScript)
        XCTAssertNil(LyricTranslationJob(lines: mixed, target: "ja"))
    }

    func testCommonRomanizationsRequireMultipleClues() {
        for (sample, code) in [
            ("naneun neoreul saranghae jigeum", "ko"), ("wǒ ài nǐ zài xīn", "zh-Hans"),
            ("mujhe tera dil hai", "hi"), ("ana ya habibi albi", "ar"),
            ("ya tebya lyublyu moya", "ru")
        ] {
            XCTAssertEqual(LyricTranslationJob.romanizedLanguage(sample)?.rawValue, code)
        }
        XCTAssertNil(LyricTranslationJob.romanizedLanguage("You and I were walking down the street"))
        XCTAssertNil(LyricTranslationJob.romanizedLanguage("Mi amor de toda la vida"))
    }

    func testLanguageDetectionAndRepeatedLines() throws {
        let verse = "Cada mañana miro las estrellas del cielo"
        let chorus = "Tengo muchas ganas de volver a mi casa"
        let lines = [verse, chorus, chorus].enumerated().map {
            TimedLyricLine(time: Double($0.offset), text: $0.element)
        }
        let job = try XCTUnwrap(LyricTranslationJob(lines: lines, target: "en"))
        XCTAssertEqual(job.source, "es")
        XCTAssertEqual(job.texts, [verse, chorus])
        XCTAssertNil(LyricTranslationJob(lines: lines, target: "es-MX"))
        XCTAssertNil(LyricTranslationJob(lines: [], target: "en"))
    }

    func testAlignmentPreservesRepeatedLinesAndSkipsMissingTimestamps() {
        let lines = [0.0, 4, 8, 12].map { TimedLyricLine(time: $0, text: "Otra vez") }
        let translated = [
            TimedLyricLine(time: 0.2, text: "I am waiting for the sun to rise"),
            TimedLyricLine(time: 8, text: "The day begins with a quiet breeze"),
            TimedLyricLine(time: 12.1, text: "I am waiting for the moon to rise")
        ]
        let match = LyricTranslationJob.align(lines, with: translated, target: "en")
        XCTAssertEqual(match[lines[0].id], translated[0].text)
        XCTAssertNil(match[lines[1].id])
        XCTAssertEqual(match[lines[2].id], translated[1].text)
        XCTAssertEqual(match[lines[3].id], translated[2].text)
        XCTAssertTrue(LyricTranslationJob.align(lines, with: translated, target: "ja").isEmpty)
        let shifted = translated.map { TimedLyricLine(time: $0.time + 2, text: $0.text) }
        XCTAssertTrue(LyricTranslationJob.align(lines, with: shifted, target: "en").isEmpty)
    }

    @MainActor
    func testLookupTakesOnlyLabeledTranslationsOfTheSameRecording() throws {
        let lines = [0.0, 4, 8, 12].map { TimedLyricLine(time: $0, text: "行 \($0)") }
        let synced = """
        [00:00.10]I am waiting for the sun to rise
        [00:04.10]The day begins with a quiet breeze
        [00:08.10]Nobody knows where the river goes
        [00:12.10]We are walking back home together
        """
        // LRCLIB's own "Idol (English Translation)" holds the Japanese lyrics.
        let mislabeled = """
        [00:00.10]朝の光が窓から差しています
        [00:04.10]静かな風で一日が始まります
        [00:08.10]川がどこへ行くのか誰も知りません
        [00:12.10]一緒に家まで歩いて帰ります
        """
        func candidate(_ track: String, artist: String = "YOASOBI", duration: Double = 212,
                       lyrics: String? = nil) -> LyricsManager.SearchResult {
            .init(artistName: artist, trackName: track, duration: duration, syncedLyrics: lyrics ?? synced, plainLyrics: nil)
        }
        func match(_ candidates: [LyricsManager.SearchResult]) -> [String: String]? {
            LyricsManager.matchTranslation(in: candidates,
                                           for: MediaPlaybackState(title: "Idol", artist: "Yoasobi", duration: 213),
                                           lines: lines, target: "en", language: "English")
        }
        XCTAssertNil(match([candidate("Idol (English Version)")]))
        XCTAssertNil(match([candidate("Idol (English Translation)", artist: "Someone Else")]))
        XCTAssertNil(match([candidate("Idol (English Translation)", duration: 226)]))
        XCTAssertNil(match([]))
        XCTAssertNil(match([candidate("Idol (English Translation)", lyrics: mislabeled)]))
        let found = try XCTUnwrap(match([candidate("Idol (English Version)"), candidate("Idol (English Translation)")]))
        XCTAssertEqual(found.count, 4)
        XCTAssertEqual(found[lines[1].id], "The day begins with a quiet breeze")
    }

    func testLanguagePairIsSharedAcrossSongsButNotLanguages() throws {
        func pair(_ text: String) throws -> String {
            try XCTUnwrap(LyricTranslationJob(lines: [TimedLyricLine(time: 0, text: text)], target: "en")).languagePair
        }
        XCTAssertEqual(try pair("あしたもここで"), try pair("きみがいるから"))
        XCTAssertNotEqual(try pair("あしたもここで"), try pair("오늘도 여기에서"))
    }

    @MainActor
    func testDefaultsPersistenceAndStaleResults() async {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = LyricsManager(defaults: defaults)
        XCTAssertEqual(manager.translationMode, .off)
        XCTAssertEqual(manager.translationTarget, "en")
        manager.translationMode = .translatedOnly
        manager.translationTarget = "fr"
        let restored = LyricsManager(defaults: defaults)
        XCTAssertEqual(restored.translationMode, .translatedOnly)
        XCTAssertEqual(restored.translationTarget, "fr")
        restored.finishTranslation(UUID(), result: ["old": "ancien"])
        XCTAssertTrue(restored.translations.isEmpty)
        XCTAssertFalse(restored.bilingual)
    }
}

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

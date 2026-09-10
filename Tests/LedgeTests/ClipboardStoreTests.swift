import AppKit
import XCTest
@testable import Ledge

final class ClipboardStoreTests: XCTestCase {
    func testSavedISO8601HistoryCanBeLoaded() throws {
        let entry = ClipboardEntry(
            id: UUID(), kind: .text, text: "kept across launch",
            imageFilename: nil, createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            isPinned: true, digest: "digest"
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601

        let decoded = try XCTUnwrap(ClipboardStore.decodeEntries(encoder.encode([entry])))

        XCTAssertEqual(decoded, [entry])
    }
}

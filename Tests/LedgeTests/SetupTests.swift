import XCTest
import SwiftUI
@testable import Ledge

final class SetupTests: XCTestCase {
    func testFreshSetupIsShownOnceAndDoesNotAdoptOldDefaults() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertTrue(FirstLaunch.prepare(defaults, existingInstall: false))
        XCTAssertFalse(FirstLaunch.prepare(defaults, existingInstall: true))
        for key in FirstLaunch.previousDefaults { XCTAssertNil(defaults.object(forKey: key)) }
    }

    func testUpgradeRetainsBothExplicitAndImplicitPreferences() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(false, forKey: "media.realAudioWaveform")
        defaults.set(false, forKey: "island.requests")
        XCTAssertFalse(FirstLaunch.prepare(defaults, existingInstall: true))
        XCTAssertFalse(defaults.bool(forKey: "media.realAudioWaveform"))
        XCTAssertFalse(defaults.bool(forKey: "island.requests"))
        XCTAssertTrue(defaults.bool(forKey: "mediaLiveActivity"))
        XCTAssertTrue(defaults.bool(forKey: "island.capsLock"))
    }

    @MainActor
    func testQuickStartFitsOnSmallDisplays() throws {
        for notched in [true, false] {
            let view = QuickStartView(openPlayer: {}, openSettings: {}, shortcutAvailable: true, notched: notched)
            let size = NSHostingView(rootView: view).fittingSize
            XCTAssertEqual(size.width, 448)
            XCTAssertLessThan(size.height, 580)
            XCTAssertGreaterThan(size.height, 300)
            if let folder = ProcessInfo.processInfo.environment["LEDGE_TEST_PREVIEW"] {
                let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark))
                let preview = try XCTUnwrap(renderer.cgImage)
                let png = NSBitmapImageRep(cgImage: preview).representation(using: .png, properties: [:])
                try png?.write(to: URL(fileURLWithPath: folder + "/welcome-\(notched).png"))
            }
        }
    }
}

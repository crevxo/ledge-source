import XCTest
@testable import Ledge

@MainActor
final class SneakPeekTests: XCTestCase {
    private var savedReplace = false
    private var savedExternal = true

    override func setUp() async throws {
        let settings = SettingsStore.shared
        savedReplace = settings.replaceSystemHUD
        savedExternal = settings.showHUDOnExternalChange
        SneakPeekCoordinator.shared.mediaKeysTakenOver = { true }
        SneakPeekCoordinator.shared.hide()
    }

    override func tearDown() async throws {
        let settings = SettingsStore.shared
        settings.replaceSystemHUD = savedReplace
        settings.showHUDOnExternalChange = savedExternal
        SneakPeekCoordinator.shared.mediaKeysTakenOver = {
            MediaKeyInterceptor.shared.axStatus && !MediaKeyInterceptor.shared.tapCreationFailed
        }
        SneakPeekCoordinator.shared.hide()
    }

    func testExternalChangeIgnoredWhenHUDReplacementOff() {
        SettingsStore.shared.replaceSystemHUD = false
        SettingsStore.shared.showHUDOnExternalChange = true
        SneakPeekCoordinator.shared.showExternalChange(type: .volume, value: 0.5)
        XCTAssertFalse(SneakPeekCoordinator.shared.visible)
    }

    func testExternalChangeShownWhenBothOn() {
        SettingsStore.shared.replaceSystemHUD = true
        SettingsStore.shared.showHUDOnExternalChange = true
        SneakPeekCoordinator.shared.showExternalChange(type: .volume, value: 0.5)
        XCTAssertTrue(SneakPeekCoordinator.shared.visible)
    }

    func testExternalChangeIgnoredWhenSubSettingOff() {
        SettingsStore.shared.replaceSystemHUD = true
        SettingsStore.shared.showHUDOnExternalChange = false
        SneakPeekCoordinator.shared.showExternalChange(type: .volume, value: 0.5)
        XCTAssertFalse(SneakPeekCoordinator.shared.visible)
    }

    func testExternalChangeIgnoredWithoutMediaKeys() {
        SettingsStore.shared.replaceSystemHUD = true
        SettingsStore.shared.showHUDOnExternalChange = true
        SneakPeekCoordinator.shared.mediaKeysTakenOver = { false }
        SneakPeekCoordinator.shared.showExternalChange(type: .volume, value: 0.5)
        XCTAssertFalse(SneakPeekCoordinator.shared.visible)
    }
}

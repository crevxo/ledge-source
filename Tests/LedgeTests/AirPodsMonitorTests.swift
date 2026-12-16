import XCTest
import SwiftUI
@testable import Ledge

final class AirPodsMonitorTests: XCTestCase {
    private let music = AirPodsRoute(output: 98, sampleRate: 48_000, latencyFrames: 7680, micBusy: false)
    private let call = AirPodsRoute(output: 98, sampleRate: 24_000, latencyFrames: 240, micBusy: false)

    func testLiveWaveformOnNormalAirPodsNeverTriggersHelp() {
        var state = AirPodsWarning()
        for t in stride(from: 0.0, through: 1_200, by: 3) {
            XCTAssertFalse(state.shouldPresent(music, at: t))
        }
    }

    func testMicOrCallBlocksWarningAndRestartsGracePeriod() {
        var state = AirPodsWarning()
        let recording = AirPodsRoute(output: 98, sampleRate: 24_000, latencyFrames: 240, micBusy: true)
        XCTAssertFalse(state.shouldPresent(call, at: 0))
        XCTAssertFalse(state.shouldPresent(recording, at: 15))
        XCTAssertFalse(state.shouldPresent(recording, at: 99))
        XCTAssertFalse(state.shouldPresent(call, at: 101))
        XCTAssertFalse(state.shouldPresent(call, at: 112))
        XCTAssertTrue(state.shouldPresent(call, at: 113))
    }

    func testRecoveryAndOutputChangeResetPendingWarning() {
        var state = AirPodsWarning()
        let second = AirPodsRoute(output: 99, sampleRate: 16_000, latencyFrames: 160, micBusy: false)
        XCTAssertFalse(state.shouldPresent(call, at: 0))
        XCTAssertFalse(state.shouldPresent(music, at: 11))
        XCTAssertFalse(state.shouldPresent(call, at: 14))
        XCTAssertFalse(state.shouldPresent(second, at: 26))
        XCTAssertFalse(state.shouldPresent(nil, at: 35))
        XCTAssertFalse(state.shouldPresent(second, at: 41))
        XCTAssertTrue(state.shouldPresent(second, at: 53))
    }

    func testNoRepeatedAlertsAndCooldownAcrossPause() {
        var state = AirPodsWarning()
        XCTAssertFalse(state.shouldPresent(call, at: 0))
        XCTAssertTrue(state.shouldPresent(call, at: 12))
        // A higher-priority alert was on screen. Retry until actually shown.
        XCTAssertTrue(state.shouldPresent(call, at: 15))
        state.acknowledge(at: 15)
        XCTAssertFalse(state.shouldPresent(call, at: 500))
        XCTAssertFalse(state.shouldPresent(nil, at: 501))
        XCTAssertFalse(state.shouldPresent(call, at: 502))
        XCTAssertTrue(state.shouldPresent(call, at: 514))
        state.acknowledge(at: 514)
        XCTAssertFalse(state.shouldPresent(nil, at: 516))
        XCTAssertFalse(state.shouldPresent(call, at: 518))
        XCTAssertFalse(state.shouldPresent(call, at: 531))
        XCTAssertTrue(state.shouldPresent(call, at: 815))
    }

    func testRenamedAirPodsAndOtherBluetoothDevices() {
        XCTAssertTrue(AirPodsHardware.isAirPods(name: "My earbuds", model: "2024 4c"))
        XCTAssertTrue(AirPodsHardware.isAirPods(name: "AirPods Max", model: nil))
        XCTAssertFalse(AirPodsHardware.isAirPods(name: "Speaker", model: "other"))
        XCTAssertFalse(AirPodsHardware.isAirPods(name: nil, model: nil))
    }

    @MainActor
    func testOnlyInlineAirPodsAlertRoutesNormalOpenToHelp() async {
        let geometry = NotchGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                     notchSize: CGSize(width: 200, height: 32), hasHardwareNotch: true)
        let settings = SettingsStore.shared
        let island = IslandCoordinator.shared
        let previousStyle = settings.alertStyle
        let activitiesWereEnabled = settings.liveActivitiesEnabled
        let vm = NotchViewModel(geometry: geometry, settings: settings)
        defer {
            vm.closeImmediately()
            island.clearAirPodsIssue()
            settings.alertStyle = previousStyle
            settings.liveActivitiesEnabled = activitiesWereEnabled
        }
        settings.liveActivitiesEnabled = true
        island.debugPresent(.airPodsControls, for: 10)

        settings.alertStyle = .pill
        vm.open()
        XCTAssertEqual(vm.expanded, .media)
        vm.openAirPodsHelp()
        XCTAssertEqual(vm.expanded, .airPodsHelp)
        vm.closeImmediately()

        settings.alertStyle = .notch
        vm.open()
        XCTAssertEqual(vm.expanded, .airPodsHelp)
    }

    @MainActor
    func testHelpAndAlertFitBothNotchStyles() async throws {
        let geometry = NotchGeometry(screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                     notchSize: CGSize(width: 200, height: 32), hasHardwareNotch: true)
        let vm = NotchViewModel(geometry: geometry, settings: .shared)
        vm.openAirPodsHelp()
        defer { vm.closeImmediately() }
        XCTAssertEqual(vm.expanded, .airPodsHelp)
        let pill = NSHostingView(rootView: AlertPill(alert: .airPodsControls).environmentObject(vm))
        XCTAssertGreaterThan(pill.fittingSize.width, 100)
        XCTAssertLessThanOrEqual(pill.fittingSize.width, 360)
        XCTAssertLessThanOrEqual(pill.fittingSize.height, 42)

        let presentation = IslandPresentation.alert(.airPodsControls)
        for side in [IslandWing.Side.leading, .trailing] {
            let wing = NSHostingView(rootView: IslandWing(presentation: presentation, side: side, height: 24))
            XCTAssertEqual(wing.fittingSize.width, presentation.wingWidth)
            XCTAssertEqual(wing.fittingSize.height, 24)
        }
        let help = NSHostingView(rootView: AirPodsHelpView().environmentObject(vm)
            .frame(width: 382 - 2 * IslandLayout.sideInset).fixedSize(horizontal: false, vertical: true))
        XCTAssertLessThanOrEqual(help.fittingSize.height, 166)
    }

    func testStereoDuplexCanUseTheSameRateAsMusic() {
        // Simulate a 10 ms buffer at the stereo rate. An active mic must
        // suppress even a long-lived low-latency route.
        var state = AirPodsWarning()
        let duplex = AirPodsRoute(output: 98, sampleRate: 48_000, latencyFrames: 480, micBusy: true)
        XCTAssertTrue(duplex.resemblesCall)
        XCTAssertFalse(state.shouldPresent(duplex, at: 0))
        XCTAssertFalse(state.shouldPresent(duplex, at: 60))
        let idle = AirPodsRoute(output: 98, sampleRate: 48_000, latencyFrames: 480, micBusy: false)
        XCTAssertFalse(state.shouldPresent(idle, at: 61))
        XCTAssertTrue(state.shouldPresent(idle, at: 73))
        XCTAssertFalse(state.shouldPresent(music, at: 74))
    }

    func testWaitsForVisibleNotchAndClearsOnDeviceChange() {
        var state = AirPodsWarning()
        XCTAssertFalse(state.shouldPresent(call, at: 0))
        XCTAssertFalse(state.shouldPresent(call, at: 15, canDisplay: false))
        XCTAssertTrue(state.shouldPresent(call, at: 18))
        state.acknowledge(at: 18)
        XCTAssertTrue(state.hasActiveWarning)
        let another = AirPodsRoute(output: 99, sampleRate: 16_000, latencyFrames: 200, micBusy: false)
        XCTAssertFalse(state.shouldPresent(another, at: 20))
        XCTAssertFalse(state.hasActiveWarning)
    }

    func testIdleDefaultOutputDoesNotTriggerWhileAnotherDevicePlays() {
        var state = AirPodsWarning()
        var idle = call
        idle.outputRunning = false
        XCTAssertFalse(state.shouldPresent(idle, at: 0))
        XCTAssertFalse(state.shouldPresent(idle, at: 30))
        XCTAssertFalse(state.shouldPresent(call, at: 31))
        XCTAssertTrue(state.shouldPresent(call, at: 43))
        state.acknowledge(at: 43)
        XCTAssertFalse(state.shouldPresent(idle, at: 46))
        XCTAssertFalse(state.hasActiveWarning)
    }

    func testInvalidRatesAndUnknownLatencyStayQuiet() {
        for rate in [Double.nan, .infinity, 0, -1, 48_000] {
            XCTAssertFalse(AirPodsRoute(output: 98, sampleRate: rate, latencyFrames: 0, micBusy: false).resemblesCall)
        }
    }
}

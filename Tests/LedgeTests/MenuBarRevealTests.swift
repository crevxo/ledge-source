import AppKit
import SwiftUI
import XCTest
@testable import Ledge

final class MenuBarRevealTests: XCTestCase {
    let bar = CGRect(x: -1710, y: 1073, width: 1710, height: 34)

    func testOnlyOverlappingItemsOnTheApproachedSideCount() {
        let left = MenuBarOverlap(side: .left, bar: bar, primaryTop: 1107, cutout: 185, width: 261)
        let right = MenuBarOverlap(side: .right, bar: bar, primaryTop: 1107, cutout: 185, width: 261)
        let ram = CGRect(x: -1010, y: 0, width: 42, height: 34)
        XCTAssertTrue(left.covers(ram))
        XCTAssertFalse(right.covers(ram))
        XCTAssertFalse(right.covers(CGRect(x: -700, y: 0, width: 44, height: 34)))
        XCTAssertFalse(left.covers(CGRect(x: -990, y: 34, width: 40, height: 20)))
        XCTAssertFalse(left.covers(CGRect(x: -1710, y: 0, width: 1710, height: 34)))
        XCTAssertFalse(left.covers(CGRect(x: -1026, y: 0, width: 41, height: 34)))
        let expanded = MenuBarOverlap(side: .right, bar: bar, primaryTop: 1107, cutout: 185, width: 430)
        XCTAssertTrue(expanded.covers(CGRect(x: -700, y: 0, width: 44, height: 34)))
    }

    func testSmartRevealFromBothSidesAndRestore() {
        for sign: CGFloat in [-1, 1] {
            for width: CGFloat in [261, 430, 485] {
                var reveal = MenuBarReveal()
                func move(_ distance: CGFloat, y: CGFloat = 1107) {
                    reveal.update(mode: .smart, point: CGPoint(x: bar.midX + sign * distance, y: y),
                                  option: false, bar: bar, cutoutWidth: 185, surfaceWidth: width)
                }
                move(width / 2 + 35)
                XCTAssertNil(reveal.side)
                move(width / 2 + 8)
                XCTAssertEqual(reveal.side, sign < 0 ? .left : .right)
                move(105)
                XCTAssertNotNil(reveal.side)
                move(90)
                XCTAssertNil(reveal.side)
                move(110)
                XCTAssertNil(reveal.side)
                move(110, y: 1060)
                move(110)
                XCTAssertNil(reveal.side)
            }
        }
    }

    func testManualReleaseAndOff() {
        var reveal = MenuBarReveal()
        for (mode, option, expected): (MenuBarRevealMode, Bool, MenuBarSide?) in [
            (.option, true, .left), (.option, false, nil), (.smart, true, .left), (.off, true, nil)
        ] {
            reveal.update(mode: mode, point: CGPoint(x: -970, y: 1090), option: option,
                          bar: bar, cutoutWidth: 185, surfaceWidth: 261)
            XCTAssertEqual(reveal.side, expected)
        }
    }

    func testWingRetractionKeepsRoundedCornerThroughout() {
        let rect = CGRect(x: 0, y: 0, width: 273, height: 86)
        var mask = MenuBarRevealMask(side: .right, cutoutWidth: 185, height: 38, expanded: false)
        for progress: CGFloat in [0, 0.25, 0.5, 0.75, 1] {
            mask.animatableData = AnimatablePair(0, progress)
            let edge = rect.maxX - 44 * progress
            let path = mask.path(in: rect)
            XCTAssertTrue(path.contains(CGPoint(x: edge - 1, y: 18)))
            XCTAssertFalse(path.contains(CGPoint(x: edge - 1, y: 37)))
            XCTAssertFalse(path.contains(CGPoint(x: edge + 1, y: 18)))
            XCTAssertTrue(path.contains(CGPoint(x: 23, y: 18)))
        }
    }

    func testMaskPreservesPlayerAndOtherWing() {
        let bounds = CGRect(x: 0, y: 0, width: 500, height: 250)
        let path = MenuBarRevealMask(side: .left, cutoutWidth: 185, height: 38).path(in: bounds)
        XCTAssertFalse(path.contains(CGPoint(x: 140, y: 22)))
        XCTAssertTrue(path.contains(CGPoint(x: 140, y: 39)))
        XCTAssertTrue(path.contains(CGPoint(x: 250, y: 22)))
        XCTAssertTrue(path.contains(CGPoint(x: 360, y: 22)))
    }

    @MainActor
    func testCloseKeepsOpenFrameThroughLayoutChangesAndReopen() async throws {
        let controller = NotchController(screen: try XCTUnwrap(NSScreen.main), settings: .shared)
        defer { controller.tearDown() }
        let vm = controller.viewModel
        vm.open()
        let openFrame = controller.panel.frame
        vm.close()
        vm.wingWidth = 38
        controller.refreshGeometry()
        XCTAssertEqual(controller.panel.frame, openFrame)
        try await Task.sleep(for: .milliseconds(90))
        XCTAssertEqual(controller.panel.frame, openFrame)
        vm.open()
        vm.isPinned = true
        try await Task.sleep(for: .milliseconds(310))
        XCTAssertEqual(controller.panel.frame, openFrame)
        vm.close()
        try await Task.sleep(for: .milliseconds(480))
        XCTAssertLessThan(controller.panel.frame.height, openFrame.height)
    }

    @MainActor
    func testPanelPassesClicksThroughOnlyWhileRevealing() throws {
        let screen = try XCTUnwrap(NSScreen.main)
        let settings = SettingsStore.shared
        let oldMode = settings.menuBarReveal
        defer { settings.menuBarReveal = oldMode }
        settings.menuBarReveal = .option
        let controller = NotchController(screen: screen, settings: settings)
        defer { controller.tearDown() }
        let vm = controller.viewModel
        vm.wingWidth = 38
        controller.refreshGeometry()
        XCTAssertGreaterThanOrEqual(controller.panel.frame.minY, screen.frame.maxY - ceil(vm.closedSize.height))
        let tab = CGPoint(x: screen.frame.midX, y: screen.frame.maxY - vm.closedSize.height - 1)
        controller.updateReveal(at: tab, option: false)
        XCTAssertTrue(controller.panel.ignoresMouseEvents)
        let edge = screen.frame.midX + vm.closedSize.width / 2
        XCTAssertLessThan(controller.panel.frame.maxX, edge + 14)
        // A direct approach from below doesn't trigger Smart Reveal, but the
        // transparent padding must still pass the click through.
        let padding = CGPoint(x: edge + 3, y: screen.frame.maxY - 12)
        controller.updateReveal(at: padding, option: false)
        XCTAssertTrue(controller.panel.ignoresMouseEvents)
        XCTAssertNil(vm.revealedSide)
        let icon = CGPoint(x: vm.geometry.notchFrame.minX - 16, y: screen.frame.maxY - 10)
        controller.updateReveal(at: icon, option: true)
        XCTAssertTrue(controller.panel.ignoresMouseEvents)
        XCTAssertEqual(vm.revealedSide, .left)
        controller.updateReveal(at: icon, option: false)
        XCTAssertFalse(controller.panel.ignoresMouseEvents)
        XCTAssertNil(vm.revealedSide)
    }
}

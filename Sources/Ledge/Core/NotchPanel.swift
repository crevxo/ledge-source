import AppKit
import Combine
import SwiftUI

/// Borderless, non-activating panel that floats over the notch on every space,
/// including over fullscreen apps. The window frame is always the full open
/// size, pinned top-center; all open/close morphing happens inside SwiftUI.
/// Transparent regions pass clicks through (NSHostingView hit-testing).
final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Never clamp to the visible frame — the whole point is to sit over the
    /// menu bar / notch area.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

@MainActor
final class NotchController: NSObject {
    let panel: NotchPanel
    let viewModel: NotchViewModel
    private let screen: NSScreen
    private var clickOutsideMonitor: Any?
    private var gestureMonitor: Any?
    private var settingsCancellable: AnyCancellable?
    private var stateCancellable: AnyCancellable?
    private var lyricsCancellable: AnyCancellable?
    private var wingWidthCancellable: AnyCancellable?
    private var lastWingWidth: CGFloat = 0
    private var lastGestureAt = Date.distantPast

    /// Margin around the open content so shadows aren't clipped.
    private let framePadding: CGFloat = 60

    init(screen: NSScreen, settings: SettingsStore) {
        self.screen = screen
        let geometry = Self.geometry(for: screen, settings: settings)
        self.viewModel = NotchViewModel(geometry: geometry, settings: settings)

        panel = NotchPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel, .utilityWindow, .hudWindow],
            backing: .buffered,
            defer: true
        )
        super.init()

        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isMovable = false
        panel.isMovableByWindowBackground = false
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.appearance = NSAppearance(named: .darkAqua)
        // Set AFTER isFloatingPanel — the isFloatingPanel setter resets level to .floating.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)

        let hosting = NSHostingView(
            rootView: NotchRootView()
                .environmentObject(viewModel)
                .environmentObject(settings)
        )
        hosting.wantsLayer = true
        panel.contentView = hosting

        applyFrame()
        panel.orderFrontRegardless()

        // The open size is user-adjustable — keep the window frame in sync.
        // objectWillChange fires in willSet, so hop a runloop before reading.
        settingsCancellable = settings.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    let size = self.viewModel.openSize
                    if size != self.lastAppliedOpenSize {
                        self.applyFrame()
                    }
                }
            }

        // A new song's lyrics can need more room (lyrics are never cut off).
        let lyrics = LyricsManager.shared
        lyricsCancellable = lyrics.$lines.map { _ in () }
            .merge(with: lyrics.objectWillChange.map { _ in () })
            .merge(with: PlayerMeasure.shared.$contentHeight.removeDuplicates().map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    let size = self.viewModel.openSize
                    if size != self.lastAppliedOpenSize {
                        self.viewModel.objectWillChange.send()
                        self.applyFrame()
                    }
                }
            }

        // The open panel needs generous shadow room; the closed state must not
        // leave a large invisible window across the menu bar.
        stateCancellable = viewModel.$state
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard let self else { return }
                if state == .open {
                    // `@Published` emits from willSet: expand the containing
                    // window first so the opening morph cannot clip. Force the
                    // hosting view to adopt the new coordinate space while the
                    // model still describes the closed notch; the subsequent
                    // reveal then starts from the fixed screen centre instead
                    // of the old window's off-centre local coordinate.
                    self.applyFrame(for: .open)
                    self.panel.contentView?.layoutSubtreeIfNeeded()
                } else {
                    // Let the shape finish collapsing before shrinking the
                    // window around it.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                        guard let self, self.viewModel.state == .closed else { return }
                        self.applyFrame(for: .closed)
                    }
                }
            }

        clickOutsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            // Global monitor handlers run on the main thread. Avoid allocating
            // an unstructured task for every click anywhere on the system.
            MainActor.assumeIsolated {
                guard let self, self.viewModel.state == .open, !self.viewModel.isPinned else { return }
                if !self.panel.frame.contains(NSEvent.mouseLocation) {
                    self.viewModel.close()
                }
            }
        }

        // Global monitors already fire on the main thread. Hopping through a
        // Task here would allocate one per scroll event, system-wide, per
        // display — before any of the cheap rejections below can run.
        // The closed window is sized to the island, and alerts widen it. Follow
        // the wing width so the curved outer edge is never clipped by the
        // NSWindow itself.
        wingWidthCancellable = viewModel.$wingWidth
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] newWidth in
                guard let self else { return }
                // Compared against the last width seen here, not the model:
                // after the hop to the main queue the model already holds the
                // new value, so it could never look like a shrink.
                defer { self.lastWingWidth = newWidth }
                // Growing: widen the window first so the morph is never clipped.
                // Shrinking: wait for the shape to finish collapsing inside the
                // wider window, or its outer edges are cut off mid-animation.
                let shrinking = newWidth < self.lastWingWidth
                DispatchQueue.main.asyncAfter(deadline: .now() + (shrinking ? 0.48 : 0)) { [weak self] in
                    guard let self, self.viewModel.state == .closed else { return }
                    self.applyFrame(for: .closed)
                }
            }

        gestureMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated { self?.handleScrollGesture(event) }
        }
    }

    deinit {
        if let monitor = clickOutsideMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let monitor = gestureMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    func refreshGeometry() {
        viewModel.geometry = Self.geometry(for: screen, settings: viewModel.settings)
        applyFrame()
    }

    private static func geometry(for screen: NSScreen, settings: SettingsStore) -> NotchGeometry {
        var geometry = NotchGeometry.forScreen(screen)
        if !geometry.hasHardwareNotch, settings.externalDisplayMinimalMode {
            geometry.notchSize.width = 138
        }
        // The derived cutout size is a heuristic; let the user correct it.
        if geometry.hasHardwareNotch {
            geometry.notchSize.height = max(20, geometry.notchSize.height + settings.notchHeightOffset)
            geometry.notchSize.width = max(80, geometry.notchSize.width + settings.notchWidthOffset)
        }
        return geometry
    }

    func tearDown() {
        if let monitor = clickOutsideMonitor { NSEvent.removeMonitor(monitor); clickOutsideMonitor = nil }
        if let monitor = gestureMonitor { NSEvent.removeMonitor(monitor); gestureMonitor = nil }
        panel.orderOut(nil)
    }

    private func handleScrollGesture(_ event: NSEvent) {
        let settings = viewModel.settings
        guard settings.allowGestures, settings.openCloseGestures || settings.mediaGestures else { return }
        // Reject the overwhelmingly common case — a scroll that is too small to
        // be a gesture — before touching any geometry.
        let horizontal = event.scrollingDeltaX
        let vertical = event.scrollingDeltaY
        guard abs(horizontal) > 5 || abs(vertical) > 5 else { return }
        let now = Date()
        guard now.timeIntervalSince(lastGestureAt) > 0.35 else { return }

        let geometry = viewModel.geometry
        let hitZone = CGRect(
            x: geometry.screenFrame.midX - max(120, viewModel.closedSize.width / 2 + 24),
            y: geometry.screenFrame.maxY - max(54, geometry.notchSize.height + 18),
            width: max(240, viewModel.closedSize.width + 48),
            height: max(54, geometry.notchSize.height + 18)
        )
        guard hitZone.contains(NSEvent.mouseLocation) else { return }

        if settings.mediaGestures, abs(horizontal) > abs(vertical), abs(horizontal) > 5 {
            horizontal < 0 ? MusicManager.shared.nextTrack() : MusicManager.shared.previousTrack()
            lastGestureAt = now
        } else if settings.openCloseGestures, abs(vertical) > 5 {
            vertical < 0 ? viewModel.open() : viewModel.close()
            lastGestureAt = now
        }
    }

    private var lastAppliedOpenSize: CGSize = .zero

    private func applyFrame(for state: NotchState? = nil) {
        let geometry = viewModel.geometry
        let openSize = viewModel.openSize
        let topMargin = geometry.topEdgeRenderMargin
        lastAppliedOpenSize = openSize
        let isOpen = (state ?? viewModel.state) == .open
        // Room on both sides for the minimal bubble that can sit beside the
        // island. The window is centred, so reserving one side means both.
        let bubbleReserve = IslandMetrics.bubbleGap + geometry.notchSize.height
        let visibleSize = CGSize(
            width: isOpen
                ? max(openSize.width, viewModel.closedSize.width) + framePadding * 2
                // At least wide enough for the song-change pill below the notch.
                : max(viewModel.closedSize.width + bubbleReserve * 2 + 24, 360),
            height: isOpen
                ? openSize.height + framePadding
                // Tall enough for the song-change pill plus its 6 pt gap.
                : viewModel.closedSize.height + 48
        )
        let size = CGSize(width: visibleSize.width, height: visibleSize.height + topMargin)
        let frame = CGRect(
            x: geometry.screenFrame.midX - size.width / 2,
            // Extend the container above the display while leaving every
            // visible point—including the notch bottom—where it was.
            y: geometry.screenFrame.maxY + topMargin - size.height,
            width: size.width,
            height: size.height
        )
        panel.setFrame(frame, display: true)
    }
}

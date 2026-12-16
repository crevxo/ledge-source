import AppKit
import Combine
import SwiftUI

/// Borderless, non-activating panel that floats over the notch on every space,
/// including over fullscreen apps. Keep its footprint tight around the visible controls.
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
    private var revealMonitors: [Any] = []
    private var reveal = MenuBarReveal()
    private var overlapTask: Task<Void, Never>?
    private var overlapQuery: MenuBarOverlap?
    private var hasOverlap = false
    private var revealCheck: Task<Void, Never>?
    private var revealMode: MenuBarRevealMode = .off
    private var settingsCancellable: AnyCancellable?
    private var collapseTask: Task<Void, Never>?
    private var playerSizeCancellable: AnyCancellable?
    private var wingWidthCancellable: AnyCancellable?
    private var accessoryCancellable: AnyCancellable?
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
        configureReveal()

        // The open size is user-adjustable — keep the window frame in sync.
        // objectWillChange fires in willSet, so hop a runloop before reading.
        settingsCancellable = settings.objectWillChange
            .merge(with: viewModel.$expanded.removeDuplicates().map { _ in () })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.configureReveal()
                    let size = self.viewModel.openSize
                    if size != self.lastAppliedOpenSize || self.lastAlertStyle != self.viewModel.settings.alertStyle {
                        self.applyFrame()
                    }
                }
            }

        // Changes in the player's measured size, such as toggling lyrics.
        playerSizeCancellable = PlayerMeasure.shared.$contentHeight.removeDuplicates()
            .combineLatest(LyricsManager.shared.$bilingual.removeDuplicates())
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    let size = self.viewModel.openSize
                    if size != self.lastAppliedOpenSize {
                        self.viewModel.objectWillChange.send()
                        self.applyFrame()
                    }
                }
            }

        // Hold the window at its open size while the SwiftUI surface closes.
        // Wing, accessory and player measurements can all arrive mid-morph.
        viewModel.onStateChange = { [weak self] state in
            guard let self else { return }
            self.collapseTask?.cancel()
            self.collapseTask = nil
            if state == .open {
                self.applyFrame(for: .open)
                self.panel.contentView?.layoutSubtreeIfNeeded()
            } else {
                self.updateReveal()
                self.collapseTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(NotchViewModel.closeDuration + 0.05))
                    guard !Task.isCancelled, let self, self.viewModel.state == .closed else { return }
                    self.collapseTask = nil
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

        // Reserve the extra window area only while an accessory needs it.
        let island = IslandCoordinator.shared
        accessoryCancellable = island.$activities.map { $0.count > 1 }
            .combineLatest(island.$alert.map { $0 != nil })
            .removeDuplicates { $0 == $1 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] secondary, alert in
                DispatchQueue.main.asyncAfter(deadline: .now() + (secondary || alert ? 0 : 0.4)) { [weak self] in
                    guard let self, self.viewModel.state == .closed else { return }
                    self.applyFrame(for: .closed)
                }
            }

        gestureMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated { self?.handleScrollGesture(event) }
        }
    }

    private func configureReveal() {
        let mode = viewModel.settings.menuBarReveal
        guard mode != revealMode || revealMonitors.isEmpty else { return }
        revealMode = mode
        reveal = MenuBarReveal()
        // The pointer is tracked in every mode: besides the menu bar reveal it
        // decides whether the window takes clicks at all.
        guard revealMonitors.isEmpty else { updateReveal(); return }
        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .flagsChanged]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.updateReveal() }
        }) { revealMonitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: events, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.updateReveal() }
            return event
        }) { revealMonitors.append(local) }
        updateReveal()
    }

    private func updateReveal() {
        updateReveal(at: NSEvent.mouseLocation, option: NSEvent.modifierFlags.contains(.option))
    }

    /// The part of the screen Ledge actually draws, in screen coordinates. The
    /// window is larger than this (shadow room around the open player, space
    /// for a pill under the closed notch), and that empty area must never take
    /// a click meant for the app underneath, such as a browser tab.
    var interactiveRect: CGRect {
        let vm = viewModel
        let screen = vm.geometry.screenFrame
        let island = IslandCoordinator.shared
        // Hand control back to the underlying app as soon as closing starts.
        if vm.state == .open {
            let width = max(vm.openSize.width, vm.closedSize.width)
            return CGRect(x: screen.midX - width / 2, y: screen.maxY - vm.openSize.height,
                          width: width, height: vm.openSize.height).insetBy(dx: -4, dy: -4)
        }
        let size = vm.closedSize
        var rect = CGRect(x: screen.midX - size.width / 2, y: screen.maxY - size.height,
                          width: size.width, height: size.height)
        if island.secondary != nil && island.alert == nil {
            rect.size.width += IslandMetrics.bubbleGap + size.height
        }
        rect.size.height += 1 // Include the topmost pointer coordinate.
        return rect
    }

    private func checkOverlap(_ query: MenuBarOverlap?) {
        guard query != overlapQuery else { return }
        overlapTask?.cancel()
        overlapQuery = query
        hasOverlap = false
        guard let query else { return }
        let host = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent")
            .first?.processIdentifier
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        overlapTask = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) { query.occupied(host: host, front: front) }
            let occupied = await withTaskCancellationHandler {
                await worker.value
            } onCancel: { worker.cancel() }
            guard !Task.isCancelled, let self, self.overlapQuery == query else { return }
            self.hasOverlap = occupied
            self.updateReveal()
        }
    }

    func updateReveal(at point: CGPoint, option: Bool) {
        let vm = viewModel
        let bar = vm.geometry.menuBarFrame
        let width = point.y >= bar.minY ? (vm.state == .open ? vm.openSize.width : vm.closedSize.width) : 0
        reveal.update(mode: revealMode, point: point, option: option,
                      bar: bar, cutoutWidth: vm.geometry.notchSize.width, surfaceWidth: width)
        let query = reveal.side.flatMap { side -> MenuBarOverlap? in
            guard revealMode == .smart, !option else { return nil }
            return MenuBarOverlap(side: side, bar: bar, primaryTop: NSScreen.screens.first?.frame.maxY ?? bar.maxY,
                                  cutout: vm.geometry.notchSize.width, width: width)
        }
        checkOverlap(query)
        let side = option || hasOverlap ? reveal.side : nil
        let pill = vm.state == .closed && vm.settings.alertStyle == .pill
            && IslandCoordinator.shared.alert != nil && vm.pillFrame.contains(point)
        setRevealedSide(side, passThrough: !interactiveRect.contains(point) && !pill)
    }

    private func setRevealedSide(_ side: MenuBarSide?, passThrough: Bool = false) {
        let ignore = side != nil || passThrough
        guard side != viewModel.revealedSide || panel.ignoresMouseEvents != ignore else { return }
        if viewModel.revealedSide != side { viewModel.revealedSide = side }
        // A visual mask alone doesn't reliably pass clicks through an NSPanel.
        panel.ignoresMouseEvents = ignore
        revealCheck?.cancel()
        revealCheck = nil
        guard ignore else {
            // Hover tracking resumes with the next move; report this one now so
            // entering the notch straight from another app still hover-opens.
            let screen = viewModel.geometry.screenFrame
            let size = viewModel.closedSize
            let notch = CGRect(x: screen.midX - size.width / 2, y: screen.maxY - size.height,
                               width: size.width, height: size.height)
            if viewModel.state == .closed, notch.contains(NSEvent.mouseLocation) {
                viewModel.hoverChanged(true)
            }
            return
        }
        // The window no longer sees the pointer, so SwiftUI may never report
        // the exit. Report it here; the open notch re-checks the real position
        // before closing.
        if viewModel.state == .open { viewModel.mouseExitedOpenNotch() } else { viewModel.hoverChanged(false) }
        // While a menu bar side is revealed we may miss a modifier release.
        // Never leave the panel unresponsive. Plain pass-through needs no
        // polling: the global monitor sees every move outside the window.
        guard side != nil else { return }
        revealCheck = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(70))
                guard !Task.isCancelled, let self else { return }
                self.updateReveal()
            }
        }
    }

    private func removeRevealMonitors() {
        revealMonitors.forEach { NSEvent.removeMonitor($0) }
        revealMonitors.removeAll()
    }

    deinit {
        revealCheck?.cancel()
        revealMonitors.forEach { NSEvent.removeMonitor($0) }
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
        overlapTask?.cancel()
        collapseTask?.cancel()
        viewModel.onStateChange = nil
        revealCheck?.cancel()
        removeRevealMonitors()
        if let monitor = clickOutsideMonitor { NSEvent.removeMonitor(monitor); clickOutsideMonitor = nil }
        if let monitor = gestureMonitor { NSEvent.removeMonitor(monitor); gestureMonitor = nil }
        panel.orderOut(nil)
    }

    private func handleScrollGesture(_ event: NSEvent) {
        guard viewModel.revealedSide == nil else { return }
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
        guard hitZone.contains(NSEvent.mouseLocation), interactiveRect.contains(NSEvent.mouseLocation) else { return }

        if settings.mediaGestures, abs(horizontal) > abs(vertical), abs(horizontal) > 5 {
            horizontal < 0 ? MusicManager.shared.nextTrack() : MusicManager.shared.previousTrack()
            lastGestureAt = now
        } else if settings.openCloseGestures, abs(vertical) > 5 {
            vertical < 0 ? viewModel.open() : viewModel.close()
            lastGestureAt = now
        }
    }

    private var lastAlertStyle: SettingsStore.AlertStyle?
    private var lastAppliedOpenSize: CGSize = .zero

    private func applyFrame(for state: NotchState? = nil) {
        guard collapseTask == nil else { return }
        let geometry = viewModel.geometry
        let openSize = viewModel.openSize
        let topMargin = geometry.topEdgeRenderMargin
        lastAppliedOpenSize = openSize
        lastAlertStyle = viewModel.settings.alertStyle
        let isOpen = (state ?? viewModel.state) == .open
        // Room on both sides for the minimal bubble that can sit beside the
        // island. The window is centred, so reserving one side means both.
        let island = IslandCoordinator.shared
        let bubbleReserve = island.secondary == nil ? 0 : IslandMetrics.bubbleGap + geometry.notchSize.height
        let pillWidth: CGFloat = island.alert != nil && viewModel.settings.alertStyle == .pill ? 360 : 0
        let visibleSize = CGSize(
            width: isOpen
                ? max(openSize.width, viewModel.closedSize.width) + framePadding * 2
                : max(viewModel.closedSize.width + bubbleReserve * 2 + 12, pillWidth),
            height: isOpen
                ? openSize.height + framePadding
                // Tall enough for the song-change pill plus its 6 pt gap.
                : viewModel.closedSize.height + (pillWidth > 0 ? 48 : 0)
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
        updateReveal()
    }
}

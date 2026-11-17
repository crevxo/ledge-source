import SwiftUI
import Combine

enum NotchState: Equatable {
    case closed
    case open
}

/// What the notch opens into. Like the Dynamic Island's expanded
/// presentation, it belongs to whichever activity holds the wings.
enum ExpandedContent: Equatable {
    case media
    case capture(bundleID: String)
    case transfers
}

@MainActor
final class NotchViewModel: ObservableObject {
    @Published var state: NotchState = .closed
    /// Chosen when the notch opens and held until it closes, so the panel does
    /// not change shape under the pointer if the activities reorder.
    @Published private(set) var expanded: ExpandedContent = .media
    @Published var geometry: NotchGeometry
    @Published var isHoveringClosedNotch = false
    /// Pin/lock: while true the open notch never auto-closes.
    @Published var isPinned = false
    /// Set while the user is dragging a resize grip. Holds the size being
    /// dragged so the panel can follow live without writing UserDefaults on
    /// every frame, and keeps the notch from auto-closing mid-drag.
    @Published var liveOpenSize: CGSize?

    let settings: SettingsStore

    /// Size of the expanded notch content (user-adjustable).
    var openSize: CGSize {
        switch expanded {
        case .media: break
        case .capture: return CGSize(width: 460, height: geometry.notchSize.height + 124)
        case .transfers:
            let rows = CGFloat(min(max(1, TransferMonitor.shared.transfers.count), TransferExpandedView.maxRows))
            return CGSize(width: 480, height: geometry.notchSize.height + 52 + rows * 54)
        }
        if let liveOpenSize { return liveOpenSize }
        return CGSize(width: max(480, settings.openWidth), height: max(250, settings.openHeight))
    }

    var isResizing: Bool { liveOpenSize != nil }

    /// Bounds for drag-resizing. The lower ends match the layout minimums the
    /// panes are built against; the upper ends keep the notch on screen.
    func resizeLimits() -> (width: ClosedRange<CGFloat>, height: ClosedRange<CGFloat>) {
        let screen = geometry.screenFrame
        return (480...max(480, screen.width - 80), 250...max(250, screen.height - 120))
    }

    /// Commits a dragged size to settings and ends the live override.
    func commitOpenSize() {
        guard let liveOpenSize else { return }
        settings.openWidth = Double(liveOpenSize.width.rounded())
        settings.openHeight = Double(liveOpenSize.height.rounded())
        self.liveOpenSize = nil
    }
    /// Width of the live-activity wing on ONE side of the cutout. Both sides
    /// are always given the same width so the black shape grows symmetrically
    /// and the hardware cutout stays exactly where it is — the previous
    /// asymmetric version needed an offset correction and drifted off-centre.
    @Published var wingWidth: CGFloat = 0

    var closedSize: CGSize {
        CGSize(width: geometry.notchSize.width + wingWidth * 2,
               height: geometry.notchSize.height)
    }

    private var hoverOpenTask: Task<Void, Never>?
    private var closeTask: Task<Void, Never>?

    var onStateChange: ((NotchState) -> Void)?

    init(geometry: NotchGeometry, settings: SettingsStore) {
        self.geometry = geometry
        self.settings = settings
    }

    // The iPhone island's expand and collapse curves (islandcn), run about 25% faster.
    static let openAnimation = Animation.spring(response: 0.39, dampingFraction: 0.824)
    static let closeAnimation = Animation.spring(response: 0.36, dampingFraction: 0.894)

    func open() {
        closeTask?.cancel()
        guard state != .open else { return }
        switch IslandCoordinator.shared.primary {
        case .capture(let session)?: expanded = .capture(bundleID: session.bundleID)
        case .transfers?: expanded = .transfers
        default: expanded = .media
        }
        // The containing NSPanel must widen before the surface can animate.
        // Animating this state mutation also animates the hosting view's local
        // centre as its coordinate space changes, which makes the notch slide
        // in from one side. NotchRootView owns the actual reveal animation once
        // the enlarged window has been laid out around the same screen centre.
        state = .open
        onStateChange?(.open)
    }

    func close(after delay: TimeInterval = 0) {
        hoverOpenTask?.cancel()
        closeTask?.cancel()
        guard state != .closed else { return }
        if delay <= 0 {
            finishClose(animated: true)
            return
        }
        closeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.finishClose(animated: true)
        }
    }

    /// Used before presenting a separate window. There is no useful morph to
    /// watch behind Settings, so close in the same run loop without animation.
    func closeImmediately() {
        hoverOpenTask?.cancel()
        closeTask?.cancel()
        guard state != .closed else { return }
        finishClose(animated: false)
    }

    private func finishClose(animated: Bool) {
        isPinned = false
        if animated {
            withAnimation(Self.closeAnimation) { state = .closed }
        } else {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { state = .closed }
        }
        onStateChange?(.closed)
    }

    func toggle() {
        state == .open ? close() : open()
    }

    func hoverChanged(_ hovering: Bool) {
        isHoveringClosedNotch = hovering
        guard settings.openOnHover else { return }
        if hovering {
            // Never hover-open while the inline HUD is showing (or being dragged) —
            // expanding would tear the volume/brightness capsule out mid-interaction.
            let peek = SneakPeekCoordinator.shared
            guard !peek.visible, !peek.isInteracting else { return }
            if settings.hapticFeedback {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            }
            hoverOpenTask?.cancel()
            hoverOpenTask = Task { [weak self] in
                guard let self else { return }
                let delay = self.settings.hoverDelay
                if delay > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                }
                guard !Task.isCancelled else { return }
                // Re-check: the HUD may have appeared during the hover delay.
                let peek = SneakPeekCoordinator.shared
                guard !peek.visible, !peek.isInteracting else { return }
                // SwiftUI can miss an exit while the closed shape is morphing.
                // Never commit a delayed hover-open after the pointer has
                // physically left the notch.
                guard self.pointerIsInsideClosedNotch else { return }
                self.open()
            }
        } else {
            hoverOpenTask?.cancel()
        }
    }

    /// Called when the pointer leaves the open notch entirely.
    func mouseExitedOpenNotch() {
        guard state == .open, !isPinned, !isResizing else { return }
        closeTask?.cancel()
        let delay = max(0, settings.closeDelay)
        closeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled,
                  self.state == .open,
                  !self.isPinned,
                  !self.isResizing else { return }
            // The view changes size and identity during the notch morph, which
            // can emit a synthetic hover-exit at the top edge. Trust the actual
            // cursor position before closing so it cannot enter an open/close
            // feedback loop.
            guard !self.pointerIsInsideOpenNotch else { return }
            self.finishClose(animated: true)
        }
    }

    func cancelPendingClose() {
        closeTask?.cancel()
    }

    private var pointerIsInsideClosedNotch: Bool {
        CGRect(
            x: geometry.screenFrame.midX - closedSize.width / 2,
            y: geometry.screenFrame.maxY - closedSize.height,
            width: closedSize.width,
            height: closedSize.height
        )
            .insetBy(dx: -3, dy: -2)
            .contains(NSEvent.mouseLocation)
    }

    private var pointerIsInsideOpenNotch: Bool {
        let size = openSize
        let frame = CGRect(
            x: geometry.screenFrame.midX - size.width / 2,
            y: geometry.screenFrame.maxY - size.height,
            width: size.width,
            height: size.height
        )
        // A few points of hysteresis keep sub-pixel shape animation and rounded
        // corners from producing edge chatter without extending into menu items.
        return frame.insetBy(dx: -4, dy: -3).contains(NSEvent.mouseLocation)
    }
}

import SwiftUI
import Combine

enum NotchState: Equatable {
    case closed
    case open
}

/// What the notch opens into. Like the Dynamic Island's expanded
/// presentation, it belongs to whichever activity holds the wings.
enum ExpandedContent: Equatable {
    case airPodsHelp
    case media
    case transfers
    case request
}

@MainActor
final class NotchViewModel: ObservableObject {
    @Published var state: NotchState = .closed
    /// Chosen when the notch opens and held until it closes, so the panel does
    /// not change shape under the pointer if the activities reorder.
    @Published private(set) var expanded: ExpandedContent = .media
    @Published var geometry: NotchGeometry
    var pillFrame: CGRect = .zero
    @Published var revealedSide: MenuBarSide?
    @Published var isHoveringClosedNotch = false
    /// Pin/lock: while true the open notch never auto-closes.
    @Published var isPinned = false

    let settings: SettingsStore

    /// Size of the expanded notch content. The player's size is set in Settings.
    var openSize: CGSize {
        switch expanded {
        case .airPodsHelp:
            return CGSize(width: max(382, islandWidth),
                          height: IslandLayout.height(content: 166, notch: geometry.notchSize.height))
        case .media: break
        // Same width as the player, so every activity is one island size.
        case .transfers:
            return CGSize(width: islandWidth,
                          height: IslandLayout.height(content: TransferExpandedView.currentHeight,
                                                      notch: geometry.notchSize.height))
        case .request:
            return CGSize(width: islandWidth,
                          height: IslandLayout.height(content: RequestExpandedView.currentHeight,
                                                      notch: geometry.notchSize.height))
        }
        // Extras get room of their own rather than squeezing the player.
        // Lyrics fit beside the cover, which is as tall as three lines.
        let extraHeight = settings.playerVolume ? SettingsStore.volumeRowHeight : 0
        let extraWidth: CGFloat = settings.playerShuffleRepeat ? 40 : 0
        let width = max(islandWidth + extraWidth, LyricsManager.shared.bilingual ? min(600, geometry.screenFrame.width - 24) : 0)
        return CGSize(width: width,
                      height: max(180, settings.openHeight) + extraHeight + playerExtraHeight)
    }

    /// Leave room for all enabled controls at the user's chosen size.
    private var playerExtraHeight: CGFloat {
        let measured = PlayerMeasure.shared.contentHeight
        guard measured > 0, expanded == .media else { return 0 }
        let needed = IslandLayout.height(content: measured, notch: geometry.notchSize.height)
        let base = max(180, settings.openHeight) + (settings.playerVolume ? SettingsStore.volumeRowHeight : 0)
        return max(0, ceil(needed - base))
    }

    /// A little larger on larger screens: the square root of how much wider
    /// the screen is than a 14-inch MacBook Pro's, so a 16-inch gains about 6%.
    var screenScale: CGFloat {
        let ratio = geometry.screenFrame.width / 1512
        return min(1.2, max(1, ratio.squareRoot()))
    }

    var islandWidth: CGFloat {
        (max(340, settings.openWidth) * screenScale).rounded()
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
        // An AirDrop request or a call opens the island and holds it open
        // until it is answered, declined, or goes away on its own.
        requestCancellable = BannerRequestWatcher.shared.$request
            .map { $0 != nil }
            .removeDuplicates()
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] present in
                guard let self else { return }
                if present {
                    if self.state == .open { self.expanded = .request } else { self.open() }
                    self.isPinned = true
                } else if self.expanded == .request {
                    self.isPinned = false
                    self.close()
                }
            }
    }
    private var requestCancellable: AnyCancellable?

    // The iPhone island's expand and collapse curves (islandcn), run about 25% faster.
    static let openAnimation = Animation.spring(response: 0.39, dampingFraction: 0.824)
    static let closeDuration = 0.32
    static let closeAnimation = Animation.timingCurve(0.22, 0.04, 0.18, 1, duration: closeDuration)

    func openAirPodsHelp() {
        guard BannerRequestWatcher.shared.request == nil else { return }
        if state == .open {
            expanded = .airPodsHelp
        } else {
            open(showHelp: true)
        }
    }

    func open() {
        open(showHelp: IslandCoordinator.shared.presentation == .alert(.airPodsControls))
    }

    private func open(showHelp: Bool) {
        closeTask?.cancel()
        guard state != .open else { return }
        if BannerRequestWatcher.shared.request != nil {
            expanded = .request
        } else if showHelp {
            expanded = .airPodsHelp
        } else {
            switch IslandCoordinator.shared.primary {
            case .transfers?: expanded = .transfers
            default: expanded = .media
            }
        }
        // The containing NSPanel must widen before the surface can animate.
        // Animating this state mutation also animates the hosting view's local
        // centre as its coordinate space changes, which makes the notch slide
        // in from one side. NotchRootView owns the actual reveal animation once
        // the enlarged window has been laid out around the same screen centre.
        state = .open
        onStateChange?(.open)
        watchForExit()
    }

    /// A backstop for hover-out that doesn't rely on SwiftUI's exit event,
    /// which a real pointer can skip (an exit during the open morph, say).
    /// Once the pointer has been inside the open island, leaving it for the
    /// close delay closes it. Opening by shortcut with the pointer elsewhere
    /// doesn't count until the pointer comes in.
    private func watchForExit() {
        exitWatchTask?.cancel()
        exitWatchTask = Task { [weak self] in
            var wasInside = false
            var outsideSince: Date?
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, !Task.isCancelled, self.state == .open else { return }
                if self.isPinned { outsideSince = nil; continue }
                if self.pointerIsInsideOpenNotch {
                    wasInside = true
                    outsideSince = nil
                } else if wasInside {
                    let since = outsideSince ?? Date()
                    outsideSince = since
                    if Date().timeIntervalSince(since) >= max(0.1, self.settings.closeDelay) {
                        self.finishClose(animated: true)
                        return
                    }
                }
            }
        }
    }
    private var exitWatchTask: Task<Void, Never>?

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
        exitWatchTask?.cancel()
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
        let hovering = hovering && revealedSide == nil
        isHoveringClosedNotch = hovering
        guard settings.openOnHover else { return }
        if hovering {
            // Never hover-open while the inline HUD is showing (or being dragged) —
            // expanding would tear the volume/brightness capsule out mid-interaction.
            let peek = SneakPeekCoordinator.shared
            guard !peek.visible, !peek.isInteracting else { return }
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
                guard self.revealedSide == nil, self.pointerIsInsideClosedNotch else { return }
                self.open()
            }
        } else {
            hoverOpenTask?.cancel()
        }
    }

    /// Called when the pointer leaves the open notch entirely.
    func mouseExitedOpenNotch() {
        guard state == .open, !isPinned else { return }
        closeTask?.cancel()
        let delay = max(0, settings.closeDelay)
        closeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled,
                  self.state == .open,
                  !self.isPinned else { return }
            // The view changes size and identity during the notch morph, which
            // can emit a synthetic hover-exit at the top edge. Trust the actual
            // cursor position before closing so it cannot enter an open/close
            // feedback loop. A slow exit can still be inside that margin (or a
            // rounded corner) when the delay ends, and no second exit event
            // will come, so keep watching until the pointer is really out.
            // Coming back in cancels this task through the hover-enter.
            while self.pointerIsInsideOpenNotch {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled, self.state == .open, !self.isPinned else { return }
            }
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

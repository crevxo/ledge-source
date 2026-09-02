import AppKit
import SkyLightWindow
import SwiftUI

/// Opt-in companion shown on the macOS lock screen.
///
/// A plain `NSWindow` cannot appear there at any level — macOS marks it
/// occluded the moment the session locks, whatever level it is given, which is
/// a deliberate protection rather than an ordering problem. SkyLight is the
/// layer the window server itself uses and is the only route onto the lock
/// screen. It is a private framework, so every use here is failure-tolerant:
/// if it stops working on a future macOS the card simply never appears.
@MainActor
final class LockScreenCompanionManager {
    static let shared = LockScreenCompanionManager()

    private var controller: NSWindowController?
    private var observers: [NSObjectProtocol] = []
    private init() {}

    func start() {
        guard observers.isEmpty else { return }
        let center = DistributedNotificationCenter.default()
        observers = [
            center.addObserver(forName: .init("com.apple.screenIsLocked"),
                               object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.show() }
            },
            center.addObserver(forName: .init("com.apple.screenIsUnlocked"),
                               object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.hide() }
            },
        ]
    }

    func stop() {
        let center = DistributedNotificationCenter.default()
        observers.forEach(center.removeObserver)
        observers.removeAll()
        hide()
    }

    private func show() {
        guard SettingsStore.shared.lockScreenCompanionEnabled,
              controller == nil,
              // `NSScreen.main` is the screen with key focus, which can be nil
              // once the session is locked.
              let screen = NSScreen.main ?? NotchGeometry.preferredScreen() ?? NSScreen.screens.first
        else { return }

        let notch = NotchGeometry.forScreen(screen).notchSize
        let card = AnyView(
            LockScreenOverlay(screenSize: screen.frame.size, notchSize: notch)
        )
        controller = SkyLightOperator.shared.delegateView(card, toScreen: screen)
    }

    private func hide() {
        controller?.close()
        controller = nil
    }

    private static let cardSize = CGSize(width: 300, height: 168)
}


/// What Lunette draws on the lock screen: a padlock under the notch.
///
/// It cannot go *inside* the cutout. That region exists in the coordinate
/// space but has no pixels behind it — it is a hole in the panel — so anything
/// drawn there is hidden by the camera housing. A screenshot still shows it,
/// because `screencapture` reads the framebuffer rather than the glass, which
/// makes screenshots a misleading way to check this particular area.
///
/// So the badge hangs just below the cutout on its own capsule, the same way
/// Lunette's closed-notch activities do.
private struct LockScreenOverlay: View {
    let screenSize: CGSize
    let notchSize: CGSize

    var body: some View {
        ZStack(alignment: .top) {
            Color.clear
            Image(systemName: "lock.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.92))
                .frame(width: 34, height: 24)
                .background(Capsule(style: .continuous).fill(.black.opacity(0.92)))
                .overlay(Capsule(style: .continuous).strokeBorder(.white.opacity(0.10), lineWidth: 0.75))
                .shadow(color: .black.opacity(0.3), radius: 6, y: 2)
                // Clear of the cutout, plus a small gap.
                .padding(.top, notchSize.height + 6)
        }
        .frame(width: screenSize.width, height: screenSize.height)
        .allowsHitTesting(false)
    }
}

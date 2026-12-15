import SwiftUI

/// The island's margins, scaled from Apple's AirDrop card: content sits about
/// a fourteenth of the width in from each side and a little further from the
/// bottom, clear of the rounded corners.
enum IslandLayout {
    static let sideInset: CGFloat = 26
    static let bottomInset: CGFloat = 24
    static let topGap: CGFloat = 6

    /// Total height for content of `height` below a cutout of `notch` height.
    static func height(content: CGFloat, notch: CGFloat) -> CGFloat {
        notch + topGap + content + bottomInset
    }
}

extension Notification.Name {
    static let ledgeOpenSettings = Notification.Name("Ledge.openSettings")
}

/// The expanded notch: the now-playing player, with a settings button.
struct OpenNotchView: View {
    @EnvironmentObject var vm: NotchViewModel
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Content starts just below the cutout; the controls live in the
            // strip beside it, which is otherwise empty black.
            .padding(.top, vm.geometry.notchSize.height + IslandLayout.topGap)
            .padding(.horizontal, IslandLayout.sideInset)
            .padding(.bottom, IslandLayout.bottomInset)
            .overlay(alignment: .topTrailing) {
                controlBar
                    .frame(height: vm.geometry.notchSize.height)
                    .padding(.trailing, IslandLayout.sideInset - 4)
            }
            .foregroundStyle(.white)
    }

    @ObservedObject private var capture = CaptureMonitor.shared
    @ViewBuilder
    private var content: some View {
        switch vm.expanded {
        case .media:
            MediaPlayerCard()
        case .capture(let bundleID):
            if let session = capture.sessions.first(where: { $0.bundleID == bundleID }) {
                CaptureExpandedView(session: session)
            } else {
                Label("Ended", systemImage: "checkmark.circle")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.6))
            }
        case .transfers:
            TransferExpandedView()
        case .request:
            RequestExpandedView()
        }
    }

    /// Settings only. Quit is in the notch's right-click menu.
    private var controlBar: some View {
        Button {
            NotificationCenter.default.post(name: .ledgeOpenSettings, object: nil)
        } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.55))
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.ledgePlain)
        .help("Ledge Settings")
    }
}

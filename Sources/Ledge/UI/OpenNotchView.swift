import SwiftUI

extension Notification.Name {
    static let ledgeOpenSettings = Notification.Name("Ledge.openSettings")
}

/// The expanded notch: the now-playing player, with pin, settings, and quit.
struct OpenNotchView: View {
    @EnvironmentObject var vm: NotchViewModel
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Content starts just below the cutout; the controls live in the
            // strip beside it, which is otherwise empty black.
            .padding(.top, vm.geometry.notchSize.height + 4)
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
            .overlay(alignment: .topTrailing) {
                controlBar
                    .frame(height: vm.geometry.notchSize.height)
                    .padding(.trailing, 16)
            }
            .foregroundStyle(.white)
    }

    @ObservedObject private var capture = CaptureMonitor.shared

    @ViewBuilder
    private var content: some View {
        switch vm.expanded {
        case .media:
            // Artwork shrinks on a narrow notch so the controls keep their room.
            MediaPlayerCard(artworkSize: vm.openSize.width < 600 ? 118 : 152)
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
        }
    }

    private var controlBar: some View {
        HStack(spacing: 5) {
            Button {
                vm.isPinned.toggle()
                if vm.isPinned { vm.cancelPendingClose() }
            } label: {
                Image(systemName: vm.isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(vm.isPinned ? settings.accentColor : Color.white.opacity(0.55))
                    .frame(width: 24, height: 22)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(vm.isPinned ? 0.12 : 0)))
            }
            .buttonStyle(.ledgePlain)
            .help(vm.isPinned ? "Unpin Ledge" : "Keep Ledge open")
            Button {
                NotificationCenter.default.post(name: .ledgeOpenSettings, object: nil)
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .frame(width: 24, height: 22)
            }
            .buttonStyle(.ledgePlain)
            .help("Ledge Settings")
            Button {
                NSApp.terminate(nil)
            } label: {
                Image(systemName: "power")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .frame(width: 26, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.ledgePlain)
            .help("Quit Ledge")
        }
    }
}

import SwiftUI

extension Notification.Name {
    static let ledgeOpenSettings = Notification.Name("Ledge.openSettings")
}

/// The expanded notch: the now-playing player, with pin, settings, and quit.
struct OpenNotchView: View {
    @EnvironmentObject var vm: NotchViewModel
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        VStack(spacing: 6) {
            controlBar
            // Artwork shrinks on a narrow notch so the controls keep their room.
            MediaPlayerCard(artworkSize: vm.openSize.width < 600 ? 118 : 152)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.top, vm.geometry.notchSize.height + 2)
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
        .foregroundStyle(.white)
    }

    private var controlBar: some View {
        HStack(spacing: 5) {
            Spacer()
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

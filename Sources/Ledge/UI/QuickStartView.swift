import SwiftUI

struct QuickStartView: View {
    let openPlayer: () -> Void
    let openSettings: () -> Void
    let shortcutAvailable: Bool
    let notched: Bool

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                Color.clear
                HStack {
                    Image(systemName: "music.note").foregroundStyle(.black)
                        .frame(width: 22, height: 22)
                        .background(.indigo.gradient, in: RoundedRectangle(cornerRadius: 5))
                    Spacer()
                    WaveformBars(heights: [4, 9, 15, 11, 6, 4], maxHeight: 16,
                                 barWidth: IslandWaveform.barWidth, spacing: IslandWaveform.spacing,
                                 tint: Color(red: 0.72, green: 0.76, blue: 1))
                }
                .padding(.horizontal, 20)
                .frame(width: 238, height: 42)
                .background(NotchShape().fill(.black))
                .accessibilityHidden(true)
                Text("Welcome to Ledge").font(.system(size: 26, weight: .bold)).padding(.top, 72)
            }
            .frame(height: 126)
            VStack(alignment: .leading, spacing: 19) {
                row("cursorarrow", "Open the player", notched
                    ? "Click the notch or hover over it. Move away to close the player."
                    : "Click or hover at the top center of your screen. Move away to close the player.")
                row("playpause.fill", "Start playing music", "Play a track in your music app. Use Ledge to pause, skip, or scrub through the song.")
                row("gearshape", "Make it yours", "Right-click the notch for Settings. Choose which alerts you see and turn on optional features like live audio or synced lyrics.")
            }
            .padding(.horizontal, 32)
            Divider().padding(.top, 24)
            HStack {
                Button("Settings…", action: openSettings).ledgeGlassButtons()
                Spacer()
                if shortcutAvailable {
                    Text("⌥⌘N").font(.body.monospaced()).foregroundStyle(.secondary)
                        .help("Toggle Ledge")
                }
                if #available(macOS 26.0, *) {
                    playerButton.buttonStyle(.glassProminent)
                } else {
                    playerButton.buttonStyle(.borderedProminent)
                }
            }
            .controlSize(.large)
            .padding(20)
        }
        .frame(width: 448)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            Color.clear
                .ledgeGlass(in: RoundedRectangle(cornerRadius: 26, style: .continuous),
                            tint: .indigo.opacity(0.08))
        }
        .ignoresSafeArea()
    }

    private var playerButton: some View {
        Button("Open Player", action: openPlayer).keyboardShortcut(.defaultAction)
    }

    private func row(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.title3).foregroundStyle(.primary).frame(width: 30, height: 30)
                .background(.indigo.opacity(0.16), in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

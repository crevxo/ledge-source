import SwiftUI

struct QuickStartView: View {
    let openPlayer: () -> Void
    let openSettings: () -> Void
    let shortcutAvailable: Bool
    let notched: Bool
    let skip: () -> Void
    @State var permissions = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
                Text(permissions ? "Optional access" : "Welcome to Ledge").font(.system(size: 26, weight: .bold)).padding(.top, 72)
            }
            .frame(height: 126)
            if permissions {
                QuickStartPermissions()
                    .padding(.horizontal, 24)
            } else {
                welcome
            }
            Spacer(minLength: 0)
            Divider().padding(.top, 24)
            HStack {
                if permissions {
                    Button("Back") { permissions = false }.ledgeGlassButtons()
                } else {
                    Button("Settings…", action: openSettings).ledgeGlassButtons()
                }
                Spacer()
                if permissions {
                    Button("Skip for Now", action: skip).buttonStyle(.plain)
                } else if shortcutAvailable {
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
        .frame(width: 448, height: 474)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: permissions)
        .background {
            Color.clear
                .ledgeGlass(in: RoundedRectangle(cornerRadius: 26, style: .continuous),
                            tint: .indigo.opacity(0.08))
        }
        .ignoresSafeArea()
    }

    private var playerButton: some View {
        Button(permissions ? "Open Player" : "Continue") {
            if permissions { openPlayer() } else { permissions = true }
        }
        .keyboardShortcut(.defaultAction)
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 19) {
            row("cursorarrow", "Open the player", notched
                ? "Click the notch or hover over it. Move away to close the player."
                : "Click or hover at the top center of your screen. Move away to close the player.")
            row("playpause.fill", "Start playing music", "Play a track in your music app. Use Ledge to pause, skip, or scrub through the song.")
            row("gearshape", "Make it yours", "Right-click the notch for Settings. Choose which alerts you see and turn on optional features like live audio or synced lyrics.")
        }
        .padding(.horizontal, 32)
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

private struct QuickStartPermissions: View {
    @ObservedObject private var interceptor = MediaKeyInterceptor.shared
    @State private var audio: AudioCheck = .ready
    @AppStorage("media.realAudioWaveform") private var liveAudio = false
    private enum AudioCheck { case ready, checking, verified, retry }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Ledge works without these. You can set them up later in Settings.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            permission("waveform", "System audio", audioHelp) {
                switch audio {
                case .verified: granted
                case .checking: Button("Cancel") { audio = .ready }
                case .ready, .retry:
                    Button(audio == .retry ? "Try Again" : "Enable Live") { audio = .checking }
                }
            }
            permission("accessibility", "Accessibility", "Lets Smart Reveal check for menu icons and Ledge handle volume keys when enabled.") {
                if interceptor.axStatus { granted }
                else { Button("Grant Access…") { interceptor.requestPermission() } }
            }
            permission("folder", "Files and folders", "Choose where Ledge can look for cover art in local music files.") {
                ArtworkFolderAccess()
            }
        }
        .task {
            interceptor.refreshPermissionStatus()
            if liveAudio && SystemAudioMeter.shared.hasConfirmedSignal { audio = .verified }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            interceptor.refreshPermissionStatus()
        }
        .task(id: audio) {
            guard audio == .checking, !Task.isCancelled else { return }
            let meter = SystemAudioMeter.shared
            meter.acquire()
            defer { meter.release(immediately: true) }
            for _ in 0..<100 {
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                guard !Task.isCancelled, audio == .checking else { return }
                if meter.hasConfirmedSignal {
                    MusicManager.shared.showVisualizer = true
                    liveAudio = true
                    audio = .verified
                    return
                }
                if !meter.isCapturing { break }
            }
            audio = .retry
        }
    }

    private var audioHelp: String {
        switch audio {
        case .ready: return "Play music to enable a live waveform. Audio stays on your Mac."
        case .checking: return "Checking for music. Allow system audio recording if asked."
        case .verified: return "The live waveform is on. Audio stays on your Mac."
        case .retry: return "No signal. Play music and check System Audio Recording in System Settings."
        }
    }

    private var granted: some View {
        Label("Granted", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
    }

    private func permission<Control: View>(_ symbol: String, _ title: String, _ detail: String,
                                           @ViewBuilder control: () -> Control) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.title3).frame(width: 30, height: 30)
                .background(.indigo.opacity(0.16), in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control().ledgeGlassButtons().fixedSize()
        }
    }
}

struct ArtworkFolderAccess: View {
    typealias Folder = MediaLocalFileArtwork.Folder
    @State private var granted = Set<Folder>()
    @State private var pending: Folder?
    @State private var denied: Folder?

    var body: some View {
        Menu {
            ForEach(Folder.allCases, id: \.self) { folder in
                Button {
                    pending = folder
                    Task {
                        if await MediaLocalFileArtwork.requestAccess(to: folder) {
                            MusicManager.shared.retryMissingArtwork()
                            granted.insert(folder)
                            denied = nil
                        } else {
                            granted.remove(folder)
                            denied = folder
                        }
                        pending = nil
                    }
                } label: {
                    Label(folder.rawValue, systemImage: granted.contains(folder) ? "checkmark.circle.fill" : "folder")
                }
            }
            if denied != nil {
                Divider()
                Button("Files and Folders Settings…") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        } label: {
            if pending != nil { Text("Checking…") }
            else if denied != nil { Text("Check Access") }
            else if granted.isEmpty { Text("Choose…") }
            else if let first = granted.first { Label(granted.count == 1 ? first.rawValue : "Both folders", systemImage: "checkmark.circle.fill") }
        }
        .disabled(pending != nil)
        .fixedSize()
    }
}

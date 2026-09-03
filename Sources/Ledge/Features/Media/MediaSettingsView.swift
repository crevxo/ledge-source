import SwiftUI

/// Settings pane for the media widget — add as a section/tab of the
/// settings window.
struct MediaSettingsView: View {
    @ObservedObject private var manager = MusicManager.shared
    @AppStorage("media.lyricsEnabled") private var lyricsEnabled = false
    @AppStorage("media.realAudioWaveform") private var realAudioWaveform = false
    @AppStorage("liveActivities.wingLiveLevels") private var wingLiveLevels = false
    @AppStorage("media.remoteArtwork") private var remoteArtwork = false

    enum WaveformStyle: Hashable { case off, animated, live }

    private var waveformStyle: Binding<WaveformStyle> {
        Binding(
            get: {
                guard manager.showVisualizer else { return .off }
                return realAudioWaveform ? .live : .animated
            },
            set: { style in
                manager.showVisualizer = style != .off
                realAudioWaveform = style == .live
                if style != .live { wingLiveLevels = false }
            }
        )
    }

    var body: some View {
        Form {
            Section("Now Playing") {
                Toggle("Show media controls", isOn: $manager.mediaEnabled)

                Picker("Show media from", selection: Binding(
                    get: { manager.sourceFilter },
                    set: { manager.sourceFilter = $0 }
                )) {
                    ForEach(MediaSourceFilter.allCases) { filter in
                        Text(filter.displayName).tag(filter)
                    }
                }
                .disabled(!manager.mediaEnabled)

                // One picker instead of two dependent toggles, and the wing's
                // copy of the same choice now lives here beside it rather than
                // in a separate pane.
                Picker("Waveform", selection: waveformStyle) {
                    Text("Off").tag(WaveformStyle.off)
                    Text("Animated").tag(WaveformStyle.animated)
                    Text("Live audio levels").tag(WaveformStyle.live)
                }
                .disabled(!manager.mediaEnabled)
                Toggle("Live levels in the notch wings too", isOn: $wingLiveLevels)
                    .disabled(!manager.mediaEnabled || !realAudioWaveform)
                Text("Live levels need macOS Recording permission, and the wings hold that open for as long as a track plays. The animated waveform never asks and costs nothing.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Look up missing artwork online", isOn: $remoteArtwork)
                    .disabled(!manager.mediaEnabled)
                Text("Some tracks carry no artwork — a local file played through Spotify shows a cover in Spotify's own window but publishes none. This looks the release up by artist and album on MusicBrainz. Nothing else about your listening is sent.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Synced lyrics", isOn: $lyricsEnabled)
                    .disabled(!manager.mediaEnabled)
            }

            Section("Status") {
                statusRow(
                    ok: manager.adapterResourcesAvailable,
                    okText: "MediaRemote adapter available",
                    failText: "MediaRemote adapter not bundled — using app-specific fallback only"
                )
                if manager.usingScriptFallback {
                    statusRow(
                        ok: true,
                        okText: "Using AppleScript fallback (\(manager.playback?.appName ?? "Spotify / Apple Music"))",
                        failText: ""
                    )
                }
                if manager.automationPermissionDenied {
                    HStack {
                        statusRow(
                            ok: false,
                            okText: "",
                            failText: "Automation access denied for Spotify / Music"
                        )
                        Spacer()
                        Button("Open Settings") {
                            manager.openAutomationSettings()
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func statusRow(ok: Bool, okText: String, failText: String) -> some View {
        HStack(spacing: 7) {
            Circle()
                .fill(ok ? Color.green.opacity(0.85) : Color.orange.opacity(0.9))
                .frame(width: 7, height: 7)
            Text(ok ? okText : failText)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
    }
}

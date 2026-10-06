import SwiftUI

/// Settings pane for the media widget — add as a section/tab of the
/// settings window.
struct MediaSettingsView: View {
    @ObservedObject private var manager = MusicManager.shared
    @AppStorage("media.lyricsEnabled") private var lyricsEnabled = false
    @AppStorage("media.realAudioWaveform") private var realAudioWaveform = false
    @AppStorage("liveActivities.wingLiveLevels") private var wingLiveLevels = false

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
            Section {
                Toggle("Media player", isOn: $manager.mediaEnabled)
            }

            Section {
                Picker("Show media from", selection: Binding(
                    get: { manager.sourceFilter },
                    set: { manager.sourceFilter = $0 }
                )) {
                    ForEach(MediaSourceFilter.allCases) { filter in
                        Text(filter.displayName).tag(filter)
                    }
                }
                Picker("Waveform", selection: waveformStyle) {
                    Text("Off").tag(WaveformStyle.off)
                    Text("Animated").tag(WaveformStyle.animated)
                    Text("Live audio").tag(WaveformStyle.live)
                }
                if realAudioWaveform, manager.showVisualizer {
                    Toggle("Live audio in the notch too", isOn: $wingLiveLevels)
                        .padding(.leading, 16)
                }
                Toggle("Synced lyrics", isOn: $lyricsEnabled)
                Toggle("Find missing artwork online", isOn: $manager.remoteArtworkEnabled)
            } footer: {
                Text("Live audio needs Recording permission. Missing artwork is looked up on MusicBrainz by artist and album only.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .disabled(!manager.mediaEnabled)

            // Only when something is wrong; a healthy setup has nothing to say.
            if !manager.adapterResourcesAvailable || manager.automationPermissionDenied {
                Section {
                    if !manager.adapterResourcesAvailable {
                        statusRow(ok: false, okText: "", failText: "Now-playing adapter missing; using the Spotify and Music fallback")
                    }
                    if manager.automationPermissionDenied {
                        HStack {
                            statusRow(ok: false, okText: "", failText: "Spotify or Music control was denied")
                            Spacer()
                            Button("Open Settings") { manager.openAutomationSettings() }
                                .controlSize(.small)
                        }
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

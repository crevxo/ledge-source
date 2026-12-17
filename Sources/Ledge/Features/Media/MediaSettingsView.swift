import AppKit
import SwiftUI

/// Settings pane for the media widget — add as a section/tab of the
/// settings window.
struct MediaSettingsView: View {
    @ObservedObject private var manager = MusicManager.shared
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var lyrics = LyricsManager.shared
    @AppStorage("media.realAudioWaveform") private var realAudioWaveform = false
    @AppStorage("liveActivities.wingLiveLevels") private var wingLiveLevels = false
    @AppStorage(SystemAudioMeter.waveformSourceKey) private var waveformSource = ""

    @State private var confirmClearLyrics = false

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
        SettingsPage(pane: .media) {
            Section {
                Toggle("Media player", isOn: $manager.mediaEnabled)
                    .resettable($manager.mediaEnabled, to: true)
            }

            Section {
                Picker("Show media from", selection: Binding(
                    get: { manager.sourceFilter },
                    set: { manager.sourceFilter = $0 }
                )) {
                    ForEach(manager.sourceChoices) { filter in
                        Text(filter.displayName).tag(filter)
                    }
                }
                .resettable(isDefault: manager.sourceFilter == .any) { manager.sourceFilter = .any }
                Picker("Waveform", selection: waveformStyle) {
                    Text("Off").tag(WaveformStyle.off)
                    Text("Animated").tag(WaveformStyle.animated)
                    Text("Live audio").tag(WaveformStyle.live)
                }
                .resettable(waveformStyle, to: .animated)
                if realAudioWaveform, manager.showVisualizer {
                    Text("Live audio uses macOS audio capture. The animated waveform works without it.")
                        .font(.caption).foregroundStyle(.secondary)
                    Picker("Listen to", selection: $waveformSource) {
                        Text("Any audio").tag("")
                        Divider()
                        ForEach(WaveformSourceApp.choices(including: waveformSource)) { app in
                            Text(app.name).tag(app.bundleID)
                        }
                    }
                    .resettable($waveformSource, to: "")
                    .padding(.leading, 16)
                    .onChange(of: waveformSource) { _, _ in
                        SystemAudioMeter.shared.sourceDidChange()
                    }
                    Toggle("Live audio in the notch too", isOn: $wingLiveLevels)
                        .resettable($wingLiveLevels, to: false)
                        .disabled(!settings.liveActivitiesEnabled || !settings.wrapAroundNotch)
                        .padding(.leading, 16)
                }
                Toggle("Shuffle and repeat", isOn: $settings.playerShuffleRepeat)
                    .resettable($settings.playerShuffleRepeat, to: true)
                Toggle("Volume and AirPlay", isOn: $settings.playerVolume)
                    .resettable($settings.playerVolume, to: false)
                if settings.playerVolume {
                    Picker("Volume controls", selection: $manager.volumeTarget) {
                        Text("Player").tag("player")
                        Text("Mac").tag("system")
                    }
                    .resettable($manager.volumeTarget, to: "player")
                    .padding(.leading, 16)
                }
                Toggle("Synced lyrics", isOn: $lyrics.lyricsEnabled)
                    .resettable($lyrics.lyricsEnabled, to: false)
                Text("Ledge sends the track title, artist, and duration to LRCLIB for lyrics.")
                    .font(.caption).foregroundStyle(.secondary)
                if #available(macOS 15, *), lyrics.lyricsEnabled {
                    LyricTranslationSettings(lyrics: lyrics)
                }
                LabeledContent("Local artwork") { ArtworkFolderAccess() }
                Toggle("Find missing artwork online", isOn: $manager.remoteArtworkEnabled)
                    .resettable($manager.remoteArtworkEnabled, to: false)
                Text("Artwork lookup sends the artist and album to MusicBrainz.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .disabled(!manager.mediaEnabled)

            Section("Lyrics cache") {
                HStack {
                    if lyrics.cacheClearFailed {
                        Text("Couldn’t delete the cache file. Try again.").foregroundStyle(.red)
                    } else if lyrics.isClearingCache {
                        Text("Clearing cache…")
                    } else if lyrics.unreadableCache {
                        Text("Can’t read saved lyrics").foregroundStyle(.secondary)
                    } else if lyrics.cachedSongCount == 0 {
                        Text("No saved songs").foregroundStyle(.secondary)
                    } else {
                        Text(lyrics.cachedSongCount == 1 ? "1 saved song" : "\(lyrics.cachedSongCount) saved songs")
                    }
                    if lyrics.cacheBytes > 0 && !lyrics.isClearingCache && !lyrics.cacheClearFailed {
                        Text(ByteCountFormatter.string(fromByteCount: lyrics.cacheBytes, countStyle: .file))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Clear Lyrics Cache…") { confirmClearLyrics = true }
                        .disabled(!lyrics.canClearCache)
                        .alert("Clear the lyrics cache?", isPresented: $confirmClearLyrics) {
                            Button("Cancel", role: .cancel) {}
                            Button("Clear Cache", role: .destructive) {
                                Task { await lyrics.clearCache() }
                            }
                        } message: {
                            Text("This deletes saved lyrics and translations from this Mac. Lyrics on screen stay visible. On replay, lyrics may load more slowly and need internet access until saved again. Your music, artwork, and settings stay unchanged.")
                        }
                }
            }

            // Only when something is wrong; a healthy setup has nothing to say.
            if !manager.adapterResourcesAvailable || manager.automationPermissionDenied {
                Section {
                    if !manager.adapterResourcesAvailable {
                        statusRow(ok: false, okText: "", failText: "Only Spotify and Music can be shown")
                    }
                    if manager.automationPermissionDenied {
                        HStack {
                            statusRow(ok: false, okText: "", failText: "Spotify or Music access denied")
                            Spacer()
                            Button("Open Settings") { manager.openAutomationSettings() }
                                .controlSize(.small)
                        }
                    }
                }
            }
        }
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

/// An app the live waveform can listen to on its own.
struct WaveformSourceApp: Identifiable, Hashable {
    let bundleID: String
    let name: String
    var id: String { bundleID }

    /// Common players first when installed, then every other running app with
    /// a window, then the saved choice if it's none of those.
    static func choices(including selected: String) -> [WaveformSourceApp] {
        let preferred = ["com.spotify.client", "com.apple.Music"]
        var seen = Set<String>()
        var result: [WaveformSourceApp] = []

        func add(_ bundleID: String, name: String?) {
            guard !bundleID.isEmpty, bundleID != Bundle.main.bundleIdentifier,
                  seen.insert(bundleID).inserted else { return }
            result.append(WaveformSourceApp(bundleID: bundleID, name: name ?? displayName(for: bundleID)))
        }

        for bundleID in preferred where NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil {
            add(bundleID, name: nil)
        }
        let running = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> (String, String)? in
                guard let id = app.bundleIdentifier else { return nil }
                return (id, app.localizedName ?? displayName(for: id))
            }
            .sorted { $0.1.localizedCaseInsensitiveCompare($1.1) == .orderedAscending }
        for (id, name) in running { add(id, name: name) }
        if !selected.isEmpty { add(selected, name: nil) }
        return result
    }

    private static func displayName(for bundleID: String) -> String {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return bundleID }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }
}

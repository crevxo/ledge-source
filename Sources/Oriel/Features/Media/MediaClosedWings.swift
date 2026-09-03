import AppKit
import SwiftUI

/// Compact artwork thumbnail for the left wing of the closed notch.
/// Renders nothing when media is disabled or idle (integrator can gate
/// `wingWidth` on `MusicManager.shared.playback != nil`).
struct MediaClosedWingLeft: View {
    @ObservedObject private var manager = MusicManager.shared

    var body: some View {
        if manager.mediaEnabled, let playback = manager.playback, playback.hasContent {
            thumbnail(playback)
                // The six-point outer flare narrows the first rows of the
                // wing. Shift one point inward so artwork never grazes it,
                // without changing the wing's measured width.
                .padding(.leading, 6)
                .padding(.trailing, 4)
                .frame(maxHeight: .infinity, alignment: .center)
                .transition(.opacity.combined(with: .scale(scale: 0.6)))
        }
    }

    @ViewBuilder
    private func thumbnail(_ playback: MediaPlaybackState) -> some View {
        Group {
            if let image = playback.artworkImage {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else if let icon = manager.sourceAppIcon {
                Image(nsImage: icon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(Color.white.opacity(0.1))
                    .overlay(
                        Image(systemName: "music.note")
                            .font(.system(size: 9))
                            .foregroundStyle(.white.opacity(0.5))
                    )
            }
        }
        .frame(width: 20, height: 20)
        .clipShape(RoundedRectangle(cornerRadius: 2.5, style: .continuous))
        .opacity(playback.isPlaying ? 1 : 0.55)
        .animation(.easeOut(duration: 0.25), value: playback.isPlaying)
    }
}

/// Animated 4-bar audio visualizer for the right wing of the closed notch.
/// Animates only while playing; tinted with the artwork average color.
struct MediaClosedWingRight: View {
    @ObservedObject private var manager = MusicManager.shared
    @AppStorage("liveActivities.wingLiveLevels") private var liveLevels = false

    var body: some View {
        // Only while actually playing — the paused stubs read as four mystery
        // dots in the closed bar (the artwork thumbnail already says "media").
        if manager.mediaEnabled,
           manager.showVisualizer,
           let playback = manager.playback,
           playback.hasContent,
           playback.isPlaying {
            // The wing is up for as long as music plays, so real capture here
            // holds a Core Audio process tap open for whole albums and keeps
            // the macOS audio-capture indicator lit. That is the user's call
            // to make, not a default.
            Group {
                if liveLevels {
                    RealAudioWaveform(
                        isPlaying: true,
                        isStalled: manager.isStalled,
                        tint: manager.artworkTint,
                        barCount: 4,
                        maxBarHeight: 13,
                        barWidth: 2.5,
                        spacing: 2.5
                    )
                } else {
                    MediaAudioVisualizer(
                        isPlaying: !manager.isStalled,
                        tint: manager.artworkTint,
                        barCount: 4,
                        maxBarHeight: 13,
                        barWidth: 2.5,
                        spacing: 2.5
                    )
                }
            }
            .padding(.trailing, 6)
            .padding(.leading, 5)
            .frame(maxHeight: .infinity, alignment: .center)
            .transition(.opacity.combined(with: .scale(scale: 0.6)))
        }
    }
}

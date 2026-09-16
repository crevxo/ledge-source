import AppKit
import SwiftUI

/// Fixed closed-wing dimensions. Both sides reserve this exact width so the
/// hardware cutout remains centred even though artwork and the waveform have
/// different intrinsic widths.
enum ClosedMediaWingMetrics {
    /// The shape's six-point flare is not visible padding: it consumes the
    /// first six points of the wing. Reserve another six points after it so
    /// content has a genuine black border at the straight side of the shape.
    static let flareInset: CGFloat = 6
    static let visibleOuterPadding: CGFloat = 6
    static let width: CGFloat = 46
    static let artworkSize: CGFloat = 22
    static let artworkOuterInset: CGFloat = 14
    static let artworkInnerInset: CGFloat = 10
    /// Four 3 pt bars with 3 pt gaps.
    static let waveformWidth: CGFloat = 21
    static let waveformHeight: CGFloat = 20
    static let waveformInnerInset: CGFloat = 9
    static let waveformOuterInset: CGFloat = 16
}

/// Compact artwork thumbnail for the left wing of the closed notch.
/// Renders nothing when media is disabled or idle (integrator can gate
/// `wingWidth` on `MusicManager.shared.playback != nil`).
struct MediaClosedWingLeft: View {
    @ObservedObject private var manager = MusicManager.shared

    var body: some View {
        if manager.mediaEnabled, let playback = manager.playback, playback.hasContent {
            thumbnail(playback)
                // Keep the thumbnail clear of both the outer flare and the
                // physical cutout. The wing itself supplies the black margin.
                .padding(.leading, ClosedMediaWingMetrics.artworkOuterInset)
                .padding(.trailing, ClosedMediaWingMetrics.artworkInnerInset)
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
        .frame(width: ClosedMediaWingMetrics.artworkSize,
               height: ClosedMediaWingMetrics.artworkSize)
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
                        maxBarHeight: ClosedMediaWingMetrics.waveformHeight,
                        barWidth: 3,
                        spacing: 3
                    )
                } else {
                    MediaAudioVisualizer(
                        isPlaying: !manager.isStalled,
                        tint: manager.artworkTint,
                        barCount: 4,
                        maxBarHeight: ClosedMediaWingMetrics.waveformHeight,
                        barWidth: 3,
                        spacing: 3
                    )
                }
            }
            // Give the waveform the same deliberate breathing room as the
            // artwork; its bars are narrower, so it receives a fixed canvas
            // before the symmetrical wing insets are applied.
            .frame(width: ClosedMediaWingMetrics.waveformWidth,
                   height: ClosedMediaWingMetrics.waveformHeight,
                   alignment: .center)
            .padding(.leading, ClosedMediaWingMetrics.waveformInnerInset)
            .padding(.trailing, ClosedMediaWingMetrics.waveformOuterInset)
            .frame(maxHeight: .infinity, alignment: .center)
            .transition(.opacity.combined(with: .scale(scale: 0.6)))
        }
    }
}

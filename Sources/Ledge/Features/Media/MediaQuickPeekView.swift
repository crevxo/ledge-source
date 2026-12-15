import AppKit
import SwiftUI

/// Compact artwork + title slide-in shown next to the closed notch when the
/// song changes. The integrator overlays this while
/// `MusicManager.shared.showQuickPeek` is true (auto-clears after ~2.8 s), e.g.:
///
///     if musicManager.showQuickPeek {
///         MediaQuickPeekView()
///             .transition(.move(edge: .top).combined(with: .opacity))
///     }
struct MediaQuickPeekView: View {
    @ObservedObject private var manager = MusicManager.shared

    /// During the brief track-change peek this is the snapshot that triggered
    /// it; while the pill is kept up persistently it must follow live state, or
    /// it would sit there showing whatever was playing at the last peek.
    private var displayed: MediaPlaybackState? {
        manager.showQuickPeek ? (manager.quickPeekPlayback ?? manager.playback) : manager.playback
    }

    var body: some View {
        if let playback = displayed {
            HStack(spacing: 8) {
                artwork(playback)
                VStack(alignment: .leading, spacing: 0) {
                    Text(playback.title.isEmpty ? "Unknown title" : playback.title)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !playback.artist.isEmpty {
                        Text(playback.artist)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: 170, alignment: .leading)
                // Closed activities are brief and must stay cheap: the full
                // player owns real system-audio capture, while this indicator
                // follows verified play/pause state without creating a tap.
                if manager.showVisualizer {
                    MediaAudioVisualizer(
                        isPlaying: playback.isPlaying && !manager.isStalled,
                        tint: pillTint,
                        barCount: IslandWaveform.bars,
                        maxBarHeight: 10,
                        barWidth: IslandWaveform.barWidth,
                        spacing: IslandWaveform.spacing
                    )
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .fixedSize()
        }
    }

    /// On macOS 26 this view sits on Liquid Glass, which turns light over a
    /// bright page; the artwork tint is tuned for black and would vanish there.
    private var pillTint: Color {
        if #available(macOS 26.0, *) {
            return MediaArtworkColor.glassSafe(manager.artworkTint)
        }
        return manager.artworkTint
    }

    @ViewBuilder
    private func artwork(_ playback: MediaPlaybackState) -> some View {
        Group {
            if let image = playback.artworkImage {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.primary.opacity(0.1))
                    .overlay(
                        Image(systemName: "music.note")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                    )
            }
        }
        .frame(width: 18, height: 18)
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}

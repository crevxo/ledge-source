import AppKit
import SwiftUI

/// The now-playing player in the open notch.
struct MediaPlayerCard: View {
    @ObservedObject private var manager = MusicManager.shared
    @ObservedObject private var lyrics = LyricsManager.shared
    @ObservedObject private var settings = SettingsStore.shared

    var body: some View {
        Group {
            if !manager.mediaEnabled {
                disabledState
            } else if let playback = manager.playback, playback.hasContent {
                playerBody(playback)
            } else {
                emptyState
            }
        }
        // Sits straight on the notch's black, with no panel of its own.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            manager.refreshSystemVolume()
            lyrics.schedule(for: manager.playback)
        }
        // Spotify announces neither repeat nor shuffle changes, so while the
        // player is open it is asked every couple of seconds.
        .task(id: manager.playback?.bundleIdentifier ?? "") {
            while !Task.isCancelled {
                manager.refreshPlayerModes()
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
    }

    // MARK: Full player

    /// Laid out like the iPhone's expanded Dynamic Island: a small cover beside
    /// the title, the waveform top right, an inline progress row, and the
    /// transport centred below, with shuffle and repeat at its edges.
    private func playerBody(_ playback: MediaPlaybackState) -> some View {
        VStack(spacing: 0) {
            header(playback)
            MediaSeekBar(
                playback: playback,
                tint: .white,
                onSeek: { seconds in
                    guard playback.matchesSourceAndTrack(manager.playback) else { return }
                    manager.seek(to: seconds)
                }
            )
            .id([playback.bundleIdentifier ?? "", playback.trackIdentity])
            .padding(.top, 10)
            transportRow(playback)
                .padding(.top, 9)
            if settings.playerVolume {
                volumeRow
                    .padding(.top, 16)
            }
        }
        // Measure the controls and reserved lyric space, independent of the current line.
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            if !LyricsManager.hiddenForRender { PlayerMeasure.shared.contentHeight = height }
        }
        .onDisappear { PlayerMeasure.shared.contentHeight = 0 }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func header(_ playback: MediaPlaybackState) -> some View {
        let lines = lyrics.lyricsEnabled && !LyricsManager.hiddenForRender ? lyrics.lines : []
        // With lyrics the column is as tall as the cover, so the title's capitals
        // line up with the cover's top edge. The offset is the space between the
        // title's frame and its capitals, from the font's own metrics; it moves
        // only the drawing, not the layout.
        return HStack(alignment: lines.isEmpty ? .center : .top, spacing: LyricLayout.gap) {
            artwork(playback, size: LyricLayout.coverSize)
            PlayerTrackInfo(playback: playback, lines: lines)
                .offset(y: lines.isEmpty ? 0 : -PlayerTrackInfo.titleCapInset + 1.5)
            if manager.showVisualizer {
                RealAudioWaveform(
                    isPlaying: playback.isPlaying,
                    isStalled: manager.isStalled,
                    tint: manager.artworkTint,
                    barCount: IslandWaveform.bars,
                    maxBarHeight: 12,
                    barWidth: IslandWaveform.barWidth,
                    spacing: IslandWaveform.spacing
                )
                .frame(height: LyricLayout.coverSize)
            }
        }
    }

    private func artwork(_ playback: MediaPlaybackState, size: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.15, style: .continuous)
        return ZStack {
            if let image = playback.artworkImage {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipShape(shape)
                    .overlay(shape.stroke(Color.white.opacity(0.1), lineWidth: 0.5))
            } else {
                // No cover anywhere, as with a local file without one. The
                // source app's icon at least says what is playing.
                shape
                    .fill(Color.white.opacity(0.1))
                    .frame(width: size, height: size)
                    .overlay {
                        if let icon = manager.sourceAppIcon {
                            Image(nsImage: icon)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: size * 0.5, height: size * 0.5)
                                .opacity(0.6)
                        } else {
                            Image(systemName: "music.note")
                                .font(.system(size: size * 0.38, weight: .light))
                                .foregroundStyle(.white.opacity(0.3))
                        }
                    }
            }
        }
        .scaleEffect(playback.isPlaying ? 1 : 0.94)
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: playback.isPlaying)
    }

    /// Back, play and forward, centred and well apart. Shuffle and repeat sit
    /// at the far edges when turned on in Settings.
    private func transportRow(_ playback: MediaPlaybackState) -> some View {
        ZStack {
            HStack(spacing: 46) {
                MediaControlButton(systemImage: "backward.fill", size: 20) {
                    manager.previousTrack()
                }
                MediaControlButton(
                    systemImage: playback.isPlaying ? "pause.fill" : "play.fill",
                    size: 27
                ) { manager.togglePlayPause() }
                    .frame(width: 30)
                MediaControlButton(systemImage: "forward.fill", size: 20) {
                    manager.nextTrack()
                }
            }
            if settings.playerShuffleRepeat {
                HStack {
                    MediaControlButton(
                        systemImage: "shuffle",
                        size: 12,
                        active: playback.shuffleMode.isOn,
                        toggle: true
                    ) { manager.toggleShuffle() }
                    Spacer()
                    MediaControlButton(
                        systemImage: playback.repeatMode == .one ? "repeat.1" : "repeat",
                        size: 12,
                        active: playback.repeatMode != .off,
                        toggle: true
                    ) { manager.cycleRepeatMode() }
                }
            }
        }
    }

    /// Lined up with the progress bar above it: the speaker where the elapsed
    /// time sits, AirPlay where the remaining time sits.
    private var volumeRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "speaker.wave.2.fill")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.5))
                .frame(width: 30, alignment: .leading)
            MediaVolumeBar(
                value: manager.sliderVolume,
                onChange: { manager.setSliderVolume($0) }
            )
            AudioOutputPicker()
                .frame(width: 34, alignment: .trailing)
        }
    }

    // MARK: Empty / disabled states

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "music.note")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(.white.opacity(0.3))
            Text("Nothing playing")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8))

            if manager.automationPermissionDenied {
                Button {
                    manager.openAutomationSettings()
                } label: {
                    Label("Allow Automation access", systemImage: "lock.open")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.bordered)
                .tint(.white)
            }
        }
        .padding(16)
    }

    private var disabledState: some View {
        VStack(spacing: 10) {
            Image(systemName: "play.slash")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.white.opacity(0.3))
            Text("Media controls are off")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8))
            Button("Enable") {
                manager.mediaEnabled = true
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .tint(.white.opacity(0.2))
        }
        .padding(16)
    }
}

// MARK: - Volume bar

/// The same capsule as the progress bar, with no knob, as in the island and
/// Control Center. Drag or click anywhere on it to set the level.
private struct MediaVolumeBar: View {
    let value: Double
    let onChange: (Double) -> Void

    @State private var hovering = false
    @State private var dragging = false

    var body: some View {
        GeometryReader { geo in
            let height: CGFloat = (hovering || dragging) ? 8 : 5
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.2))
                Capsule()
                    .fill(Color.white.opacity(0.85))
                    .frame(width: max(height, geo.size.width * min(max(value, 0), 1)))
            }
            .frame(height: height)
            .frame(height: geo.size.height)
            .animation(.easeOut(duration: 0.15), value: height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        dragging = true
                        onChange(min(max(drag.location.x / max(geo.size.width, 1), 0), 1))
                    }
                    .onEnded { _ in dragging = false }
            )
        }
        .frame(height: 14)
        .onHover { hovering = $0 }
    }
}

// MARK: - Lyric line

/// The full player's laid-out height, reported by the card itself.
@MainActor
final class PlayerMeasure: ObservableObject {
    static let shared = PlayerMeasure()
    @Published var contentHeight: CGFloat = 0
}

enum LyricLayout {
    static let coverSize: CGFloat = 86
    static let gap: CGFloat = 12
    static let height: CGFloat = 52

    static func scrollDistance(textHeight: CGFloat, progress: CGFloat, reduceMotion: Bool) -> CGFloat {
        let overflow = max(0, textHeight - height)
        guard overflow > 0 else { return 0 }
        guard reduceMotion else { return overflow * progress }
        // Switch between overlapping pages without continuous motion.
        let steps = ceil(overflow / (height - 18))
        let page = min(steps, floor(progress * (steps + 1)))
        return overflow * page / steps
    }

    // Keep the first and last words still briefly. Follow playback time so
    // pausing, scrubbing and resuming also pause or reposition the lyric.
    static func progress(elapsed: TimeInterval, duration: TimeInterval) -> CGFloat {
        guard duration > 0, duration.isFinite else { return 0 }
        let hold = min(0.45, duration * 0.15)
        return min(1, max(0, (elapsed - hold) / (duration - 2 * hold)))
    }
}

/// Text wraps at the available width but cannot resize the header.
struct LyricViewport: View {
    let text: String
    let progress: CGFloat
    @State private var textHeight: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            Text(verbatim: text)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.85))
                .multilineTextAlignment(.leading)
                .frame(width: geo.size.width, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { textHeight = $0 }
                // Center short blocks on the first layout pass. Overflow keeps its natural height.
                .frame(minHeight: geo.size.height, alignment: .leading)
                .offset(y: -LyricLayout.scrollDistance(textHeight: textHeight, progress: progress,
                                                       reduceMotion: reduceMotion))
        }
        .frame(height: LyricLayout.height)
        .clipped()
    }
}

/// The header centers this whole column beside the artwork. Reserve the
/// lyric area for a synced track, even before its first timestamp.
struct PlayerTrackInfo: View {
    static let titleSize: CGFloat = 15
    static let titleHeight: CGFloat = 19

    /// Distance from the top of the title's frame to the top of its capitals.
    /// The line is centred vertically in its frame, so: half the spare height,
    /// plus the ascender, minus the cap height.
    static let titleCapInset: CGFloat = {
        let font = NSFont.systemFont(ofSize: titleSize, weight: .semibold)
        let line = font.ascender - font.descender
        return (titleHeight - line) / 2 + font.ascender - font.capHeight
    }()

    let playback: MediaPlaybackState
    let lines: [TimedLyricLine]

    var body: some View {
        let detail = subtitle(playback)
        VStack(alignment: .leading, spacing: 1) {
            MediaMarqueeText(
                text: playback.title.isEmpty ? "Unknown title" : playback.title,
                font: .system(size: Self.titleSize, weight: .semibold),
                color: .white,
                height: Self.titleHeight
            )
            if !detail.isEmpty {
                MediaMarqueeText(
                    text: detail,
                    font: .system(size: 13.5),
                    color: .white.opacity(0.5),
                    height: 17
                )
            }
            if !lines.isEmpty {
                LyricLine(playback: playback, lines: lines)
                    .padding(.top, 3)
            }
        }
    }

    /// "Artist — Album", or just one when the other is missing or repeats
    /// the title (a single).
    private func subtitle(_ playback: MediaPlaybackState) -> String {
        if playback.album.isEmpty || playback.album == playback.title { return playback.artist }
        if playback.artist.isEmpty { return playback.album }
        return "\(playback.artist) — \(playback.album)"
    }
}

private struct LyricLine: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let playback: MediaPlaybackState
    let lines: [TimedLyricLine]

    /// Lines show this much before their timestamp. The eye expects the words
    /// a touch ahead of the voice, as in Apple Music, and it covers drawing.
    private static let lead: TimeInterval = 0.2

    var body: some View {
        // Checked 20 times a second, so a line changes within 50 ms of its time.
        TimelineView(.animation(minimumInterval: 0.05, paused: !playback.isPlaying)) { context in
            let elapsed = playback.extrapolatedElapsed(at: context.date) + Self.lead
            let index = lines.lastIndex(where: { $0.time <= elapsed })
            ZStack(alignment: .topLeading) {
                Color.clear
                if let index {
                    let line = lines[index]
                    let end = index + 1 < lines.count ? lines[index + 1].time : playback.duration
                    let duration = end > line.time ? min(end - line.time, 8) : 5
                    LyricViewport(text: line.text, progress: LyricLayout.progress(
                        elapsed: elapsed - line.time, duration: duration))
                        .id(index)
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: index)
        }
        .frame(height: LyricLayout.height)
        .onAppear { MusicManager.shared.lyricsAppeared() }
        .onDisappear { MusicManager.shared.lyricsDisappeared() }
    }
}

// MARK: - Control button

private struct PlaybackButtonStyle: ButtonStyle {
    let hovering: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .opacity(pressed ? 0.72 : 1)
            .scaleEffect(reduceMotion ? 1 : pressed ? 0.92 : hovering ? 1.05 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovering)
            .animation(reduceMotion ? nil : .spring(duration: 0.18, bounce: 0.12), value: pressed)
    }
}

private struct MediaControlButton: View {
    let systemImage: String
    var size: CGFloat = 14
    var active: Bool = false
    /// Shuffle and repeat: dim when off, bright white when on.
    var toggle: Bool = false
    let action: () -> Void

    @State private var hovering = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var skipCount = 0

    private var isSkip: Bool { systemImage == "forward.fill" || systemImage == "backward.fill" }

    var body: some View {
        Button {
            if isSkip && !reduceMotion { skipCount += 1 }
            action()
        } label: {
            Image(systemName: systemImage)
                .modifier(SkipAnimation(enabled: isSkip && !reduceMotion,
                                        backwards: systemImage == "backward.fill", trigger: skipCount))
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(.white.opacity(foregroundOpacity))
                .frame(minWidth: toggle ? 26 : 24, minHeight: toggle ? 22 : 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(PlaybackButtonStyle(hovering: hovering))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: active)
    }

    private var foregroundOpacity: Double {
        if toggle { return active ? 1 : (hovering ? 0.7 : 0.4) }
        return hovering ? 1 : 0.9
    }
}

/// Keep the SF Symbol's layout and accessibility label while the two
/// triangles trade places. The incoming and outgoing triangles stay anchored
/// to the outside edges of the glyph.
private struct SkipAnimation: ViewModifier {
    let enabled: Bool
    let backwards: Bool
    let trigger: Int

    func body(content: Content) -> some View {
        if enabled {
            content.keyframeAnimator(initialValue: CGFloat.zero, trigger: trigger) { image, progress in
                if progress > 0 && progress != 1 {
                    image.hidden().overlay {
                        GeometryReader { geo in
                            let step = geo.size.width / 2
                            let fraction = min(progress, 1)
                            let triangle = Image(systemName: "play.fill").resizable()
                                .frame(width: step, height: geo.size.height)
                            ZStack(alignment: .leading) {
                                triangle.scaleEffect(fraction, anchor: .leading)
                                    .opacity(fraction)
                                triangle.offset(x: step * progress)
                                triangle.scaleEffect(1 - fraction, anchor: .trailing)
                                    .opacity(1 - fraction)
                                    .offset(x: step)
                            }
                            .frame(width: geo.size.width, alignment: .leading)
                            .scaleEffect(x: backwards ? -1 : 1, y: 1)
                        }
                        .accessibilityHidden(true)
                    }
                } else {
                    image
                }
            } keyframes: { _ in
                MoveKeyframe(0)
                CubicKeyframe(1.065, duration: 0.29)
                CubicKeyframe(1, duration: 0.26)
            }
        } else {
            content
        }
    }
}

// MARK: - Marquee text

/// Single-line text that scrolls horizontally (with a dwell pause) only when it
/// overflows its container; fades at the clip edges.
struct MediaMarqueeText: View {
    let text: String
    var font: Font = .system(size: 13, weight: .semibold)
    var color: Color = .white
    var height: CGFloat = 18

    @State private var textWidth: CGFloat = 0
    @State private var began = Date()

    private let gap: CGFloat = 28
    private let speed: CGFloat = 28 // points per second
    private let dwell: TimeInterval = 2

    var body: some View {
        GeometryReader { geo in
            let overflow = textWidth > geo.size.width + 1
            Group {
                if overflow {
                    // Let SwiftUI pace movement with the display only for overflowing labels.
                    TimelineView(.animation) { timeline in
                        let offset = scrollOffset(at: timeline.date)
                        scrollingContent(offset: offset)
                            // Mask the visible width, not the doubled scrolling
                            // text, so the right fade sits at the right edge.
                            .frame(width: geo.size.width, alignment: .leading)
                            .mask(edgeFade(offset: offset, width: geo.size.width))
                    }
                } else {
                    label
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
            .clipped()
        }
        .frame(height: height)
        .background(measurer)
        .onChange(of: text) {
            began = Date()
        }
    }

    private func scrollOffset(at date: Date) -> CGFloat {
        let total = textWidth + gap
        let scrollDuration = Double(total / speed)
        let period = dwell + scrollDuration
        let phase = date.timeIntervalSince(began)
            .truncatingRemainder(dividingBy: period)
        let offset: CGFloat = phase < dwell || phase < 0
            ? 0
            : -CGFloat(phase - dwell) * speed
        return max(offset, -total)
    }

    private func scrollingContent(offset: CGFloat) -> some View {
        HStack(spacing: gap) {
            label
            label
        }
        .offset(x: offset)
        .fixedSize()
    }

    private var label: some View {
        Text(text)
            .font(font)
            .foregroundStyle(color)
            .lineLimit(1)
            .fixedSize()
    }

    /// Fades the trailing edge always; the leading edge only while the text
    /// is scrolled, so the first letter reads cleanly at rest.
    private func edgeFade(offset: CGFloat, width: CGFloat) -> some View {
        // Ease the leading fade in and out across one fade width so it
        // doesn't blink as the second copy settles at the start of the loop.
        let distance = min(-offset, textWidth + gap + offset)
        let fade = min(1, max(0, distance / max(1, width * 0.06)))
        return LinearGradient(
            stops: [
                .init(color: .black.opacity(1 - fade), location: 0),
                .init(color: .black, location: 0.06),
                .init(color: .black, location: 0.92),
                .init(color: .clear, location: 1),
            ],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    private var measurer: some View {
        label
            .hidden()
            .fixedSize()
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: MediaTextWidthPreferenceKey.self,
                        value: proxy.size.width
                    )
                }
            )
            .onPreferenceChange(MediaTextWidthPreferenceKey.self) { width in
                textWidth = width
            }
            .frame(width: 0, height: 0)
            .clipped()
    }
}

private struct MediaTextWidthPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

// MARK: - Seek bar

/// Draggable progress bar with elapsed / remaining labels. Position is
/// extrapolated client-side from (elapsed, timestamp, rate) — no polling.
struct MediaSeekBar: View {
    let playback: MediaPlaybackState
    let tint: Color
    let onSeek: (TimeInterval) -> Void

    @GestureState private var scrub: Double?
    @State private var hovering = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: playback.isPlaying ? 0.5 : 3600)) { timeline in
            let duration = playback.duration.isFinite ? playback.duration : 0
            let isScrubbing = scrub != nil
            let scrubFraction = scrub ?? 0
            let elapsed = playback.extrapolatedElapsed(at: timeline.date)
            let fraction: Double = {
                guard duration > 0 else { return 0 }
                return isScrubbing ? scrubFraction : min(max(elapsed / duration, 0), 1)
            }()
            let shownElapsed = isScrubbing ? scrubFraction * duration : elapsed

            HStack(spacing: 10) {
                Text(MediaPlaybackState.formatTime(shownElapsed))
                    .frame(minWidth: 30, alignment: .leading)
                GeometryReader { geo in
                    let barHeight: CGFloat = (hovering || isScrubbing) ? 8 : 5
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.2))
                        if duration > 0 {
                            Capsule()
                                .fill(tint.opacity(0.85))
                                .frame(width: max(barHeight, geo.size.width * fraction))
                        }
                    }
                    .frame(height: barHeight)
                    .frame(height: geo.size.height) // vertical centering
                    .animation(.easeOut(duration: 0.15), value: barHeight)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .updating($scrub) { value, fraction, _ in
                                guard duration > 0, geo.size.width > 0 else { return }
                                fraction = min(max(value.location.x / geo.size.width, 0), 1)
                            }
                            .onEnded { value in
                                guard duration > 0, geo.size.width > 0 else { return }
                                onSeek(min(max(value.location.x / geo.size.width, 0), 1) * duration)
                            }
                    )
                }
                .frame(height: 14)
                .onHover { hovering = $0 }
                Text(duration > 0 ? "-" + MediaPlaybackState.formatTime(max(duration - shownElapsed, 0)) : "")
                    .frame(minWidth: 34, alignment: .trailing)
            }
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundStyle(.white.opacity(0.5))
        }
    }
}

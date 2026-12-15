import SwiftUI

/// Reusable animated playback waveform. MediaRemote does not provide audio
/// samples, so this is deliberately a visual cue rather than an audio meter.
struct MediaAudioVisualizer: View {
    var isPlaying: Bool
    var tint: Color = .white
    var barCount: Int = 4
    var maxBarHeight: CGFloat = 13
    var barWidth: CGFloat = 2.5
    var spacing: CGFloat = 2.5

    private static let speeds: [Double] = [3.1, 4.3, 2.7, 3.7, 4.9, 2.3]
    private static let phases: [Double] = [0.0, 1.4, 2.6, 0.9, 1.9, 3.1]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: !isPlaying)) { timeline in
            bars(time: isPlaying ? timeline.date.timeIntervalSinceReferenceDate : nil)
        }
        .animation(.easeOut(duration: 0.3), value: isPlaying)
    }

    private func bars(time: TimeInterval?) -> some View {
        WaveformBars(
            heights: (0..<barCount).map { barHeight(index: $0, time: time) },
            maxHeight: maxBarHeight, barWidth: barWidth, spacing: spacing, tint: tint
        )
    }

    private func barHeight(index: Int, time: TimeInterval?) -> CGFloat {
        guard let time else { return max(2.5, maxBarHeight * 0.22) }
        let speed = Self.speeds[index % Self.speeds.count]
        let phase = Self.phases[index % Self.phases.count]
        let wave = (sin(time * speed + phase)
                    + sin(time * speed * 1.7 + phase * 2.3)) / 2
        let normalized = (wave + 1) / 2
        return max(2.5, maxBarHeight * (0.25 + 0.75 * CGFloat(normalized)))
    }
}

/// The waveform's bars everywhere in Ledge: thin and six across, as in the
/// iPhone's Dynamic Island.
enum IslandWaveform {
    static let bars = 6
    /// Whole device pixels at 2x, so every bar renders the same width.
    static let barWidth: CGFloat = 1.5
    static let spacing: CGFloat = 2
}

/// Draws waveform bars on the pixel grid. Laid out by SwiftUI, thin bars
/// land on fractional positions and antialias to different widths, which
/// reads as bars of varying thickness.
/// Bar levels (0...1) to draw instead of the live ones, for still renders
/// that should look mid-song. Nil in the running app.
@MainActor
enum WaveformFreeze {
    static var levels: [CGFloat]?
}

struct WaveformBars: View {
    let heights: [CGFloat]
    let maxHeight: CGFloat
    let barWidth: CGFloat
    let spacing: CGFloat
    let tint: Color
    @Environment(\.displayScale) private var scale

    var body: some View {
        let heights = WaveformFreeze.levels.map { levels in
            self.heights.indices.map { levels[$0 % levels.count] * maxHeight }
        } ?? self.heights
        let count = CGFloat(heights.count)
        let width = count * barWidth + max(0, count - 1) * spacing
        Canvas { context, size in
            let snap = { (value: CGFloat) in (value * scale).rounded() / scale }
            let w = max(1 / scale, snap(barWidth))
            for (index, height) in heights.enumerated() {
                let h = max(w, snap(min(height, size.height)))
                let rect = CGRect(
                    x: snap(CGFloat(index) * (barWidth + spacing)),
                    y: snap((size.height - h) / 2),
                    width: w,
                    height: h
                )
                context.fill(Path(roundedRect: rect, cornerRadius: w / 2), with: .color(tint))
            }
        }
        .frame(width: (width * scale).rounded(.up) / scale, height: maxHeight)
        .modifier(PixelAligned())
    }
}

/// Nudges a view onto the device pixel grid wherever its parent puts it.
struct PixelAligned: ViewModifier {
    @Environment(\.displayScale) private var scale
    @State private var offset = CGSize.zero

    func body(content: Content) -> some View {
        content
            .background(GeometryReader { proxy in
                Color.clear
                    .onAppear { update(proxy.frame(in: .global).origin) }
                    .onChange(of: proxy.frame(in: .global).origin) { _, origin in update(origin) }
            })
            .offset(offset)
    }

    private func update(_ origin: CGPoint) {
        let snap = { (value: CGFloat) in (value * scale).rounded() / scale - value }
        let next = CGSize(width: snap(origin.x), height: snap(origin.y))
        if next != offset { offset = next }
    }
}

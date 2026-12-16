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

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !isPlaying)) { timeline in
            bars(time: isPlaying ? timeline.date.timeIntervalSinceReferenceDate : nil)
        }
        .animation(.easeOut(duration: 0.3), value: isPlaying)
    }

    private func bars(time: TimeInterval?) -> some View {
        WaveformBars(
            heights: (0..<barCount).map { IslandWaveform.animatedHeight(index: $0, time: time, maximum: maxBarHeight) },
            maxHeight: maxBarHeight, barWidth: barWidth, spacing: spacing, tint: tint
        )
    }
}

/// Six capsules spanning 44 Retina pixels. Each fills 60% of its pitch.
enum IslandWaveform {
    static let bars = 6
    static let width: CGFloat = 22
    private static let pitch = width / (CGFloat(bars - 1) + 0.6)
    static let barWidth = pitch * 0.6
    static let spacing = pitch - barWidth

    // Peak heights taper toward the edges, with the strongest response in
    // the low mids. The gain adds a little lift to the measured envelope.
    private static let peaks: [CGFloat] = [0.32, 0.52, 0.80, 0.66, 0.45, 0.36]

    static func animatedHeight(index: Int, time: TimeInterval?, maximum: CGFloat) -> CGFloat {
        guard let time else { return barWidth }
        let phase = Double(index) * 1.3
        let pulse = sin(time * 9.0 + phase) * 0.18 + sin(time * 16.8 - phase) * 0.12
        let swell = sin(time * 3.1) * 0.1
        return height(level: 0.59 + pulse + swell, index: index, maximum: maximum)
    }

    static func height(level: CGFloat, index: Int, maximum: CGFloat) -> CGFloat {
        let response = pow(min(1, max(0, level)), 1.55)
        return max(barWidth, maximum * peaks[index % bars] * response * 1.14)
    }
}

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

    var body: some View {
        let heights = WaveformFreeze.levels.map { levels in
            self.heights.indices.map { levels[$0 % levels.count] * maxHeight }
        } ?? self.heights
        let count = CGFloat(heights.count)
        let width = count * barWidth + max(0, count - 1) * spacing
        Canvas { context, size in
            // Keep fractional heights so both ends move smoothly around a fixed center.
            let w = barWidth
            for (index, height) in heights.enumerated() {
                let h = max(w, min(height, size.height))
                let rect = CGRect(
                    x: CGFloat(index) * (barWidth + spacing),
                    y: (size.height - h) / 2,
                    width: w,
                    height: h
                )
                context.fill(Path(roundedRect: rect, cornerRadius: w / 2), with: .color(tint))
            }
        }
        .frame(width: width, height: maxHeight)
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

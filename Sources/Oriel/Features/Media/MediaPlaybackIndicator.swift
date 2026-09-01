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
        HStack(alignment: .center, spacing: spacing) {
            ForEach(0..<barCount, id: \.self) { index in
                Capsule(style: .continuous)
                    .fill(tint)
                    .frame(width: barWidth, height: barHeight(index: index, time: time))
            }
        }
        .frame(height: maxBarHeight)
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

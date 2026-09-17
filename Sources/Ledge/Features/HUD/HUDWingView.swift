import SwiftUI

/// Left wing: SF Symbol for the current HUD type (speaker / sun / mute variants).
struct HUDWingLeftView: View {
    @ObservedObject private var peek = SneakPeekCoordinator.shared
    @ObservedObject private var volumeManager = HUDVolumeManager.shared

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbolName)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 20, alignment: .center)
                .contentTransition(.symbolEffect(.replace))
            Text(label)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Spacer(minLength: 0)
        }
        .padding(.leading, 12)
        .animation(.easeOut(duration: 0.15), value: symbolName)
    }

    private var showsMutedState: Bool {
        volumeManager.isMuted && peek.type != .brightness
    }

    private var symbolName: String {
        switch peek.type {
        case .brightness:
            return peek.value < 0.35 ? "sun.min.fill" : "sun.max.fill"
        case .volume, .mute:
            if showsMutedState { return "speaker.slash.fill" }
            return volumeSymbol(for: peek.value)
        }
    }

    private var label: String {
        switch peek.type {
        case .brightness: return "Brightness"
        case .volume: return showsMutedState ? "Muted" : "Volume"
        case .mute: return showsMutedState ? "Muted" : "Volume"
        }
    }

    private func volumeSymbol(for value: Float) -> String {
        switch value {
        case ..<0.01: return "speaker.fill"
        case ..<0.34: return "speaker.wave.1.fill"
        case ..<0.67: return "speaker.wave.2.fill"
        default: return "speaker.wave.3.fill"
        }
    }
}

/// Right wing: draggable progress capsule. Dragging writes the new value back
/// through `HUDVolumeManager` / `HUDBrightnessManager`.
struct HUDWingRightView: View {
    @ObservedObject private var peek = SneakPeekCoordinator.shared
    @ObservedObject private var volumeManager = HUDVolumeManager.shared

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            ZStack(alignment: .leading) {
                // A dark track under a solid white fill reads on dark glass,
                // light glass and the black notch alike; semantic colours
                // came out as a washed-out grey on glass.
                ZStack {
                    Capsule().fill(Color.black.opacity(0.35))
                    Capsule().fill(Color.white.opacity(0.14))
                }
                Capsule()
                    .fill(Color.white.opacity(isDimmed ? 0.45 : 1))
                    .frame(width: width * CGFloat(min(max(peek.value, 0), 1)))
            }
            .frame(height: barHeight)
            .frame(maxHeight: .infinity, alignment: .center)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        peek.beginInteraction()
                        let fraction = Float(min(max(drag.location.x / width, 0), 1))
                        apply(fraction)
                    }
                    .onEnded { _ in
                        peek.endInteraction()
                    }
            )
            .animation(.interactiveSpring(response: 0.25, dampingFraction: 0.9), value: peek.value)
        }
        .padding(.leading, 6)
        .padding(.trailing, 14)
    }

    private var barHeight: CGFloat {
        peek.isInteracting ? 7 : 5
    }

    private var isDimmed: Bool {
        volumeManager.isMuted && peek.type != .brightness
    }

    private func apply(_ fraction: Float) {
        switch peek.type {
        case .volume, .mute:
            if volumeManager.isMuted, fraction > 0 {
                volumeManager.setMuted(false, source: .internalControl)
            }
            volumeManager.setVolume(fraction, source: .internalControl)
        case .brightness:
            HUDBrightnessManager.shared.setBrightness(fraction)
        }
        peek.updateValue(fraction)
    }
}

import SwiftUI

// MARK: - Battery glyph

/// Hand-drawn battery outline with proportional fill, terminal nub and charging bolt.
struct BatteryGlyph: View {
    var level: Double // 0...1
    var charging: Bool
    var tint: Color

    private let bodyWidth: CGFloat = 25
    private let bodyHeight: CGFloat = 12.5

    var body: some View {
        HStack(spacing: 1.5) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.4), lineWidth: 1)
                RoundedRectangle(cornerRadius: 1.8, style: .continuous)
                    .fill(tint)
                    .frame(width: fillWidth)
                    .padding(2.5)
                if charging {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.7), radius: 1)
                        .frame(width: bodyWidth, height: bodyHeight)
                }
            }
            .frame(width: bodyWidth, height: bodyHeight)
            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(Color.white.opacity(0.4))
                .frame(width: 2, height: 5)
        }
        .animation(.easeInOut(duration: 0.35), value: level)
        .animation(.easeInOut(duration: 0.35), value: charging)
        .accessibilityLabel("Battery \(Int((level * 100).rounded())) percent\(charging ? ", charging" : "")")
    }

    private var fillWidth: CGFloat {
        let inner = bodyWidth - 5
        return max(2.5, inner * CGFloat(min(1, max(0, level))))
    }
}


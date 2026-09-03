import SwiftUI

/// Visual equivalent of SwiftUI's plain button style with one important
/// interaction guarantee: the label's complete layout rectangle is clickable,
/// not only its non-transparent text or symbol pixels.
struct LedgePlainButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
    }
}

extension ButtonStyle where Self == LedgePlainButtonStyle {
    static var ledgePlain: LedgePlainButtonStyle { LedgePlainButtonStyle() }
}

import SwiftUI

/// The closed notch, as a Dynamic Island.
///
/// Its width comes from `IslandCoordinator`: nothing when idle, compact wings
/// for an ongoing activity, and wide wings while an alert takes over. Content
/// only ever appears in the wings beside the hardware cutout, never behind it.
struct ClosedNotchView: View {
    @EnvironmentObject var vm: NotchViewModel
    @ObservedObject private var island = IslandCoordinator.shared

    /// The iPhone island bounces as it grows and settles as it shrinks (islandcn's appear and alert collapse).
    static let morph = Animation.spring(response: 0.36, dampingFraction: 0.62)
    static let retract = Animation.spring(response: 0.4, dampingFraction: 0.84)

    /// Kept while the wings retract to nothing, so the content is covered by
    /// the closing shape instead of vanishing before it.
    @State private var lastVisible: IslandPresentation = .idle

    var body: some View {
        let presentation = island.presentation
        let shown = presentation == .idle ? lastVisible : presentation
        HStack(spacing: 0) {
            // Each side is anchored against the cutout: as the width grows the
            // content is uncovered from behind the notch and travels outward.
            wing(shown, .leading)
                .frame(width: vm.wingWidth, alignment: .trailing)
                .clipped()
            Color.clear
                .frame(width: vm.geometry.notchSize.width, height: vm.geometry.notchSize.height)
            wing(shown, .trailing)
                .frame(width: vm.wingWidth, alignment: .leading)
                .clipped()
        }
        // lastVisible still reads live artwork during retraction.
        .opacity(shown == .compact(.nowPlaying) && island.hidesCompactMusic ? 0 : 1)
        .frame(height: vm.geometry.notchSize.height)
        .onAppear {
            if presentation != .idle { lastVisible = presentation }
            vm.wingWidth = presentation.wingWidth
        }
        .onChange(of: presentation) { _, next in
            if next != .idle { lastVisible = next }
            // Never while opening: this view is torn down as the notch expands,
            // and collapsing the wings first reads as "disappears, then opens".
            guard vm.state == .closed else { return }
            withAnimation(next.wingWidth >= vm.wingWidth ? Self.morph : Self.retract) {
                vm.wingWidth = next.wingWidth
            }
        }
    }

    private func wing(_ presentation: IslandPresentation, _ side: IslandWing.Side) -> some View {
        IslandWing(presentation: presentation, side: side, height: vm.geometry.notchSize.height)
            .id("\(presentation.key)-\(side)")
            .transition(.opacity.animation(.easeOut(duration: 0.18)))
    }
}

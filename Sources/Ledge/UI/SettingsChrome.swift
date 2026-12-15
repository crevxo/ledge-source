import SwiftUI

/// The settings window's pages, shown in the sidebar.
enum SettingsPane: String, CaseIterable, Identifiable {
    case general
    case activities
    case media

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .activities: return "Live Activities"
        case .media: return "Media"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .activities: return "bolt.fill"
        case .media: return "play.fill"
        }
    }
}

// MARK: - Glass

extension View {
    /// Liquid Glass on macOS 26, a material on earlier systems.
    @ViewBuilder
    func ledgeGlass<S: Shape>(in shape: S, tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            // Same smoke tint as the notch's glass pills unless told otherwise.
            let glass = Glass.regular.tint(tint ?? .black.opacity(0.3))
            self.glassEffect(interactive ? glass.interactive() : glass, in: shape)
        } else {
            self.background(.regularMaterial, in: shape)
        }
    }

    /// Glass buttons throughout a view tree on macOS 26.
    @ViewBuilder
    func ledgeGlassButtons() -> some View {
        if #available(macOS 26.0, *) {
            self.buttonStyle(.glass)
        } else {
            self.buttonStyle(.bordered)
        }
    }
}

// MARK: - Page chrome

/// A settings page: a grouped form on the notch's own black. The sidebar
/// already names the page, so there's no header.
struct SettingsPage<Content: View>: View {
    let pane: SettingsPane
    @ViewBuilder var content: Content

    var body: some View {
        Form {
            content
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(Color.black.ignoresSafeArea())
        .ledgeGlassButtons()
    }
}

// MARK: - Tab bar

/// The page switcher, drawn like the notch: a black shape hanging from the top
/// edge with rounded lower corners, holding the pages as pills. The selected
/// page sits in a glass pill, like the notch's alerts.
struct SettingsTabBar: View {
    @Binding var selection: SettingsPane
    @Namespace private var pill
    @State private var hovered: SettingsPane?

    var body: some View {
        HStack(spacing: 4) {
            ForEach(SettingsPane.allCases) { pane in
                let isSelected = selection == pane
                let isHovered = hovered == pane
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { selection = pane }
                } label: {
                    Label(pane.title, systemImage: pane.symbol)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(isSelected ? 1 : isHovered ? 0.85 : 0.5))
                    .padding(.horizontal, 14)
                    .frame(height: 30)
                    .background {
                        if isSelected {
                            Capsule(style: .continuous)
                                .fill(Color.white.opacity(0.001))
                                .ledgeGlass(in: Capsule(style: .continuous), interactive: true)
                                .matchedGeometryEffect(id: "pill", in: pill)
                        } else if isHovered {
                            // A faint preview of the pill, so the tab reads as clickable.
                            Capsule(style: .continuous)
                                .fill(Color.white.opacity(0.07))
                                .overlay(Capsule(style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.06), lineWidth: 0.5))
                                .transition(.opacity)
                        }
                    }
                    .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(TabPressStyle())
                .onHover { inside in
                    withAnimation(.easeOut(duration: 0.15)) {
                        if inside { hovered = pane } else if hovered == pane { hovered = nil }
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .background(
            UnevenRoundedRectangle(bottomLeadingRadius: 20, bottomTrailingRadius: 20, style: .continuous)
                .fill(Color.black)
                .overlay(
                    UnevenRoundedRectangle(bottomLeadingRadius: 20, bottomTrailingRadius: 20, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.75)
                )
                .shadow(color: .white.opacity(0.04), radius: 8, y: 2)
        )
        // Hang from the very top of the window, under the transparent title bar.
        .ignoresSafeArea(edges: .top)
        .frame(maxWidth: .infinity)
        .padding(.bottom, 4)
    }
}

/// Tabs dip slightly while pressed, like the notch's own controls.
private struct TabPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.spring(response: 0.2, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

// MARK: - Reset to default

/// The small arrow at the end of a settings row that puts it back to its
/// default. Invisible, but still taking its space, while the row is at its
/// default, so rows don't shift as it comes and goes.
struct ResetToDefaultButton: View {
    let isDefault: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.counterclockwise")
                .font(.system(size: 10, weight: .semibold))
        }
        .help("Reset to default")
        .controlSize(.small)
        .opacity(isDefault ? 0 : 1)
        .disabled(isDefault)
        .accessibilityHidden(isDefault)
    }
}

extension View {
    /// Adds a reset-to-default arrow at the end of the row, and a "Reset to
    /// Default" item to its right-click menu.
    func resettable(isDefault: Bool, reset: @escaping () -> Void) -> some View {
        HStack(spacing: 10) {
            self
            ResetToDefaultButton(isDefault: isDefault, action: reset)
        }
        .contextMenu {
            Button("Reset to Default", action: reset).disabled(isDefault)
        }
    }

    func resettable<Value: Equatable>(_ value: Binding<Value>, to defaultValue: Value) -> some View {
        resettable(isDefault: value.wrappedValue == defaultValue) {
            value.wrappedValue = defaultValue
        }
    }
}

extension View {
    /// For sliders: a value within a hair of its default counts as default,
    /// since dragging back rarely lands exactly on it.
    func resettable(_ value: Binding<Double>, to defaultValue: Double, tolerance: Double = 0.005) -> some View {
        resettable(isDefault: abs(value.wrappedValue - defaultValue) <= tolerance) {
            value.wrappedValue = defaultValue
        }
    }
}

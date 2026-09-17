import SwiftUI

/// Settings pane for the system-HUD replacement. Add as a tab/section in the
/// settings window.
struct HUDSettingsView: View {
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var interceptor = MediaKeyInterceptor.shared
    @ObservedObject private var brightnessManager = HUDBrightnessManager.shared
    @AppStorage(SneakPeekCoordinator.showOnExternalChangeKey) private var showOnExternalChange = true

    /// Rows only, so the Live Activities list can host them in its section.
    @ViewBuilder var rows: some View {
        Toggle("Volume and brightness", isOn: replaceSystemHUDBinding)
        if settings.replaceSystemHUD {
            Toggle("Also when changed outside Ledge", isOn: $showOnExternalChange)
                .padding(.leading, 16)
            if !interceptor.axStatus {
                accessibilityStatusRow
            } else if interceptor.tapCreationFailed {
                statusRow(symbol: "exclamationmark.triangle.fill", color: .orange,
                          text: "Couldn't take over the media keys. Toggle this off and on, or relaunch Ledge.")
            }
            if !brightnessManager.isAvailable {
                statusRow(symbol: "sun.max.trianglebadge.exclamationmark", color: .secondary,
                          text: "Brightness can't be controlled on this Mac; its keys go to macOS.")
            }
        }
    }

    var body: some View {
        Form { Section { rows } }
            .formStyle(.grouped)
            .onAppear { interceptor.refreshPermissionStatus() }
    }

    // MARK: - Bindings

    private var replaceSystemHUDBinding: Binding<Bool> {
        Binding(
            get: { settings.replaceSystemHUD },
            set: { enabled in
                settings.replaceSystemHUD = enabled
                if enabled && !interceptor.axStatus {
                    interceptor.requestPermission()
                } else {
                    interceptor.refreshPermissionStatus()
                }
            }
        )
    }

    // MARK: - Rows

    @ViewBuilder
    private var accessibilityStatusRow: some View {
        if interceptor.axStatus {
            EmptyView()
        } else {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text("Needs Accessibility access")
                    .font(.system(size: 12))
                Spacer()
                Button("Grant…") {
                    interceptor.requestPermission()
                    openAccessibilitySettings()
                }
            }
        }
    }

    private func statusRow(symbol: String, color: Color, text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(color)
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Spacer()
        }
    }

    private func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }
}

import SwiftUI

/// Volume and brightness rows for the Live Activities section. A real view,
/// so it observes its own state; a Form flattens it into separate rows.
struct HUDSettingsView: View {
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var interceptor = MediaKeyInterceptor.shared

    var body: some View {
        Toggle("Volume and brightness", isOn: replaceSystemHUDBinding)
            .resettable(replaceSystemHUDBinding, to: false)
        if settings.replaceSystemHUD {
            Toggle("Also when changed outside Ledge", isOn: $settings.showHUDOnExternalChange)
                .resettable($settings.showHUDOnExternalChange, to: true)
                .padding(.leading, 16)
            if !interceptor.axStatus {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text("Needs Accessibility access")
                        .font(.system(size: 12))
                    Spacer()
                    Button("Grant…") { interceptor.requestPermission() }
                    Button("Open Settings") { openAccessibilitySettings() }
                }
            } else if interceptor.tapCreationFailed {
                statusRow(symbol: "exclamationmark.triangle.fill", color: .orange,
                          text: "Media keys unavailable. Relaunch Ledge.")
            }
        }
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

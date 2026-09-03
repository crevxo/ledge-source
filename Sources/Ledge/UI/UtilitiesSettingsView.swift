import SwiftUI

struct UtilitiesSettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @ObservedObject private var clipboard = ClipboardStore.shared
    @ObservedObject private var weather = WeatherManager.shared
    @ObservedObject private var stats = SystemStatsManager.shared
    @AppStorage("clipboard.maxItems") private var maxClipboardItems = 100
    @AppStorage("clipboard.sensitiveGuard") private var sensitiveClipboardGuard = true
    @AppStorage("weather.celsius") private var weatherCelsius = false

    /// Exposed separately so a combined pane can host these sections
    /// inside its own Form. Nested Forms render badly.
    @ViewBuilder var sections: some View {
        Section("Clipboard") {
            Toggle("Local clipboard history", isOn: $settings.clipboardHistoryEnabled)
            Toggle("Skip sensitive and transient clipboard data", isOn: $sensitiveClipboardGuard)
                .disabled(!settings.clipboardHistoryEnabled)
            Stepper("Keep \(maxClipboardItems) unpinned items", value: $maxClipboardItems, in: 20...500, step: 20)
                .disabled(!settings.clipboardHistoryEnabled)
            Button("Clear Unpinned History") { clipboard.clearUnpinned() }
                .disabled(clipboard.entries.isEmpty)
        }
        Section("Weather") {
            Toggle("Weather", isOn: $settings.weatherEnabled)
            Toggle("Use Celsius", isOn: $weatherCelsius).disabled(!settings.weatherEnabled)
            if settings.weatherEnabled {
                HStack {
                    Text(weather.status).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Refresh") { weather.refresh() }
                }
            }
        }
        Section("System stats") {
            Toggle("CPU, memory, and network widget", isOn: $settings.systemStatsEnabled)
            Text("Off by default. When enabled, it samples every two seconds only while the Stats pane is visible.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    var body: some View {
        Form { sections }
            .formStyle(.grouped)
    }
}

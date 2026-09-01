import SwiftUI

struct UtilitiesSettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @ObservedObject private var clipboard = ClipboardStore.shared
    @ObservedObject private var weather = WeatherManager.shared
    @ObservedObject private var stats = SystemStatsManager.shared
    @AppStorage("clipboard.maxItems") private var maxClipboardItems = 100
    @AppStorage("clipboard.sensitiveGuard") private var sensitiveClipboardGuard = true
    @AppStorage("weather.celsius") private var weatherCelsius = false

    var body: some View {
        Form {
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
            Section("Lock screen") {
                Toggle("Read-only lock-screen companion", isOn: $settings.lockScreenCompanionEnabled)
                Text("Shows current media, a running timer, cached weather, and battery status. It does not expose notes or clipboard history.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

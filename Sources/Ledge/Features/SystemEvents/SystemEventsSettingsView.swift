import SwiftUI

/// Settings pane for battery + Bluetooth live activities.
/// The integrator adds this as a tab/section of the settings window.
@MainActor
struct SystemEventsSettingsView: View {
    // "batteryLiveActivity" is the shared master toggle also exposed by
    // SettingsStore / LiveActivitySettingsView — same UserDefaults key on purpose.
    @AppStorage("batteryLiveActivity") private var batteryLiveActivity = true
    @AppStorage("systemEvents.lowBatteryAlerts") private var lowBatteryAlerts = true
    // On by default. macOS asks for Bluetooth access the first time it starts.
    @AppStorage("systemEvents.bluetoothLiveActivity") private var bluetoothLiveActivity = true

    @ObservedObject private var bluetooth = BluetoothMonitor.shared

    /// Rows only, so the Live Activities list can host them in its section.
    @ViewBuilder var rows: some View {
        Toggle("Charging and battery", isOn: $batteryLiveActivity)
        if batteryLiveActivity {
            Toggle("Low battery at 20% and 10%", isOn: $lowBatteryAlerts)
                .padding(.leading, 16)
        }
        Toggle("Bluetooth and AirPods", isOn: $bluetoothLiveActivity)
        if bluetoothLiveActivity, bluetooth.permissionDenied {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                Text("Bluetooth access is off for Ledge").font(.system(size: 12))
                Spacer()
                Button("Open Settings…") { BluetoothMonitor.openBluetoothPrivacySettings() }
            }
        }
    }

    var body: some View {
        Form { Section { rows } }
            .formStyle(.grouped)
        .onAppear {
            // Picks up a permission change made while the pane was closed.
            bluetooth.retryAfterPermissionChange()
    }
    }
}

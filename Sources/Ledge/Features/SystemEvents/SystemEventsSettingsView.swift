import SwiftUI

/// Battery and Bluetooth rows for the Live Activities section. A real view,
/// so it observes its own state; a Form flattens it into separate rows.
@MainActor
struct SystemEventsSettingsView: View {
    @ObservedObject private var settings = SettingsStore.shared
    @ObservedObject private var bluetooth = BluetoothMonitor.shared

    var body: some View {
        Toggle("Charging and battery", isOn: $settings.batteryLiveActivity)
        if settings.batteryLiveActivity {
            Toggle("Low battery at 20% and 10%", isOn: $settings.lowBatteryAlerts)
                .padding(.leading, 16)
        }
        Toggle("Bluetooth and AirPods", isOn: $settings.bluetoothLiveActivity)
        if settings.bluetoothLiveActivity, bluetooth.permissionDenied {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
                Text("Bluetooth access is off for Ledge").font(.system(size: 12))
                Spacer()
                Button("Open Settings…") { BluetoothMonitor.openBluetoothPrivacySettings() }
            }
        }
    }
}

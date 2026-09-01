import SwiftUI

/// Shelf preferences — add as a section/tab in the settings window.
struct ShelfSettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @AppStorage(ShelfSettingsKeys.autoOpenOnDrag) private var autoOpenOnDrag = true
    @AppStorage(ShelfSettingsKeys.autoRemoveAfterDrag) private var autoRemoveAfterDrag = false
    @AppStorage(ShelfSettingsKeys.clearOnQuit) private var clearOnQuit = false

    var body: some View {
        Form {
            Section {
                Toggle("Open shelf when dragging files toward the notch", isOn: $autoOpenOnDrag)
                Toggle("Remove items after dragging them out", isOn: $autoRemoveAfterDrag)
                Toggle("Clear shelf when quitting", isOn: $clearOnQuit)
                Toggle("Copy new screenshots to the shelf", isOn: $settings.watchScreenshots)
                Toggle("Copy new downloads to the shelf", isOn: $settings.watchDownloads)
            } header: {
                Text("Shelf")
            } footer: {
                Text("Items stay on the shelf across restarts unless cleared. Folder automations are off by default and use file-system events, not polling. New files are copied; originals stay put. Hold Option while dropping to move the source after the copy is verified.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

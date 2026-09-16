import AppKit
import SwiftUI

struct SettingsRootView: View {
    @EnvironmentObject var settings: SettingsStore

    /// Four panes. Everything left in Ledge is either the player or something
    /// that surfaces around the notch.
    enum Pane: String, CaseIterable, Identifiable {
        case general = "General"
        case appearance = "Appearance"
        case media = "Media"
        case activities = "Live Activities"

        var id: String { rawValue }

        var systemImage: String {
            switch self {
            case .general: return "gear"
            case .appearance: return "paintbrush"
            case .media: return "play.circle"
            case .activities: return "bolt.badge.clock"
            }
        }
    }

    @State private var pane: Pane = .general

    var body: some View {
        HSplitView {
            List(Pane.allCases, selection: $pane) { item in
                Label(item.rawValue, systemImage: item.systemImage)
                    .tag(item)
            }
            .listStyle(.sidebar)
            .frame(width: 196)

            paneContent
                .frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 640, height: 520)
    }

    @ViewBuilder
    private var paneContent: some View {
        switch pane {
        case .general: GeneralSettingsView()
        case .appearance: AppearanceSettingsView()
        case .media: MediaSettingsView()
        case .activities: ActivitiesSettingsView()
        }
    }
}

struct GeneralSettingsView: View {
    @EnvironmentObject var settings: SettingsStore
    @ObservedObject private var updates = UpdateManager.shared
    @State private var launchAtLogin = false

    var body: some View {
        Form {
            Section("Behavior") {
                Toggle("Open on hover", isOn: $settings.openOnHover)
                if settings.openOnHover {
                    HStack {
                        Text("Hover delay")
                        Slider(value: $settings.hoverDelay, in: 0...1)
                        Text(String(format: "%.2fs", settings.hoverDelay))
                            .monospacedDigit()
                            .frame(width: 44, alignment: .trailing)
                    }
                }
                HStack {
                    Text("Close delay")
                    Slider(value: $settings.closeDelay, in: 0...1)
                    Text(String(format: "%.2fs", settings.closeDelay))
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }
                Toggle("Haptic feedback", isOn: $settings.hapticFeedback)
            }
            Section("Gestures") {
                Toggle("Allow gestures", isOn: $settings.allowGestures)
                Toggle("Swipe vertically to open or close", isOn: $settings.openCloseGestures)
                    .disabled(!settings.allowGestures)
                Toggle("Swipe horizontally to change tracks", isOn: $settings.mediaGestures)
                    .disabled(!settings.allowGestures)
            }
            Section("Displays") {
                Toggle("Show on all displays", isOn: $settings.showOnAllDisplays)
                Toggle("Simulate notch on external displays", isOn: $settings.fakeNotchOnExternalDisplays)
                Toggle("Use compact notch on external displays", isOn: $settings.externalDisplayMinimalMode)
                    .disabled(!settings.fakeNotchOnExternalDisplays)
            }
            Section("System") {
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, newValue in
                        settings.launchAtLogin = newValue
                    }
                LabeledContent("Toggle shortcut", value: "⌥⌘N")
                Button(role: .destructive) {
                    NSApp.terminate(nil)
                } label: {
                    Label("Quit Ledge", systemImage: "power")
                }
            }
            Section("Updates") {
                LabeledContent("Installed", value: "\(updates.installedVersion) (\(updates.installedBuild))")
                LabeledContent("Release feed", value: updates.repositoryName)
                Text(updates.statusText)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(updates.isBusy ? "Checking…" : "Check for Updates") {
                        Task { await updates.checkForUpdates() }
                    }
                    .disabled(updates.isBusy)
                    if let release = updates.availableRelease {
                        Button("View \(release.version)") { updates.openReleasePage() }
                        if updates.canInstall {
                            Button("Install \(release.version)") {
                                Task { await updates.installAvailableUpdate() }
                            }
                            .disabled(updates.isBusy)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { launchAtLogin = settings.launchAtLogin }
    }
}

struct AppearanceSettingsView: View {
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        Form {
            Section("Background") {
                Picker("Style", selection: $settings.backgroundStyle) {
                    Text("Pure black").tag("black")
                    Text("Gradient").tag("gradient")
                    Text("Tinted by artwork").tag("artwork")
                }
                if settings.backgroundStyle == "gradient" {
                    ColorPicker("Gradient top", selection: colorBinding($settings.gradientStartHex), supportsOpacity: false)
                    ColorPicker("Gradient bottom", selection: colorBinding($settings.gradientEndHex), supportsOpacity: false)
                }
            }
            Section("Accent") {
                ColorPicker("Accent color", selection: colorBinding($settings.accentHex), supportsOpacity: false)
                Toggle("Border glow", isOn: $settings.showBorderGlow)
            }
            Section("Notch fit") {
                Text("macOS does not report the cutout's real size, so Ledge derives it. Nudge these if the closed notch does not sit flush on your Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Text("Height")
                    Slider(value: $settings.notchHeightOffset, in: -6...6, step: 0.5)
                    Text(String(format: "%+.1f pt", settings.notchHeightOffset))
                        .monospacedDigit()
                        .frame(width: 58, alignment: .trailing)
                }
                HStack {
                    Text("Width")
                    Slider(value: $settings.notchWidthOffset, in: -20...20, step: 1)
                    Text(String(format: "%+.0f pt", settings.notchWidthOffset))
                        .monospacedDigit()
                        .frame(width: 58, alignment: .trailing)
                }
            }
            Section("Open panel size") {
                HStack {
                    Text("Width")
                    Slider(value: $settings.openWidth, in: 480...1200, step: 10)
                    Text("\(Int(settings.openWidth)) pt").monospacedDigit()
                        .frame(width: 52, alignment: .trailing)
                }
                HStack {
                    Text("Height")
                    Slider(value: $settings.openHeight, in: 300...800, step: 10)
                    Text("\(Int(settings.openHeight)) pt").monospacedDigit()
                        .frame(width: 52, alignment: .trailing)
                }
                HStack {
                    Text("Corner radius")
                    Slider(value: $settings.openCornerRadius, in: 10...40)
                    Text("\(Int(settings.openCornerRadius))").monospacedDigit()
                        .frame(width: 52, alignment: .trailing)
                }
            }
        }
        .formStyle(.grouped)
    }

}

/// Live activities, plus the two system surfaces that also appear in the notch.
struct ActivitiesSettingsView: View {
    var body: some View {
        Form {
            LiveActivitySettingsView().sections
            HUDSettingsView().sections
            SystemEventsSettingsView().sections
        }
        .formStyle(.grouped)
    }
}

struct LiveActivitySettingsView: View {
    @EnvironmentObject var settings: SettingsStore

    @ViewBuilder var sections: some View {
        Section("Now playing") {
            // One picker instead of two toggles where the second was disabled
            // by the first. "Wings" and "pill" were never both possible.
            Picker("While a track plays", selection: nowPlayingStyle) {
                Text("Wings around the notch").tag(NowPlayingStyle.wings)
                Text("Pill below the notch").tag(NowPlayingStyle.pill)
                Text("Nothing").tag(NowPlayingStyle.none)
            }
            .disabled(!settings.liveActivitiesEnabled)
            Toggle("Announce track changes", isOn: $settings.mediaLiveActivity)
                .disabled(!settings.liveActivitiesEnabled)
        }

        Section("Other activity") {
            Toggle("Show activity banners", isOn: $settings.liveActivitiesEnabled)
            Toggle("Battery & charging", isOn: $settings.batteryLiveActivity)
                .disabled(!settings.liveActivitiesEnabled)
            Text("Banners appear below the notch briefly and never occupy menu-bar space.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    enum NowPlayingStyle: Hashable { case wings, pill, none }

    /// Collapses `wrapAroundNotch` and `persistentMediaActivity`, which were
    /// mutually exclusive in practice, into one choice.
    private var nowPlayingStyle: Binding<NowPlayingStyle> {
        Binding(
            get: {
                if settings.wrapAroundNotch { return .wings }
                return settings.persistentMediaActivity ? .pill : .none
            },
            set: { style in
                settings.wrapAroundNotch = style == .wings
                settings.persistentMediaActivity = style == .pill
            }
        )
    }

    var body: some View {
        Form { sections }
            .formStyle(.grouped)
    }
}

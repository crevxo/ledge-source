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
    @State private var launchAtLoginError: String?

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
                Toggle("Launch at login", isOn: Binding(
                    get: { launchAtLogin },
                    set: { enabled in
                        do {
                            try settings.setLaunchAtLogin(enabled)
                            launchAtLogin = settings.launchAtLogin
                            launchAtLoginError = launchAtLogin == enabled
                                ? nil : "macOS did not confirm the change."
                        } catch {
                            launchAtLogin = settings.launchAtLogin
                            launchAtLoginError = error.localizedDescription
                        }
                    }
                ))
                if let launchAtLoginError {
                    Text(launchAtLoginError).font(.caption).foregroundStyle(.orange)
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
    @EnvironmentObject private var settings: SettingsStore
    @AppStorage("island.alertStyle") private var selectedAlertStyle: SettingsStore.AlertStyle = .pill

    var body: some View {
        Form {
            LiveActivitySettingsView(
                selectedAlertStyle: selectedAlertStyle,
                onSelectAlertStyle: { style in
                    settings.alertStyle = style
                    selectedAlertStyle = style
                }
            ).sections
            HUDSettingsView().sections
            SystemEventsSettingsView().sections
        }
        .formStyle(.grouped)
    }
}

struct LiveActivitySettingsView: View {
    // `sections` is also embedded directly by ActivitiesSettingsView. An
    // EnvironmentObject is not injected into that intermediate value before
    // its getter runs, which crashes when this pane is selected.
    @ObservedObject private var settings = SettingsStore.shared
    let selectedAlertStyle: SettingsStore.AlertStyle
    let onSelectAlertStyle: (SettingsStore.AlertStyle) -> Void

    @ViewBuilder var sections: some View {
        Section {
            Toggle("Live activities", isOn: $settings.liveActivitiesEnabled)
        } footer: {
            Text("The notch works like the Dynamic Island. Ongoing activities sit in wings beside the cutout, and if two run at once the second becomes a small circle next to it — click the circle to swap them. Hover the island to expand whichever activity it is showing.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        Section {
            HStack(spacing: 14) {
                ForEach(SettingsStore.AlertStyle.allCases) { style in
                    AlertStylePreview(style: style, isSelected: selectedAlertStyle == style)
                        .onTapGesture { onSelectAlertStyle(style) }
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("Alerts")
        } footer: {
            Text("Song changes, charging, Bluetooth, volume and brightness, Caps Lock and finished downloads appear this way.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .disabled(!settings.liveActivitiesEnabled)

        Section("Now playing") {
            Toggle("Show music in the island", isOn: $settings.wrapAroundNotch)
            Toggle("Announce track changes", isOn: $settings.mediaLiveActivity)
        }
        .disabled(!settings.liveActivitiesEnabled)

        Section {
            Toggle("Microphone and camera", isOn: $settings.captureActivity)
            Toggle("Downloads and AirDrop", isOn: $settings.transferActivity)
            Toggle("Caps Lock", isOn: $settings.capsLockAlerts)
        } header: {
            Text("Activity")
        } footer: {
            Text("Microphone and camera show which app is recording and for how long. Downloads covers Safari, AirDrop and Finder copies into Downloads; apps that do not report progress, such as Chrome, are not shown.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .disabled(!settings.liveActivitiesEnabled)
    }

    var body: some View {
        Form { sections }
            .formStyle(.grouped)
    }
}

/// A small picture of each alert style, over a wallpaper-like gradient so the
/// glass reads as glass. Clicking one selects it.
private struct AlertStylePreview: View {
    let style: SettingsStore.AlertStyle
    let isSelected: Bool

    var body: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .top) {
                LinearGradient(colors: [Color(red: 0.95, green: 0.62, blue: 0.45), Color(red: 0.42, green: 0.36, blue: 0.78)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Rectangle().fill(.black).frame(height: 14)
                switch style {
                case .pill:
                    VStack(spacing: 5) {
                        UnevenRoundedRectangle(bottomLeadingRadius: 6, bottomTrailingRadius: 6)
                            .fill(.black)
                            .frame(width: 58, height: 17)
                        HStack(spacing: 4) {
                            Image(systemName: "battery.100").font(.system(size: 8, weight: .semibold))
                            Text("Charging")
                        }
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 9)
                        .frame(height: 19)
                        .notchPillSurface()
                    }
                case .notch:
                    HStack(spacing: 0) {
                        Text("Charging").foregroundStyle(.green)
                        Spacer(minLength: 0)
                        Text("80%").foregroundStyle(.white)
                    }
                    .font(.system(size: 8.5, weight: .semibold))
                    .padding(.horizontal, 10)
                    .frame(width: 148, height: 17)
                    .background(UnevenRoundedRectangle(bottomLeadingRadius: 7, bottomTrailingRadius: 7).fill(.black))
                }
            }
            .frame(width: 178, height: 74)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: isSelected ? 2.5 : 1)
            )
            .environment(\.colorScheme, .dark)
            Label(style == .pill ? "Glass pill" : "In the notch",
                  systemImage: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 12))
                .foregroundStyle(isSelected ? .primary : .secondary)
        }
        .contentShape(Rectangle())
    }
}

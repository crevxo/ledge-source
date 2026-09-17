import AppKit
import SwiftUI

struct SettingsRootView: View {
    @EnvironmentObject var settings: SettingsStore
    /// Reopens on the tab last used.
    @AppStorage("settings.tab") private var tab = "general"

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettingsView()
                .tabItem { Label("General", systemImage: "gear") }
                .tag("general")
            ActivitiesSettingsView()
                .tabItem { Label("Live Activities", systemImage: "bolt.badge.clock") }
                .tag("activities")
            MediaSettingsView()
                .tabItem { Label("Media", systemImage: "play.circle") }
                .tag("media")
        }
        .frame(width: 620, height: 640)
    }
}

struct GeneralSettingsView: View {
    @EnvironmentObject var settings: SettingsStore
    @ObservedObject private var updates = UpdateManager.shared
    @State private var launchAtLogin = false
    @State private var launchAtLoginError: String?

    var body: some View {
        Form {
            Section("Notch") {
                Toggle("Open on hover", isOn: $settings.openOnHover)
                if settings.openOnHover {
                    slider("Hover delay", $settings.hoverDelay)
                }
                slider("Close delay", $settings.closeDelay)
                Toggle("Swipe to open or close", isOn: gesture($settings.openCloseGestures))
                Toggle("Swipe to change tracks", isOn: gesture($settings.mediaGestures))
                Toggle("Haptic feedback", isOn: $settings.hapticFeedback)
                LabeledContent("Shortcut", value: "⌥⌘N")
            }

            Section("Look") {
                Picker("Background", selection: $settings.backgroundStyle) {
                    Text("Black").tag("black")
                    Text("Gradient").tag("gradient")
                    Text("Artwork tint").tag("artwork")
                }
                if settings.backgroundStyle == "gradient" {
                    ColorPicker("Gradient top", selection: colorBinding($settings.gradientStartHex), supportsOpacity: false)
                    ColorPicker("Gradient bottom", selection: colorBinding($settings.gradientEndHex), supportsOpacity: false)
                }
                ColorPicker("Accent color", selection: colorBinding($settings.accentHex), supportsOpacity: false)
                Toggle("Border glow", isOn: $settings.showBorderGlow)
                HStack {
                    Text("Corner radius")
                    Slider(value: $settings.openCornerRadius, in: 10...40)
                }
            }

            Section {
                HStack {
                    Text("Height")
                    Slider(value: $settings.notchHeightOffset, in: -6...6, step: 0.5)
                    Text(String(format: "%+.1f", settings.notchHeightOffset))
                        .monospacedDigit()
                        .frame(width: 34, alignment: .trailing)
                }
                HStack {
                    Text("Width")
                    Slider(value: $settings.notchWidthOffset, in: -20...20, step: 1)
                    Text(String(format: "%+.0f", settings.notchWidthOffset))
                        .monospacedDigit()
                        .frame(width: 34, alignment: .trailing)
                }
            } header: {
                Text("Notch fit")
            } footer: {
                Text("Only if the closed notch doesn't sit flush. Drag the open notch's bottom edge to resize it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Displays") {
                Toggle("Show on all displays", isOn: $settings.showOnAllDisplays)
                Toggle("Simulate a notch on external displays", isOn: $settings.fakeNotchOnExternalDisplays)
                if settings.fakeNotchOnExternalDisplays {
                    Toggle("Compact on external displays", isOn: $settings.externalDisplayMinimalMode)
                }
            }

            Section("Ledge") {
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
                LabeledContent("Version \(updates.installedVersion)") {
                    HStack {
                        if let release = updates.availableRelease {
                            Button("View \(release.version)") { updates.openReleasePage() }
                            if updates.canInstall {
                                Button("Install") { Task { await updates.installAvailableUpdate() } }
                                    .disabled(updates.isBusy)
                            }
                        }
                        Button(updates.isBusy ? "Checking…" : "Check for Updates") {
                            Task { await updates.checkForUpdates() }
                        }
                        .disabled(updates.isBusy)
                    }
                }
                if !updates.statusText.isEmpty {
                    Text(updates.statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { launchAtLogin = settings.launchAtLogin }
    }

    private func slider(_ title: String, _ value: Binding<Double>) -> some View {
        HStack {
            Text(title)
            Slider(value: value, in: 0...1)
            Text(String(format: "%.2fs", value.wrappedValue))
                .monospacedDigit()
                .frame(width: 44, alignment: .trailing)
        }
    }

    /// The old "Allow gestures" master switch is gone; turning either swipe on
    /// re-enables it so a previously disabled master cannot silently win.
    private func gesture(_ binding: Binding<Bool>) -> Binding<Bool> {
        Binding(
            get: { settings.allowGestures && binding.wrappedValue },
            set: { enabled in
                binding.wrappedValue = enabled
                if enabled { settings.allowGestures = true }
            }
        )
    }
}

/// Every live activity and alert on one page.
struct ActivitiesSettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @AppStorage("island.alertStyle") private var selectedAlertStyle: SettingsStore.AlertStyle = .pill

    var body: some View {
        Form {
            Section {
                Toggle("Live activities", isOn: $settings.liveActivitiesEnabled)
            }

            Section("Alert style") {
                HStack(spacing: 14) {
                    ForEach(SettingsStore.AlertStyle.allCases) { style in
                        AlertStylePreview(style: style, isSelected: selectedAlertStyle == style)
                            .onTapGesture {
                                settings.alertStyle = style
                                selectedAlertStyle = style
                            }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .disabled(!settings.liveActivitiesEnabled)

            Section("Music") {
                Toggle("Show music in the notch", isOn: $settings.wrapAroundNotch)
                Toggle("Announce song changes", isOn: $settings.mediaLiveActivity)
            }
            .disabled(!settings.liveActivitiesEnabled)

            Section {
                Toggle("Microphone and camera", isOn: $settings.captureActivity)
                Toggle("Downloads and AirDrop", isOn: $settings.transferActivity)
            } header: {
                Text("Activities")
            } footer: {
                Text("Shows which app is recording and for how long, and files arriving from Safari, Finder or AirDrop. Chrome doesn't report download progress.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .disabled(!settings.liveActivitiesEnabled)

            Section("Alerts") {
                SystemEventsSettingsView().rows
                Toggle("Caps Lock", isOn: $settings.capsLockAlerts)
                HUDSettingsView().rows
            }
            .disabled(!settings.liveActivitiesEnabled)
        }
        .formStyle(.grouped)
        .onAppear {
            MediaKeyInterceptor.shared.refreshPermissionStatus()
            BluetoothMonitor.shared.retryAfterPermissionChange()
        }
    }
}

/// A picture of each alert style, over a wallpaper-like gradient so the glass
/// reads as glass. Clicking one selects it.
private struct AlertStylePreview: View {
    let style: SettingsStore.AlertStyle
    let isSelected: Bool

    var body: some View {
        VStack(spacing: 8) {
            ZStack(alignment: .top) {
                LinearGradient(colors: [Color(red: 0.95, green: 0.62, blue: 0.45), Color(red: 0.42, green: 0.36, blue: 0.78)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                // Menu bar.
                Rectangle().fill(.black).frame(height: 20)
                switch style {
                case .pill:
                    VStack(spacing: 9) {
                        UnevenRoundedRectangle(bottomLeadingRadius: 8, bottomTrailingRadius: 8)
                            .fill(.black)
                            .frame(width: 64, height: 24)
                        HStack(spacing: 6) {
                            Image(systemName: "battery.100").font(.system(size: 11, weight: .semibold))
                            Text("Charging")
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 13)
                        .frame(height: 28)
                        .notchPillSurface()
                    }
                case .notch:
                    HStack(spacing: 0) {
                        Text("Charging").foregroundStyle(.green)
                        Spacer(minLength: 0)
                        Text("80%").foregroundStyle(.white)
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 14)
                    .frame(width: 168, height: 24)
                    .background(UnevenRoundedRectangle(bottomLeadingRadius: 9, bottomTrailingRadius: 9).fill(.black))
                }
            }
            .frame(width: 190, height: 112)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: isSelected ? 2.5 : 1)
            )
            .environment(\.colorScheme, .dark)
            Label(style == .pill ? "Glass pill" : "In the notch",
                  systemImage: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 12.5))
                .foregroundStyle(isSelected ? .primary : .secondary)
        }
        .contentShape(Rectangle())
    }
}

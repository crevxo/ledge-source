import AppKit
import SwiftUI

struct SettingsRootView: View {
    @EnvironmentObject var settings: SettingsStore
    /// Reopens on the page last used.
    @AppStorage("settings.tab") private var tab = SettingsPane.general.rawValue

    private var pane: SettingsPane { SettingsPane(rawValue: tab) ?? .general }

    var body: some View {
        VStack(spacing: 0) {
            SettingsTabBar(selection: Binding(
                get: { pane },
                set: { tab = $0.rawValue }
            ))
            Group {
                switch pane {
                case .general: GeneralSettingsView()
                case .activities: ActivitiesSettingsView()
                case .media: MediaSettingsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.black.ignoresSafeArea())
        .frame(width: 620, height: 640)
        // The notch's language: always dark and black. No accent here: the
        // notch itself only shows it with border glow on.
        .preferredColorScheme(.dark)
    }
}

struct GeneralSettingsView: View {
    @EnvironmentObject var settings: SettingsStore
    @ObservedObject private var updates = UpdateManager.shared
    @State private var launchAtLogin = false
    @State private var launchAtLoginError: String?

    var body: some View {
        SettingsPage(pane: .general) {
            Section("Notch") {
                Toggle("Open on hover", isOn: $settings.openOnHover)
                    .resettable($settings.openOnHover, to: true)
                if settings.openOnHover {
                    slider("Hover delay", $settings.hoverDelay)
                        .resettable($settings.hoverDelay, to: 0.1)
                }
                slider("Close delay", $settings.closeDelay)
                    .resettable($settings.closeDelay, to: 0.1)
                Toggle("Swipe to open or close", isOn: $settings.openCloseGestures)
                    .resettable($settings.openCloseGestures, to: true)
                Toggle("Swipe to change tracks", isOn: $settings.mediaGestures)
                    .resettable($settings.mediaGestures, to: true)
                Picker("Reveal menu icons", selection: $settings.menuBarReveal) {
                    Text("Off").tag(MenuBarRevealMode.off)
                    Text("Smart Reveal").tag(MenuBarRevealMode.smart)
                    Text("Hold Option").tag(MenuBarRevealMode.option)
                }
                .resettable($settings.menuBarReveal, to: .off)
                if settings.menuBarReveal != .off {
                    Text(settings.menuBarReveal == .smart
                         ? "Move along the menu bar to reveal covered icons. Hold Option to reveal either side manually."
                         : "Hold Option over either side of the notch to reach menu icons behind Ledge.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if settings.menuBarReveal == .smart {
                    AccessibilityHint(feature: "Checking for covered icons")
                }
                LabeledContent("Shortcut", value: "⌥⌘N")
            }

            Section("Look") {
                Picker("Background", selection: $settings.backgroundStyle) {
                    Text("Black").tag("black")
                    Text("Gradient").tag("gradient")
                    Text("Artwork tint").tag("artwork")
                }
                .resettable($settings.backgroundStyle, to: "black")
                if settings.backgroundStyle == "artwork" {
                    Picker("Artwork fill", selection: $settings.artworkFill) {
                        Text("Gradient").tag("gradient")
                        Text("Solid").tag("solid")
                    }
                    .resettable($settings.artworkFill, to: "gradient")
                }
                if settings.backgroundStyle == "gradient" {
                    ColorPicker("Gradient top", selection: colorBinding($settings.gradientStartHex), supportsOpacity: false)
                        .resettable($settings.gradientStartHex, to: "#101018")
                    ColorPicker("Gradient bottom", selection: colorBinding($settings.gradientEndHex), supportsOpacity: false)
                        .resettable($settings.gradientEndHex, to: "#000000")
                }
                Toggle("Border glow", isOn: $settings.showBorderGlow)
                    .resettable($settings.showBorderGlow, to: false)
                if settings.showBorderGlow {
                    ColorPicker("Glow color", selection: colorBinding($settings.accentHex), supportsOpacity: false)
                        .resettable($settings.accentHex, to: "#6474F0")
                        .padding(.leading, 16)
                }
                numberSlider("Corner radius", $settings.openCornerRadius, range: 10...40,
                             step: 1, defaultValue: 32, format: "%.0f")
                numberSlider("Player width", $settings.openWidth, range: 340...1000,
                             step: 10, defaultValue: 360, format: "%.0f")
                numberSlider("Player height", $settings.openHeight, range: 180...450,
                             step: 10, defaultValue: 200, format: "%.0f")
            }

            Section("Displays") {
                Toggle("Show on all displays", isOn: $settings.showOnAllDisplays)
                    .resettable($settings.showOnAllDisplays, to: true)
                Toggle("Simulate a notch on external displays", isOn: $settings.fakeNotchOnExternalDisplays)
                    .resettable($settings.fakeNotchOnExternalDisplays, to: false)
                    .disabled(!settings.showOnAllDisplays)
                if settings.showOnAllDisplays && settings.fakeNotchOnExternalDisplays {
                    Toggle("Compact on external displays", isOn: $settings.externalDisplayMinimalMode)
                        .resettable($settings.externalDisplayMinimalMode, to: true)
                }
                numberSlider("Notch height", $settings.notchHeightOffset, range: -6...6,
                             step: 0.5, defaultValue: 0, format: "%+.1f")
                numberSlider("Notch width", $settings.notchWidthOffset, range: -20...20,
                             step: 1, defaultValue: 0, format: "%+.0f")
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
        .onAppear { launchAtLogin = settings.launchAtLogin }
    }

    /// A smooth slider that snaps to `step`, shows its value, and offers a
    /// reset once moved off its default. Passing `step` to Slider itself draws
    /// a tick per step, which turned these rows into a dense comb.
    private func numberSlider(_ title: String, _ value: Binding<Double>,
                              range: ClosedRange<Double>, step: Double,
                              defaultValue: Double, format: String) -> some View {
        let snapped = Binding(
            get: { value.wrappedValue },
            set: { value.wrappedValue = ($0 / step).rounded() * step }
        )
        // Exact, not within half a step: older builds saved free values (a
        // corner radius of 23.6), which should still offer a reset.
        let isDefault = abs(value.wrappedValue - defaultValue) < 0.001
        return LabeledContent(title) {
            HStack(spacing: 10) {
                Slider(value: snapped, in: range)
                    .frame(width: 200)
                Text(abs(value.wrappedValue) < 0.001 ? "0" : String(format: format, value.wrappedValue))
                    .monospacedDigit()
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 40, alignment: .trailing)
                ResetToDefaultButton(isDefault: isDefault) { value.wrappedValue = defaultValue }
                    .help("Reset to \(String(format: format, defaultValue))")
            }
        }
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

}

private struct AccessibilityHint: View {
    let feature: String
    @ObservedObject private var interceptor = MediaKeyInterceptor.shared

    var body: some View {
        Group {
            if !interceptor.axStatus {
                HStack {
                    Text("\(feature) needs Accessibility access.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Grant Access…") { interceptor.requestPermission() }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            interceptor.refreshPermissionStatus()
        }
    }
}

/// Every live activity and alert on one page.
struct ActivitiesSettingsView: View {
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        SettingsPage(pane: .activities) {
            Section {
                Toggle("Live activities", isOn: $settings.liveActivitiesEnabled)
                    .resettable($settings.liveActivitiesEnabled, to: true)
            }

            Section("Alert style") {
                HStack(spacing: 14) {
                    ForEach(SettingsStore.AlertStyle.allCases) { style in
                        AlertStylePreview(style: style, isSelected: settings.alertStyle == style)
                            .onTapGesture { settings.alertStyle = style }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .resettable(isDefault: settings.alertStyle == .pill) { settings.alertStyle = .pill }
            }
            .disabled(!settings.liveActivitiesEnabled)

            Section("Activities shown") {
                Toggle("Music in the notch", isOn: $settings.wrapAroundNotch)
                    .resettable($settings.wrapAroundNotch, to: true)
                Toggle("Song changes", isOn: $settings.mediaLiveActivity)
                    .resettable($settings.mediaLiveActivity, to: false)
                Toggle("Downloads and AirDrop", isOn: $settings.transferActivity)
                    .resettable($settings.transferActivity, to: true)
                Text("Shows transfers into Downloads when the sending app reports progress.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("AirDrop requests and calls", isOn: $settings.requestActivity)
                    .resettable($settings.requestActivity, to: false)
                if settings.requestActivity {
                    AccessibilityHint(feature: "Showing requests in the notch")
                }
            }
            .disabled(!settings.liveActivitiesEnabled)

            Section("Alerts") {
                SystemEventsSettingsView()
                Toggle(isOn: $settings.airPodsControlAlerts) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("AirPods call mode alerts")
                        Text("If your AirPods seem stuck in call mode, pressing the stem can mute the mic instead of pausing music. Ledge shows a tip to help you get pause working again.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .resettable($settings.airPodsControlAlerts, to: true)
                Toggle("Caps Lock", isOn: $settings.capsLockAlerts)
                    .resettable($settings.capsLockAlerts, to: false)
                HUDSettingsView()
            }
            .disabled(!settings.liveActivitiesEnabled)
        }
        .onAppear {
            MediaKeyInterceptor.shared.refreshPermissionStatus()
            BluetoothMonitor.shared.retryAfterPermissionChange()
        }
    }
}

/// A picture of each alert style. Clicking one selects it.
private struct AlertStylePreview: View {
    let style: SettingsStore.AlertStyle
    let isSelected: Bool

    var body: some View {
        VStack(spacing: 8) {
            ZStack(alignment: .top) {
                // A plain grey desktop, light enough for the glass to read.
                LinearGradient(colors: [Color(white: 0.42), Color(white: 0.26)],
                               startPoint: .top, endPoint: .bottom)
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
                    .strokeBorder(isSelected ? Color.white : Color.white.opacity(0.15), lineWidth: isSelected ? 2 : 1)
            )
            .environment(\.colorScheme, .dark)
            Text(style == .pill ? "Glass pill" : "In the notch")
                .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? .primary : .secondary)
        }
        .contentShape(Rectangle())
    }
}

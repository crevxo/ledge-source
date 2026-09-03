import AppKit
import SwiftUI

struct SettingsRootView: View {
    @EnvironmentObject var settings: SettingsStore

    /// One flat, grouped list. Every screen is one click from here; three of
    /// these used to sit behind a second row of segmented tabs inside another
    /// pane, which is what made anything specific hard to find.
    /// Eight panes, grouped. Six of the previous fifteen held one or two
    /// controls each, so reaching a single toggle meant scanning a long list —
    /// those are now sections inside the pane they belong to.
    enum Pane: String, CaseIterable, Identifiable {
        case general = "General"
        case appearance = "Appearance"
        case layout = "Layout"

        case media = "Media"
        case calendar = "Calendar"
        case activities = "Activities"

        case tools = "Tools"
        case shelf = "Shelf"

        var id: String { rawValue }

        enum Group: String, CaseIterable, Identifiable {
            case notch = "Notch"
            case content = "Content"
            case features = "Features"
            var id: String { rawValue }
        }

        var group: Group {
            switch self {
            case .general, .appearance, .layout: return .notch
            case .media, .calendar, .activities: return .content
            case .tools, .shelf: return .features
            }
        }

        static func panes(in group: Group) -> [Pane] {
            allCases.filter { $0.group == group }
        }

        var systemImage: String {
            switch self {
            case .general: return "gear"
            case .appearance: return "paintbrush"
            case .layout: return "square.grid.2x2"
            case .media: return "play.circle"
            case .calendar: return "calendar"
            case .activities: return "bolt.badge.clock"
            case .tools: return "wrench.and.screwdriver"
            case .shelf: return "tray.full"
            }
        }
    }

    @State private var pane: Pane = .general

    var body: some View {
        HSplitView {
            List(selection: $pane) {
                ForEach(Pane.Group.allCases) { group in
                    Section(group.rawValue) {
                        ForEach(Pane.panes(in: group)) { item in
                            Label(item.rawValue, systemImage: item.systemImage)
                                .tag(item)
                        }
                    }
                }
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
        case .layout: LayoutSettingsView()
        case .media: MediaSettingsView()
        case .calendar: CalendarSettingsView()
        case .activities: ActivitiesSettingsView()
        case .tools: ToolsSettingsView()
        case .shelf: ShelfSettingsView()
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
                LabeledContent("Command palette", value: "⌃⌥K")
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
            Section("Custom GIF") {
                Toggle("Show in the open panel", isOn: $settings.customGIFEnabled)
                    .disabled(settings.customGIFPath.isEmpty)
                HStack {
                    Text(settings.customGIFPath.isEmpty
                         ? "No GIF selected"
                         : URL(fileURLWithPath: settings.customGIFPath).lastPathComponent)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Button("Choose…") { chooseGIF() }
                    if !settings.customGIFPath.isEmpty {
                        Button("Clear") {
                            settings.customGIFEnabled = false
                            settings.customGIFPath = ""
                        }
                    }
                }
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

    private func chooseGIF() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.gif]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        settings.customGIFPath = url.path
        settings.customGIFEnabled = true
    }
}

struct LayoutSettingsView: View {
    @EnvironmentObject var settings: SettingsStore

    private func tabBinding(_ tab: NotchTab) -> Binding<Bool> {
        Binding(
            get: {
                settings.visibleTabsCSV
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .contains(tab.rawValue)
            },
            set: { visible in
                var names = settings.visibleTabsCSV
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                if visible {
                    if !names.contains(tab.rawValue) { names.append(tab.rawValue) }
                } else {
                    names.removeAll { $0 == tab.rawValue }
                }
                settings.visibleTabsCSV = names.joined(separator: ",")
            }
        )
    }

    private var orderedTools: [OpenNotchView.ToolPane] {
        let saved = settings.visibleToolsCSV.split(separator: ",").compactMap {
            OpenNotchView.ToolPane(rawValue: $0.trimmingCharacters(in: .whitespaces))
        }
        return saved + OpenNotchView.ToolPane.allCases.filter { !saved.contains($0) }
    }

    private func toolBinding(_ pane: OpenNotchView.ToolPane) -> Binding<Bool> {
        Binding(
            get: { settings.visibleToolsCSV.split(separator: ",").contains { $0.trimmingCharacters(in: .whitespaces) == pane.rawValue } },
            set: { visible in
                var panes = settings.visibleToolsCSV.split(separator: ",").compactMap {
                    OpenNotchView.ToolPane(rawValue: $0.trimmingCharacters(in: .whitespaces))
                }
                if visible, !panes.contains(pane) { panes.append(pane) }
                if !visible, panes.count > 1 { panes.removeAll { $0 == pane } }
                settings.visibleToolsCSV = panes.map(\.rawValue).joined(separator: ",")
            }
        )
    }

    private func moveTool(_ pane: OpenNotchView.ToolPane, by offset: Int) {
        var panes = settings.visibleToolsCSV.split(separator: ",").compactMap {
            OpenNotchView.ToolPane(rawValue: $0.trimmingCharacters(in: .whitespaces))
        }
        guard let index = panes.firstIndex(of: pane) else { return }
        let destination = index + offset
        guard panes.indices.contains(destination) else { return }
        panes.swapAt(index, destination)
        settings.visibleToolsCSV = panes.map(\.rawValue).joined(separator: ",")
    }

    var body: some View {
        Form {
            Section("Tabs") {
                ForEach(NotchTab.allCases) { tab in
                    Toggle(tab.rawValue, isOn: tabBinding(tab))
                        .disabled(tab == .home)
                }
                Picker("Default tab", selection: $settings.defaultTabRaw) {
                    ForEach(NotchTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab.rawValue)
                    }
                }
            }
            Section("Home tab") {
                Toggle("Show the media player", isOn: $settings.homeShowsMedia)
                Picker("Side panel", selection: $settings.homeSidePanel) {
                    ForEach(OpenNotchView.HomePanel.allCases) { panel in
                        Text(panel.rawValue).tag(panel.rawValue)
                    }
                }
                if let warning = homeSideWarning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else {
                    Text(settings.homeShowsMedia
                         ? "The side panel sits beside the player. It hides itself automatically when the nook is too narrow for both."
                         : "With the player off, the side panel fills the whole Home tab.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Section("Tools") {
                ForEach(orderedTools) { pane in
                    HStack {
                        Toggle(pane.rawValue, isOn: toolBinding(pane))
                        Spacer()
                        Button { moveTool(pane, by: -1) } label: {
                            Image(systemName: "chevron.up")
                        }
                        .buttonStyle(.borderless)
                        Button { moveTool(pane, by: 1) } label: {
                            Image(systemName: "chevron.down")
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    /// Warn instead of letting the panel silently vanish at the current width.
    private var homeSideWarning: String? {
        guard settings.homeShowsMedia,
              let panel = OpenNotchView.HomePanel(rawValue: settings.homeSidePanel),
              panel != .none else { return nil }
        let required = panel.minimumNookWidth
        guard max(480, settings.openWidth) < required else { return nil }
        return "\(panel.rawValue) needs a nook at least \(Int(required)) pt wide to sit beside the player. Widen it under Look & Layout, or turn the player off."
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

/// Every tool's settings on one page. Each was previously its own sidebar entry
/// holding one or two controls.
struct ToolsSettingsView: View {
    var body: some View {
        Form {
            TimersSettingsView().sections
            NotesSettingsView().sections
            TodosSettingsView().sections
            ShortcutsSettingsView().sections
            MirrorSettingsView().sections
            UtilitiesSettingsView().sections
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
            Toggle("Running countdown", isOn: $settings.timerLiveActivity)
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

import SwiftUI
import Combine
import ServiceManagement

/// Central user settings, persisted via UserDefaults.
/// Feature modules should keep feature-specific keys here grouped under a MARK,
/// or use their own @AppStorage keys in their own views.
@MainActor
final class SettingsStore: ObservableObject {
    static let shared = SettingsStore()

    private init() {
        let defaults = UserDefaults.standard
        migrateHomeLayout(defaults)
        let marker = "migration.addedV11Tools"
        guard !defaults.bool(forKey: marker) else { return }
        var names = defaults.string(forKey: "layout.visibleTools")?
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            ?? visibleToolsCSV.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        for name in ["Clipboard", "Reminders", "Keep Awake", "Weather", "Stats"] where !names.contains(name) {
            names.append(name)
        }
        visibleToolsCSV = names.joined(separator: ",")
        defaults.set(true, forKey: marker)
    }

    /// Carries the retired three-way Home picker into the panel model. This
    /// gets its own marker: anyone already running 1.1.3 has the tools marker
    /// set and would otherwise never be migrated.
    private func migrateHomeLayout(_ defaults: UserDefaults) {
        let marker = "migration.homePanelV1"
        guard !defaults.bool(forKey: marker) else { return }
        switch defaults.string(forKey: "layout.homeLayout") {
        case "mediaOnly":
            homeShowsMedia = true
            homeSidePanel = "None"
        case "calendarOnly":
            homeShowsMedia = false
            homeSidePanel = "Calendar"
        default:
            break
        }
        defaults.set(true, forKey: marker)
    }

    // MARK: General
    @AppStorage("openOnHover") var openOnHover = true { willSet { objectWillChange.send() } }
    @AppStorage("hoverDelay") var hoverDelay = 0.1 { willSet { objectWillChange.send() } }
    /// Grace period after the pointer leaves the open notch before it closes.
    @AppStorage("closeDelay") var closeDelay = 0.1 { willSet { objectWillChange.send() } }
    @AppStorage("showOnAllDisplays") var showOnAllDisplays = true { willSet { objectWillChange.send() } }
    @AppStorage("fakeNotchOnExternalDisplays") var fakeNotchOnExternalDisplays = true { willSet { objectWillChange.send() } }
    @AppStorage("hapticFeedback") var hapticFeedback = true { willSet { objectWillChange.send() } }
    @AppStorage("gestures.enabled") var allowGestures = true { willSet { objectWillChange.send() } }
    @AppStorage("gestures.openClose") var openCloseGestures = true { willSet { objectWillChange.send() } }
    @AppStorage("gestures.media") var mediaGestures = true { willSet { objectWillChange.send() } }
    @AppStorage("externalDisplays.minimalMode") var externalDisplayMinimalMode = true { willSet { objectWillChange.send() } }
    /// Manual correction for the closed notch's fit against the hardware
    /// cutout. macOS exposes no API for the cutout's real size, so the derived
    /// value is a good heuristic rather than a measurement — these let any Mac
    /// be dialled in.
    @AppStorage("notchFit.heightOffset") var notchHeightOffset = 0.0 { willSet { objectWillChange.send() } }
    @AppStorage("notchFit.widthOffset") var notchWidthOffset = 0.0 { willSet { objectWillChange.send() } }

    // MARK: Optional features
    // Expensive observers remain disabled until the user explicitly enables them.
    @AppStorage("clipboard.enabled") var clipboardHistoryEnabled = false { willSet { objectWillChange.send() } }
    @AppStorage("shelf.watchScreenshots") var watchScreenshots = false { willSet { objectWillChange.send() } }
    @AppStorage("shelf.watchDownloads") var watchDownloads = false { willSet { objectWillChange.send() } }
    @AppStorage("weather.enabled") var weatherEnabled = false { willSet { objectWillChange.send() } }
    @AppStorage("systemStats.enabled") var systemStatsEnabled = false { willSet { objectWillChange.send() } }
    @AppStorage("lockScreen.enabled") var lockScreenCompanionEnabled = false { willSet { objectWillChange.send() } }

    // MARK: Appearance
    @AppStorage("openCornerRadius") var openCornerRadius = 24.0 { willSet { objectWillChange.send() } }
    @AppStorage("showBorderGlow") var showBorderGlow = false { willSet { objectWillChange.send() } }
    /// "black" | "gradient" | "artwork"
    @AppStorage("appearance.backgroundStyle") var backgroundStyle = "black" { willSet { objectWillChange.send() } }
    @AppStorage("appearance.gradientStartHex") var gradientStartHex = "#101018" { willSet { objectWillChange.send() } }
    @AppStorage("appearance.gradientEndHex") var gradientEndHex = "#000000" { willSet { objectWillChange.send() } }
    @AppStorage("appearance.accentHex") var accentHex = "#FF8A3D" { willSet { objectWillChange.send() } }
    @AppStorage("appearance.openWidth") var openWidth = 640.0 { willSet { objectWillChange.send() } }
    @AppStorage("appearance.openHeight") var openHeight = 400.0 { willSet { objectWillChange.send() } }

    // MARK: Layout
    /// Comma-separated raw values of visible tabs (Home is always shown).
    @AppStorage("layout.visibleTabs") var visibleTabsCSV = "Home,Shelf,Tools" { willSet { objectWillChange.send() } }
    @AppStorage("layout.visibleTools") var visibleToolsCSV = "Timers,Notes,To-dos,Shortcuts,Mirror,Clipboard,Reminders,Keep Awake,Weather,Stats" { willSet { objectWillChange.send() } }
    @AppStorage("layout.defaultTab") var defaultTabRaw = "Home" { willSet { objectWillChange.send() } }
    /// Home is a media card plus one optional side panel. `homeSidePanel`
    /// holds an `OpenNotchView.HomePanel` raw value ("None", "Calendar", or a
    /// Tools pane name). Replaces the old fixed three-way `layout.homeLayout`.
    @AppStorage("layout.homeShowsMedia") var homeShowsMedia = true { willSet { objectWillChange.send() } }
    @AppStorage("layout.homeSidePanel") var homeSidePanel = "Calendar" { willSet { objectWillChange.send() } }
    /// Width of Home's side column, set by dragging its divider. Clamped at use
    /// against the chosen panel's minimum and the space the media card needs.
    @AppStorage("layout.homeSideWidth") var homeSideWidth = 232.0 { willSet { objectWillChange.send() } }

    var accentColor: Color { Color(hex: accentHex) }

    // MARK: Live activities
    @AppStorage("liveActivities.enabled") var liveActivitiesEnabled = true { willSet { objectWillChange.send() } }
    @AppStorage("mediaLiveActivity") var mediaLiveActivity = true { willSet { objectWillChange.send() } }
    /// Keep now playing on screen for as long as a track is playing, rather
    /// than only flashing it when the track changes.
    @AppStorage("liveActivities.persistentMedia") var persistentMediaActivity = true { willSet { objectWillChange.send() } }
    /// Dynamic Island style: artwork and waveform flank the cutout itself
    /// instead of sitting in a pill below it.
    @AppStorage("liveActivities.wrapAroundNotch") var wrapAroundNotch = true { willSet { objectWillChange.send() } }
    /// Drive the wing's waveform from real system audio. Off by default: the
    /// wing is up for as long as music plays, so this holds a Core Audio
    /// process tap open the whole time and keeps the macOS audio-capture
    /// indicator lit. The animated waveform costs nothing.
    @AppStorage("liveActivities.wingLiveLevels") var wingLiveAudioLevels = false { willSet { objectWillChange.send() } }
    @AppStorage("batteryLiveActivity") var batteryLiveActivity = true { willSet { objectWillChange.send() } }
    @AppStorage("timerLiveActivity") var timerLiveActivity = true { willSet { objectWillChange.send() } }

    // MARK: Custom image
    @AppStorage("appearance.customGIFEnabled") var customGIFEnabled = false { willSet { objectWillChange.send() } }
    @AppStorage("appearance.customGIFPath") var customGIFPath = "" { willSet { objectWillChange.send() } }

    // MARK: HUD replacement
    @AppStorage("replaceSystemHUD") var replaceSystemHUD = false { willSet { objectWillChange.send() } }

    // MARK: Launch at login
    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            do {
                if newValue {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
            } catch {
                NSLog("Lunette: launch-at-login toggle failed: \(error)")
            }
        }
    }
}

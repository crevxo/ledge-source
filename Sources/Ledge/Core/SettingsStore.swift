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
        // "Allow gestures" is no longer shown. Fold a disabled master into the
        // two swipe settings once, so turning one on can't revive the other.
        if !allowGestures {
            openCloseGestures = false
            mediaGestures = false
            allowGestures = true
        }
    }

    // MARK: General
    @AppStorage("notch.menuBarReveal") var menuBarReveal: MenuBarRevealMode = .off {
        willSet { objectWillChange.send() }
    }
    @AppStorage("openOnHover") var openOnHover = true { willSet { objectWillChange.send() } }
    @AppStorage("hoverDelay") var hoverDelay = 0.1 { willSet { objectWillChange.send() } }
    /// Grace period after the pointer leaves the open notch before it closes.
    @AppStorage("closeDelay") var closeDelay = 0.1 { willSet { objectWillChange.send() } }
    @AppStorage("showOnAllDisplays") var showOnAllDisplays = true { willSet { objectWillChange.send() } }
    @AppStorage("fakeNotchOnExternalDisplays") var fakeNotchOnExternalDisplays = false { willSet { objectWillChange.send() } }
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

    // MARK: Appearance
    @AppStorage("openCornerRadius") var openCornerRadius = 32.0 { willSet { objectWillChange.send() } }
    @AppStorage("showBorderGlow") var showBorderGlow = false { willSet { objectWillChange.send() } }
    /// "black" | "gradient" | "artwork"
    @AppStorage("appearance.backgroundStyle") var backgroundStyle = "black" { willSet { objectWillChange.send() } }
    /// How the artwork colour fills the open notch: "gradient" (black at the top) or "solid".
    @AppStorage("appearance.artworkFill") var artworkFill = "gradient" { willSet { objectWillChange.send() } }
    @AppStorage("appearance.gradientStartHex") var gradientStartHex = "#101018" { willSet { objectWillChange.send() } }
    @AppStorage("appearance.gradientEndHex") var gradientEndHex = "#000000" { willSet { objectWillChange.send() } }
    @AppStorage("appearance.accentHex") var accentHex = "#6474F0" { willSet { objectWillChange.send() } }
    @AppStorage("appearance.openWidth") var openWidth = 360.0 { willSet { objectWillChange.send() } }
    @AppStorage("appearance.openHeight") var openHeight = 200.0 { willSet { objectWillChange.send() } }

    /// Show playback modes by default. The separate volume row is optional.
    @AppStorage("player.shuffleRepeat") var playerShuffleRepeat = true { willSet { objectWillChange.send() } }
    @AppStorage("player.volume") var playerVolume = false { willSet { objectWillChange.send() } }
    /// Extra height the volume row needs, added to the player's own height.
    static let volumeRowHeight: CGFloat = 30

    var accentColor: Color { Color(hex: accentHex) }

    // MARK: Live activities
    @AppStorage("liveActivities.enabled") var liveActivitiesEnabled = true { willSet { objectWillChange.send() } }
    @AppStorage("mediaLiveActivity") var mediaLiveActivity = false { willSet { objectWillChange.send() } }
    /// Artwork and waveform in the island while music plays.
    @AppStorage("liveActivities.wrapAroundNotch") var wrapAroundNotch = true { willSet { objectWillChange.send() } }
    /// Drive the wing's waveform from real system audio. Off by default: the
    /// wing is up for as long as music plays, so this holds a Core Audio
    /// process tap open the whole time and keeps the macOS audio-capture
    /// indicator lit. The animated waveform costs nothing.
    @AppStorage("liveActivities.wingLiveLevels") var wingLiveAudioLevels = false { willSet { objectWillChange.send() } }
    @AppStorage("batteryLiveActivity") var batteryLiveActivity = true { willSet { objectWillChange.send() } }
    @AppStorage("systemEvents.lowBatteryAlerts") var lowBatteryAlerts = true { willSet { objectWillChange.send() } }
    /// macOS asks for Bluetooth access the first time the monitor starts.
    @AppStorage("systemEvents.bluetoothLiveActivity") var bluetoothLiveActivity = false { willSet { objectWillChange.send() } }
    /// Show the volume HUD for changes made by other apps, AirPods or the menu bar.
    @AppStorage("hud.showOnExternalChange") var showHUDOnExternalChange = true { willSet { objectWillChange.send() } }
    @AppStorage("island.airPodsControlAlerts") var airPodsControlAlerts = true { willSet { objectWillChange.send() } }
    /// Downloads, AirDrops and Finder copies arriving in Downloads.
    @AppStorage("island.transfers") var transferActivity = true { willSet { objectWillChange.send() } }
    @AppStorage("island.capsLock") var capsLockAlerts = false { willSet { objectWillChange.send() } }
    /// AirDrop requests and incoming calls, answered from the island.
    @AppStorage("island.requests") var requestActivity = false { willSet { objectWillChange.send() } }
    /// How brief alerts appear: glass pills below the notch, or inside it.
    @AppStorage("island.alertStyle") var alertStyle: AlertStyle = .pill { willSet { objectWillChange.send() } }

    enum AlertStyle: String, CaseIterable, Identifiable {
        case pill
        case notch
        var id: String { rawValue }
    }

    // MARK: HUD replacement
    @AppStorage("replaceSystemHUD") var replaceSystemHUD = false { willSet { objectWillChange.send() } }

    // MARK: Launch at login
    var launchAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    func setLaunchAtLogin(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
        objectWillChange.send()
    }
}

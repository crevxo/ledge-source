import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controllers: [NotchController] = []
    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?
    private var toggleHotKey: GlobalHotKey?
    private var commandPaletteHotKey: GlobalHotKey?
    private var cancellables: Set<AnyCancellable> = []
    private var featureSyncScheduled = false
    private var appliedOptionalFeatureState: OptionalFeatureState?
    private var appliedBluetoothWanted: Bool?

    private struct OptionalFeatureState: Equatable {
        let clipboard: Bool
        let weather: Bool
        let dragToShelf: Bool
        let watchScreenshots: Bool
        let watchDownloads: Bool
        let systemStats: Bool
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        rebuildControllers()
        setupStatusItem()
        startManagers()
        wireIntegrations()
        setupDebugChannel()

        #if DEBUG
        if let flag = ProcessInfo.processInfo.arguments.firstIndex(of: "--snapshot"),
           ProcessInfo.processInfo.arguments.indices.contains(flag + 1) {
            let path = ProcessInfo.processInfo.arguments[flag + 1]
            let requestedTab = ProcessInfo.processInfo.arguments.firstIndex(of: "--snapshot-tab")
                .flatMap { index in ProcessInfo.processInfo.arguments.indices.contains(index + 1) ? ProcessInfo.processInfo.arguments[index + 1] : nil }
                ?? NotchTab.home.rawValue
            if let toolIndex = ProcessInfo.processInfo.arguments.firstIndex(of: "--snapshot-tool"),
               ProcessInfo.processInfo.arguments.indices.contains(toolIndex + 1) {
                UserDefaults.standard.set(ProcessInfo.processInfo.arguments[toolIndex + 1], forKey: "tools.selectedPane")
            }
            let captureClosed = ProcessInfo.processInfo.arguments.contains("--snapshot-closed")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                if !captureClosed { self?.handleDebugCommand("open:\(requestedTab)") }
                DispatchQueue.main.asyncAfter(deadline: .now() + (captureClosed ? 1.2 : 1.1)) { [weak self] in
                    self?.handleDebugCommand("snapshot:\(path)")
                }
            }
        }
        if let flag = ProcessInfo.processInfo.arguments.firstIndex(of: "--settings-snapshot"),
           ProcessInfo.processInfo.arguments.indices.contains(flag + 1) {
            let path = ProcessInfo.processInfo.arguments[flag + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.openSettings()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
                    guard let view = self?.settingsWindow?.contentView,
                          let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                    view.cacheDisplay(in: view.bounds, to: rep)
                    guard let data = rep.representation(using: .png, properties: [:]) else { return }
                    try? data.write(to: URL(fileURLWithPath: path))
                }
            }
        }
        #endif

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.rebuildControllers()
            }
        }
        NotificationCenter.default.addObserver(
            forName: .ledgeOpenSettings,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.openSettings()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        ClipboardStore.shared.stop()
        WeatherManager.shared.stop()
        SystemStatsManager.shared.stop()
        DragDetector.shared.stop()
        ShelfAutomationManager.shared.stop()
        KeepAwakeManager.shared.stop()
        ShelfStore.shared.handleAppWillTerminate()
        NotesStore.shared.flush()
    }

    // MARK: Managers

    private func startManagers() {
        MusicManager.shared.start()
        CalendarManager.shared.start()
        BatteryMonitor.shared.start()
        _ = ShelfStore.shared
        _ = TodosStore.shared
        _ = TimerManager.shared
        ShortcutsManager.shared.refresh()
        LyricsManager.shared.startPrefetching()
        UpdateManager.shared.checkAutomaticallyIfNeeded()

        applyOptionalFeatureState()

        HUDVolumeManager.shared.start()
        HUDBrightnessManager.shared.start()
        MediaKeyInterceptor.shared.start()

        // Bluetooth triggers a modal TCC prompt on first use (which blocks the
        // main thread) — never auto-start it. Start only when macOS already
        // granted access, or when the user explicitly enabled the toggle
        // (explicit = present in the persistent domain, not a registered default).
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            self?.applyBluetoothFeatureState()
        }
    }

    private static var bluetoothExplicitlyWanted: Bool {
        let domain = Bundle.main.bundleIdentifier.flatMap {
            UserDefaults.standard.persistentDomain(forName: $0)
        }
        guard let explicit = domain?["systemEvents.bluetoothLiveActivity"] as? Bool else {
            return false // registered default only — user never chose; avoid the TCC prompt
        }
        return explicit
    }

    private func wireIntegrations() {
        // Drag a file toward the notch → open the shelf on the pointer's screen.
        DragDetector.shared.onDragNearNotch = { [weak self] in
            Task { @MainActor [weak self] in
                self?.controllerUnderMouse()?.viewModel.open(tab: .shelf)
            }
        }

        // Timer completion → open the tools tab on the Timers pane.
        TimerManager.shared.onCountdownFinished = { [weak self] in
            Task { @MainActor [weak self] in
                UserDefaults.standard.set(OpenNotchView.ToolPane.timers.rawValue,
                                          forKey: "tools.selectedPane")
                self?.primaryController()?.viewModel.open(tab: .tools)
            }
        }

        // Display-related settings → rebuild the notch panels. objectWillChange
        // fires in willSet, so hop a runloop before reading, and only rebuild on
        // an actual change (slider drags fire this constantly).
        // Open-size changes are handled inside each NotchController.
        // Anything here changes the panels' geometry, so it must rebuild them.
        var displayConfig = (SettingsStore.shared.showOnAllDisplays,
                             SettingsStore.shared.fakeNotchOnExternalDisplays,
                             SettingsStore.shared.externalDisplayMinimalMode,
                             SettingsStore.shared.notchHeightOffset,
                             SettingsStore.shared.notchWidthOffset)
        SettingsStore.shared.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    let current = (SettingsStore.shared.showOnAllDisplays,
                                   SettingsStore.shared.fakeNotchOnExternalDisplays,
                                   SettingsStore.shared.externalDisplayMinimalMode,
                                   SettingsStore.shared.notchHeightOffset,
                                   SettingsStore.shared.notchWidthOffset)
                    if current != displayConfig {
                        displayConfig = current
                        self.rebuildControllers()
                    }
                }
            }
            .store(in: &cancellables)

        // Enabling the Bluetooth live activity at runtime boots the monitor
        // (start() is idempotent; the TCC prompt fires on first IOBluetooth use,
        // which is fine here because the user just flipped the toggle).
        NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // Fires for *every* defaults write in the app — a tool-pane switch,
            // a slider drag, an update timestamp. Coalesce so a burst does one
            // sweep on the next runloop turn instead of one sweep per key.
            MainActor.assumeIsolated { self?.scheduleFeatureStateSync() }
        }

        // ⌥⌘N toggles the nook.
        toggleHotKey = GlobalHotKey(
            keyCode: UInt32(kVK_ANSI_N),
            modifiers: UInt32(cmdKey | optionKey)
        ) { [weak self] in
            self?.primaryController()?.viewModel.toggle()
        }
        if toggleHotKey == nil {
            NSLog("Ledge: global hotkey ⌥⌘N registration failed (conflict with another app?)")
        }
        commandPaletteHotKey = GlobalHotKey(
            keyCode: UInt32(kVK_ANSI_K),
            modifiers: UInt32(controlKey | optionKey),
            id: 2
        ) { [weak self] in
            self?.showCommandPalette()
        }
        if commandPaletteHotKey == nil {
            NSLog("Ledge: command palette hotkey ⌃⌥K registration failed")
        }
    }

    private func scheduleFeatureStateSync() {
        guard !featureSyncScheduled else { return }
        featureSyncScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.featureSyncScheduled = false
            MediaPayloadLog.refreshEnabled()
            self.applyBluetoothFeatureState()
            self.applyOptionalFeatureState()
        }
    }

    private func applyBluetoothFeatureState() {
        let wanted = Self.bluetoothExplicitlyWanted
        guard wanted != appliedBluetoothWanted else { return }
        appliedBluetoothWanted = wanted
        wanted ? BluetoothMonitor.shared.start() : BluetoothMonitor.shared.stop()
    }

    private func applyOptionalFeatureState() {
        let settings = SettingsStore.shared
        let state = OptionalFeatureState(
            clipboard: settings.clipboardHistoryEnabled,
            weather: settings.weatherEnabled,
            dragToShelf: UserDefaults.standard.bool(forKey: ShelfSettingsKeys.autoOpenOnDrag),
            watchScreenshots: settings.watchScreenshots,
            watchDownloads: settings.watchDownloads,
            systemStats: settings.systemStatsEnabled
        )
        let previous = appliedOptionalFeatureState
        guard state != previous else { return }
        appliedOptionalFeatureState = state

        if previous == nil || previous?.clipboard != state.clipboard {
            state.clipboard ? ClipboardStore.shared.start() : ClipboardStore.shared.stop()
        }
        if previous == nil || previous?.weather != state.weather {
            state.weather ? WeatherManager.shared.start() : WeatherManager.shared.stop()
        }
        if previous == nil || previous?.dragToShelf != state.dragToShelf {
            state.dragToShelf ? DragDetector.shared.start() : DragDetector.shared.stop()
        }
        if previous == nil
            || previous?.watchScreenshots != state.watchScreenshots
            || previous?.watchDownloads != state.watchDownloads {
            ShelfAutomationManager.shared.configure(
                screenshots: state.watchScreenshots,
                downloads: state.watchDownloads
            )
        }
        if (previous == nil || previous?.systemStats != state.systemStats), !state.systemStats {
            SystemStatsManager.shared.stop()
        }
    }

    // MARK: Controllers

    private func rebuildControllers() {
        controllers.forEach { $0.tearDown() }
        controllers.removeAll()

        let settings = SettingsStore.shared
        var screens: [NSScreen]
        if settings.showOnAllDisplays {
            screens = NSScreen.screens
            if !settings.fakeNotchOnExternalDisplays {
                screens = screens.filter { $0.safeAreaInsets.top > 0 }
            }
        } else if let screen = NotchGeometry.preferredScreen() {
            screens = [screen]
        } else {
            screens = []
        }
        controllers = screens.map { screen in
            let controller = NotchController(screen: screen, settings: settings)
            controller.viewModel.tab = NotchTab(rawValue: settings.defaultTabRaw) ?? .home
            controller.viewModel.onStateChange = { state in
                if state == .closed {
                    MirrorManager.shared.notchDidClose()
                }
            }
            return controller
        }
    }

    // MARK: Debug remote control

    /// Local-only automation channel for development, gated behind
    /// `defaults write com.santiago.ledge debug.remoteControl -bool YES`.
    /// Commands (posted as the distributed notification's object string):
    /// "open", "open:Home|Shelf|Tools", "close", "snapshot:/path.png".
    private func setupDebugChannel() {
        #if !DEBUG
        guard UserDefaults.standard.bool(forKey: "debug.remoteControl") else { return }
        #endif
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.santiago.ledge.debug"),
            object: nil,
            queue: .main
        ) { [weak self] note in
            let command = note.object as? String ?? ""
            Task { @MainActor [weak self] in
                self?.handleDebugCommand(command)
            }
        }
    }

    private func handleDebugCommand(_ command: String) {
        guard let controller = controllers.first else { return }
        if command == "open" {
            controller.viewModel.open()
        } else if command.hasPrefix("open:") {
            let raw = String(command.dropFirst("open:".count))
            controller.viewModel.open(tab: NotchTab(rawValue: raw))
        } else if command == "close" {
            controller.viewModel.close()
        } else if command.hasPrefix("snapshot:") {
            let path = String(command.dropFirst("snapshot:".count))
            guard let view = controller.panel.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?
                .write(to: URL(fileURLWithPath: path))
        } else if command.hasPrefix("set:") {
            // "set:openWidth:800" — writes through SettingsStore, exercising the
            // exact same path as the settings sliders.
            let parts = command.dropFirst("set:".count).split(separator: ":")
            if parts.count == 2, let value = Double(parts[1]) {
                switch parts[0] {
                case "openWidth": SettingsStore.shared.openWidth = value
                case "openHeight": SettingsStore.shared.openHeight = value
                default: break
                }
            }
        } else if command == "axstatus" {
            try? (AXIsProcessTrusted() ? "trusted" : "untrusted")
                .write(toFile: "/tmp/ledge-axstatus", atomically: true, encoding: .utf8)
        } else if command == "axprompt" {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        } else if command.hasPrefix("click:") {
            // "click:x,y" in screen points (top-left origin). Posts a real
            // mouse down/up pair so actual hit-testing is exercised.
            let parts = command.dropFirst("click:".count).split(separator: ",")
            guard parts.count == 2, let x = Double(parts[0]), let y = Double(parts[1]) else { return }
            let point = CGPoint(x: x, y: y)
            for type in [CGEventType.leftMouseDown, .leftMouseUp] {
                CGEvent(mouseEventSource: nil, mouseType: type,
                        mouseCursorPosition: point, mouseButton: .left)?
                    .post(tap: .cghidEventTap)
                usleep(60_000)
            }
        } else if command.hasPrefix("move:") {
            let parts = command.dropFirst("move:".count).split(separator: ",")
            guard parts.count == 2, let x = Double(parts[0]), let y = Double(parts[1]) else { return }
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved,
                    mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)?
                .post(tap: .cghidEventTap)
        } else if command.hasPrefix("key:") {
            // "key:keycode[,cmd][,opt][,shift][,ctrl]"
            let parts = command.dropFirst("key:".count).split(separator: ",").map(String.init)
            guard let code = parts.first.flatMap({ UInt16($0) }) else { return }
            var flags: CGEventFlags = []
            if parts.contains("cmd") { flags.insert(.maskCommand) }
            if parts.contains("opt") { flags.insert(.maskAlternate) }
            if parts.contains("shift") { flags.insert(.maskShift) }
            if parts.contains("ctrl") { flags.insert(.maskControl) }
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
                event?.flags = flags
                event?.post(tap: .cghidEventTap)
                usleep(40_000)
            }
        }
    }

    private func primaryController() -> NotchController? {
        controllerUnderMouse() ?? controllers.first
    }

    private func controllerUnderMouse() -> NotchController? {
        let mouse = NSEvent.mouseLocation
        return controllers.first { $0.viewModel.geometry.screenFrame.contains(mouse) } ?? controllers.first
    }

    private func showCommandPalette() {
        let openTool: (OpenNotchView.ToolPane) -> Void = { [weak self] pane in
            UserDefaults.standard.set(pane.rawValue, forKey: "tools.selectedPane")
            self?.primaryController()?.viewModel.open(tab: .tools)
        }
        var commands: [LedgeCommand] = [
            .init(id: "home", title: "Open Home", subtitle: "Now Playing and calendar", systemImage: "house") { [weak self] in self?.primaryController()?.viewModel.open(tab: .home) },
            .init(id: "shelf", title: "Open Shelf", subtitle: "Files, links, and text", systemImage: "tray.full") { [weak self] in self?.primaryController()?.viewModel.open(tab: .shelf) },
            .init(id: "timer", title: "Start 5-minute timer", subtitle: "Verified countdown", systemImage: "timer") {
                TimerManager.shared.configuredDuration = 5 * 60
                TimerManager.shared.startCountdown()
                // The Timers widget remembers its last mode, so a countdown
                // started from here would otherwise land on the stopwatch.
                UserDefaults.standard.set("timer", forKey: "timers.selectedMode")
                openTool(.timers)
            },
            .init(id: "clipboard", title: "Open Clipboard", subtitle: "Search local clipboard history", systemImage: "doc.on.clipboard") { openTool(.clipboard) },
            .init(id: "reminders", title: "Open Reminders", subtitle: "Apple Reminders", systemImage: "checklist") { openTool(.reminders) },
            .init(id: "awake", title: KeepAwakeManager.shared.isActive ? "Turn Off Keep Awake" : "Keep Awake for 1 Hour", subtitle: "Uses a visible macOS power assertion", systemImage: "cup.and.saucer") {
                KeepAwakeManager.shared.isActive ? KeepAwakeManager.shared.stop() : KeepAwakeManager.shared.start(for: 3600)
            },
            .init(id: "settings", title: "Open Settings", subtitle: "Configure Ledge", systemImage: "gear") { [weak self] in self?.openSettings() },
        ]
        commands += ShortcutsManager.shared.widgetShortcuts.prefix(20).map { shortcut in
            LedgeCommand(id: "shortcut:\(shortcut.name)", title: shortcut.name, subtitle: "Run Apple Shortcut", systemImage: "sparkles") {
                ShortcutsManager.shared.run(shortcut)
            }
        }
        CommandPaletteController.shared.show(commands: commands)
    }

    // MARK: Status item & settings window

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = LedgeGlyph.statusItemImage()

        let menu = NSMenu()
        let toggleItem = NSMenuItem(title: "Toggle Ledge", action: #selector(toggleNook), keyEquivalent: "")
        menu.addItem(toggleItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ","))
        menu.addItem(NSMenuItem(title: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: ""))
        menu.addItem(.separator())
        let version = UpdateManager.shared.installedVersion
        let build = UpdateManager.shared.installedBuild
        let versionItem = NSMenuItem(title: "Ledge \(version) (\(build))", action: nil, keyEquivalent: "")
        versionItem.isEnabled = false
        menu.addItem(versionItem)
        menu.addItem(NSMenuItem(title: "Quit Ledge", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        menu.items.forEach { $0.target = self }
        if let quit = menu.items.last { quit.target = nil }
        item.menu = menu
        statusItem = item
    }

    @objc private func toggleNook() {
        primaryController()?.viewModel.toggle()
    }

    @objc private func checkForUpdates() {
        openSettings()
        Task { await UpdateManager.shared.checkForUpdates() }
    }

    @objc func openSettings() {
        controllers.forEach { $0.viewModel.closeImmediately() }
        if settingsWindow == nil {
            let window = NSWindow(
                // Roomier: the sidebar is now a full grouped list, and every row should
                // be visible without scrolling it.
                contentRect: NSRect(x: 0, y: 0, width: 720, height: 560),
                styleMask: [.titled, .closable, .miniaturizable],
                backing: .buffered,
                defer: false
            )
            window.title = "Ledge Settings"
            window.contentView = NSHostingView(
                rootView: SettingsRootView().environmentObject(SettingsStore.shared)
            )
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

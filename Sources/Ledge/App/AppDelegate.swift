import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var controllers: [NotchController] = []
    private var statusItem: NSStatusItem?
    var showQuickStartAtLaunch = false
    private var quickStartWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var toggleHotKey: GlobalHotKey?
    private var cancellables: Set<AnyCancellable> = []
    private var featureSyncScheduled = false
    private var appliedBluetoothWanted: Bool?

    func applicationWillTerminate(_ notification: Notification) {
        // Notification Center's banners must never stay hidden after Ledge.
        BannerRequestWatcher.shared.restoreHiddenWindow()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let index = CommandLine.arguments.firstIndex(of: "--render-site"),
           CommandLine.arguments.indices.contains(index + 1) {
            NotchPreviewRenderer.renderSite(to: URL(fileURLWithPath: CommandLine.arguments[index + 1]))
            return
        }
        if let index = CommandLine.arguments.firstIndex(of: "--render-preview"),
           CommandLine.arguments.indices.contains(index + 1) {
            NotchPreviewRenderer.render(to: URL(fileURLWithPath: CommandLine.arguments[index + 1]))
            return
        }
        NSApp.setActivationPolicy(.accessory)
        rebuildControllers()
        setupStatusItem()
        startManagers()
        wireIntegrations()
        setupDebugChannel()
        if showQuickStartAtLaunch || CommandLine.arguments.contains("--quick-start") { showQuickStart() }

        #if DEBUG
        if let flag = ProcessInfo.processInfo.arguments.firstIndex(of: "--snapshot"),
           ProcessInfo.processInfo.arguments.indices.contains(flag + 1) {
            let path = ProcessInfo.processInfo.arguments[flag + 1]
            let captureClosed = ProcessInfo.processInfo.arguments.contains("--snapshot-closed")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                if !captureClosed { self?.handleDebugCommand("open") }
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

    // MARK: Managers

    private func startManagers() {
        HUDVolumeManager.shared.start()
        HUDBrightnessManager.shared.start()
        MusicManager.shared.start()
        BatteryMonitor.shared.start()
        LyricsManager.shared.startPrefetching()
        UpdateManager.shared.checkAutomaticallyIfNeeded()

        MediaKeyInterceptor.shared.start()
        IslandCoordinator.shared.start()
        AirPodsMonitor.shared.start { [weak self] in
            self?.controllers.contains { $0.panel.isVisible && $0.viewModel.state == .closed } == true
        }
        BannerRequestWatcher.shared.start()

        // Bluetooth triggers a modal permission prompt on first use, which blocks
        // the main thread. Deferred so it never lands in the middle of launch.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            self?.applyBluetoothFeatureState()
        }
    }

    /// Off unless the user turned it on. The first start triggers the macOS
    /// Bluetooth prompt, which is why startup defers it by a few seconds.
    private static var bluetoothExplicitlyWanted: Bool {
        SettingsStore.shared.liveActivitiesEnabled && SettingsStore.shared.bluetoothLiveActivity
    }

    private func wireIntegrations() {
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

    }

    private func scheduleFeatureStateSync() {
        guard !featureSyncScheduled else { return }
        featureSyncScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.featureSyncScheduled = false
            MediaPayloadLog.refreshEnabled()
            self.applyBluetoothFeatureState()
        }
    }

    private func applyBluetoothFeatureState() {
        let wanted = Self.bluetoothExplicitlyWanted
        guard wanted != appliedBluetoothWanted else { return }
        appliedBluetoothWanted = wanted
        wanted ? BluetoothMonitor.shared.start() : BluetoothMonitor.shared.stop()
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
                // No real notch anywhere (desktop Mac, or a closed MacBook on an
                // external display): still show Ledge on the main display
                // rather than nowhere.
                if screens.isEmpty, let screen = NotchGeometry.preferredScreen() {
                    screens = [screen]
                }
            }
        } else if let screen = NotchGeometry.preferredScreen() {
            screens = [screen]
        } else {
            screens = []
        }
        controllers = screens.map { screen in
            let controller = NotchController(screen: screen, settings: settings)
            return controller
        }
    }

    // MARK: Debug remote control

    /// Local-only automation channel for development, gated behind
    /// `defaults write com.santiago.ledge debug.remoteControl -bool YES`.
    /// Commands (posted as the distributed notification's object string):
    /// "open", "close", "snapshot:/path.png".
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
        } else if command.hasPrefix("island:") {
            let island = IslandCoordinator.shared
            switch command.dropFirst("island:".count) {
            case "peek": MusicManager.shared.debugReplayQuickPeek()
            case "caps": island.debugPresent(.capsLock(true), for: 3)
            case "battery": island.debugPresent(.battery(.pluggedIn(percentage: 64)), for: 3)
            case "lowpower": island.debugPresent(.battery(.lowPowerModeChanged(enabled: true)), for: 3)
            case "bluetooth":
                island.debugPresent(.bluetooth(BluetoothEvent(
                    deviceName: "AirPods Pro", connected: true, deviceKind: .headphones, date: Date(),
                    battery: BluetoothBattery(left: 72, right: 68, caseLevel: 28, single: nil), address: "debug"
                )), for: 3)
            case "done":
                island.debugPresent(.transferFinished(FileTransfer(
                    id: ObjectIdentifier(island), kind: .download, name: "Ledge-2.0.dmg", fileURL: nil,
                    fractionCompleted: 1, completedBytes: 4_400_000, totalBytes: 4_400_000, secondsRemaining: nil
                )), for: 3)
            default: break
            }
        } else if command.hasPrefix("settings") {
            if command.hasPrefix("settings:") {
                UserDefaults.standard.set(String(command.dropFirst("settings:".count)), forKey: "settings.tab")
            }
            openSettings()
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

    // MARK: Status item & settings window

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = LedgeGlyph.statusItemImage()

        let menu = NSMenu()
        let toggleItem = NSMenuItem(title: "Toggle Ledge", action: #selector(toggleNook), keyEquivalent: "")
        menu.addItem(toggleItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quick Start…", action: #selector(showQuickStart), keyEquivalent: ""))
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

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === quickStartWindow else { return }
        // Drop the hosting view so SwiftUI cancels any in-progress audio check.
        window.contentView = nil
        quickStartWindow = nil
    }

    @objc private func showQuickStart() {
        if quickStartWindow == nil {
            let view = QuickStartView(openPlayer: { [weak self] in
                self?.quickStartWindow?.close()
                self?.primaryController()?.viewModel.open()
            }, openSettings: { [weak self] in self?.openSettings() },
            shortcutAvailable: toggleHotKey != nil,
            notched: NSScreen.screens.contains { $0.safeAreaInsets.top > 0 },
            skip: { [weak self] in self?.quickStartWindow?.close() })
            let hosting = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: hosting.fittingSize),
                                  styleMask: [.titled, .closable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.delegate = self
            window.title = "Ledge Quick Start"
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isOpaque = false
            window.backgroundColor = .clear
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            window.center()
            quickStartWindow = window
        }
        quickStartWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func openSettings() {
        quickStartWindow?.close()
        controllers.forEach { $0.viewModel.closeImmediately() }
        if settingsWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 620, height: 640),
                styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.title = "Ledge Settings"
            // No title bar strip: the tab bar hangs from the top edge like the notch.
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.appearance = NSAppearance(named: .darkAqua)
            window.backgroundColor = .black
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

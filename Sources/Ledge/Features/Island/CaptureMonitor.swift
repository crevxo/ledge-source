import AppKit
import CoreAudio
import CoreMediaIO

/// An app currently recording from the microphone or camera — the Mac
/// equivalent of the Dynamic Island's call and recording indicators.
struct CaptureSession: Equatable, Identifiable {
    let bundleID: String
    let appName: String
    var usesMicrophone: Bool
    var usesCamera: Bool
    /// When this app started capturing, for the elapsed-time readout.
    let since: Date

    var id: String { bundleID }

    /// Microphone and camera together is how a call looks from outside.
    var isCall: Bool { usesMicrophone && usesCamera }
}

/// Watches which apps are using the microphone, and whether any camera is
/// running, without polling.
///
/// Core Audio lists every process that has audio objects and reports, per
/// process, whether it is currently taking input; a listener on each fires the
/// moment that changes. Cameras only report "in use somewhere", not by whom, so
/// camera use is attributed to the app already holding the microphone when
/// there is one.
///
/// Nothing here reads audio or video. These are the same metadata the system
/// privacy indicators are driven by.
@MainActor
final class CaptureMonitor: ObservableObject {
    static let shared = CaptureMonitor()

    @Published private(set) var sessions: [CaptureSession] = []

    private var running = false
    private var processListener: AudioObjectPropertyListenerBlock?
    private var inputListeners: [AudioObjectID: AudioObjectPropertyListenerBlock] = [:]
    private var cameraListeners: [CMIOObjectID: CMIOObjectPropertyListenerBlock] = [:]
    private var cameraListListener: CMIOObjectPropertyListenerBlock?
    /// First time each app was seen capturing, kept only while it still is.
    private var firstSeen: [String: Date] = [:]
    private var recomputeScheduled = false

    private init() {}

    func start() {
        guard !running else { return }
        running = true

        var listAddress = Self.address(kAudioHardwarePropertyProcessObjectList)
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.processListDidChange() }
        }
        if AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &listAddress, .main, listener
        ) == noErr {
            processListener = listener
        }

        var cameraListAddress = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        let cameraList: CMIOObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.cameraListDidChange() }
        }
        if CMIOObjectAddPropertyListenerBlock(
            CMIOObjectID(kCMIOObjectSystemObject), &cameraListAddress, .main, cameraList
        ) == noErr {
            cameraListListener = cameraList
        }

        processListDidChange()
        cameraListDidChange()
    }

    func stop() {
        guard running else { return }
        running = false

        var listAddress = Self.address(kAudioHardwarePropertyProcessObjectList)
        if let processListener {
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &listAddress, .main, processListener
            )
        }
        processListener = nil
        removeInputListeners()

        var cameraListAddress = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        if let cameraListListener {
            CMIOObjectRemovePropertyListenerBlock(
                CMIOObjectID(kCMIOObjectSystemObject), &cameraListAddress, .main, cameraListListener
            )
        }
        cameraListListener = nil
        removeCameraListeners()

        firstSeen.removeAll()
        sessions = []
    }

    // MARK: Microphone

    private func processListDidChange() {
        guard running else { return }
        let current = Set(Self.objectList(AudioObjectID(kAudioObjectSystemObject),
                                          selector: kAudioHardwarePropertyProcessObjectList))
        for (object, block) in inputListeners where !current.contains(object) {
            var address = Self.address(kAudioProcessPropertyIsRunningInput)
            AudioObjectRemovePropertyListenerBlock(object, &address, .main, block)
            inputListeners[object] = nil
        }
        for object in current where inputListeners[object] == nil {
            var address = Self.address(kAudioProcessPropertyIsRunningInput)
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                MainActor.assumeIsolated { self?.scheduleRecompute() }
            }
            if AudioObjectAddPropertyListenerBlock(object, &address, .main, block) == noErr {
                inputListeners[object] = block
            }
        }
        scheduleRecompute()
    }

    private func removeInputListeners() {
        for (object, block) in inputListeners {
            var address = Self.address(kAudioProcessPropertyIsRunningInput)
            AudioObjectRemovePropertyListenerBlock(object, &address, .main, block)
        }
        inputListeners.removeAll()
    }

    // MARK: Camera

    private func cameraListDidChange() {
        guard running else { return }
        let devices = Set(Self.cameraDevices())
        for (device, block) in cameraListeners where !devices.contains(device) {
            var address = Self.cameraRunningAddress
            CMIOObjectRemovePropertyListenerBlock(device, &address, .main, block)
            cameraListeners[device] = nil
        }
        for device in devices where cameraListeners[device] == nil {
            var address = Self.cameraRunningAddress
            let block: CMIOObjectPropertyListenerBlock = { [weak self] _, _ in
                MainActor.assumeIsolated { self?.scheduleRecompute() }
            }
            if CMIOObjectAddPropertyListenerBlock(device, &address, .main, block) == noErr {
                cameraListeners[device] = block
            }
        }
        scheduleRecompute()
    }

    private func removeCameraListeners() {
        for (device, block) in cameraListeners {
            var address = Self.cameraRunningAddress
            CMIOObjectRemovePropertyListenerBlock(device, &address, .main, block)
        }
        cameraListeners.removeAll()
    }

    // MARK: Aggregation

    /// A call starting flips several processes and devices within a few
    /// milliseconds; collapse that into one update.
    private func scheduleRecompute() {
        guard !recomputeScheduled else { return }
        recomputeScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.recomputeScheduled = false
            self.recompute()
        }
    }

    private func recompute() {
        guard running else { return }
        var apps: [String: NSRunningApplication] = [:]
        for object in inputListeners.keys where Self.uint32(object, kAudioProcessPropertyIsRunningInput) == 1 {
            guard let pid = Self.pid(of: object),
                  pid != getpid(),
                  let app = Self.responsibleApplication(for: pid),
                  // Always-listening system services ("Hey Siri") hold the
                  // microphone without being something the user started.
                  app.activationPolicy == .regular,
                  let bundleID = app.bundleIdentifier
            else { continue }
            apps[bundleID] = app
        }

        let cameraInUse = cameraListeners.keys.contains { Self.cameraIsRunning($0) }
        // Camera use cannot be attributed directly. Prefer the frontmost of the
        // apps already recording audio; failing that, report it on its own.
        let cameraOwner: String? = {
            guard cameraInUse else { return nil }
            if let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier, apps[front] != nil {
                return front
            }
            return apps.keys.sorted().first
        }()

        var result: [CaptureSession] = []
        let now = Date()
        for (bundleID, app) in apps {
            let since = firstSeen[bundleID] ?? now
            firstSeen[bundleID] = since
            result.append(CaptureSession(
                bundleID: bundleID,
                appName: app.localizedName ?? bundleID,
                usesMicrophone: true,
                usesCamera: bundleID == cameraOwner,
                since: since
            ))
        }
        if cameraInUse, cameraOwner == nil {
            let key = "camera"
            let since = firstSeen[key] ?? now
            firstSeen[key] = since
            result.append(CaptureSession(bundleID: key, appName: "Camera",
                                         usesMicrophone: false, usesCamera: true, since: since))
        }

        let active = Set(result.map(\.bundleID))
        firstSeen = firstSeen.filter { active.contains($0.key) }
        result.sort { $0.since < $1.since }
        if result != sessions { sessions = result }
    }

    // MARK: Core Audio helpers

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private static func objectList(_ object: AudioObjectID, selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var address = address(selector)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    private static func uint32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func pid(of object: AudioObjectID) -> pid_t? {
        var address = address(kAudioProcessPropertyPID)
        var value: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr, value > 0 else { return nil }
        return value
    }

    /// Browsers and many other apps capture from a helper process — a Chrome
    /// tab's microphone belongs to "Google Chrome Helper", Safari's to a WebKit
    /// service. macOS tracks which app is responsible for each helper, and that
    /// is the app the user thinks of as recording.
    private static func responsibleApplication(for pid: pid_t) -> NSRunningApplication? {
        let owner = responsibilityPID(pid)
        if owner > 0, let app = NSRunningApplication(processIdentifier: owner) { return app }
        return NSRunningApplication(processIdentifier: pid)
    }

    // MARK: CoreMediaIO helpers

    private static var cameraRunningAddress: CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeWildcard),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementWildcard)
        )
    }

    private static func cameraDevices() -> [CMIOObjectID] {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, size, &used, &ids) == noErr
        else { return [] }
        return ids
    }

    private static func cameraIsRunning(_ device: CMIOObjectID) -> Bool {
        var address = cameraRunningAddress
        var value: UInt32 = 0
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(device, &address, 0, nil,
                                        UInt32(MemoryLayout<UInt32>.size), &used, &value) == noErr
        else { return false }
        return value != 0
    }
}

/// Exported by libsystem and used by Activity Monitor for its "responsible
/// process" column. Not in a public header, but stable for years.
@_silgen_name("responsibility_get_pid_responsible_for_pid")
private func responsibilityPID(_ pid: pid_t) -> pid_t

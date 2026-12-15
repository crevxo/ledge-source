import AppKit
import ApplicationServices
import Combine

/// An AirDrop request or an incoming call that macOS is showing as a
/// Notification Center banner with Accept and Decline.
struct BannerRequest: Equatable, Identifiable {
    enum Kind: Equatable { case airDrop, call }

    let id: String
    let kind: Kind
    let title: String
    let subtitle: String
    /// What is being sent, for AirDrop: a file name, "a photo", "3 items".
    var file: String = ""
}

/// Brings AirDrop requests and incoming calls into the island, in place of
/// Apple's own banner, never beside it.
///
/// macOS has no API for either, but it shows both as Notification Center
/// banners whose Accept and Decline are accessibility actions on the banner.
/// Ledge already holds Accessibility access for the volume HUD, so it reads
/// the banner, shows it in the island, and answers through the same action
/// a click on the banner would take.
@MainActor
final class BannerRequestWatcher: ObservableObject {
    static let shared = BannerRequestWatcher()

    @Published private(set) var request: BannerRequest?

    private var element: AXUIElement?
    private var acceptAction: String?
    private var declineAction: String?
    private var timer: Timer?
    private let settings = SettingsStore.shared
    private var cancellable: AnyCancellable?

    private init() {}

    func start() {
        // A crash while a request was up would leave every banner hidden.
        restoreIfLeftHidden()
        // For previews: `defaults write com.santiago.ledge debug.request airDrop`
        // (or `call`) shows a sample request on the next launch.
        if let sample = UserDefaults.standard.string(forKey: "debug.request") {
            UserDefaults.standard.removeObject(forKey: "debug.request")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                self?.request = sample == "call"
                    ? BannerRequest(id: "sample", kind: .call, title: "Aixa Rodriguez", subtitle: "FaceTime Audio")
                    : BannerRequest(id: "sample", kind: .airDrop, title: "AirDrop",
                                    subtitle: "From Aixa Rodriguez", file: "Portfolio Final.pdf")
                self?.sampleUntil = Date().addingTimeInterval(8)
            }
        }
        cancellable = settings.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.applySetting() }
            }
        applySetting()
    }

    private func applySetting() {
        let enabled = settings.liveActivitiesEnabled && settings.requestActivity
        if enabled, timer == nil {
            // Notification Center posts nothing Ledge can subscribe to, so its
            // windows are checked twice a second. There are only ever a few.
            timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.scan() }
            }
            timer?.tolerance = 0.1
        } else if !enabled, timer != nil {
            timer?.invalidate()
            timer = nil
            clear()
        }
    }

    /// Puts a sample request on screen, for rendered previews.
    func showPreview(_ sample: BannerRequest) { request = sample }

    func accept() { perform(acceptAction) }
    func decline() { perform(declineAction) }

    private func perform(_ action: String?) {
        guard let element, let action else { return }
        AXUIElementPerformAction(element, action as CFString)
        clear()
    }

    private func clear() {
        element = nil
        acceptAction = nil
        declineAction = nil
        if request != nil { request = nil }
        restoreHiddenWindow()
    }

    // MARK: Reading Notification Center

    private var sampleUntil = Date.distantPast
    private var ignoredRequestID: String?

    private func scan() {
        if Date() < sampleUntil { return }
        guard AXIsProcessTrusted(),
              let app = NSRunningApplication.runningApplications(
                withBundleIdentifier: "com.apple.notificationcenterui").first else {
            ignoredRequestID = nil
            clear()
            return
        }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        var found: (AXUIElement, String, String, [String])?
        var bannerWindow: AXUIElement?
        for window in children(of: root, attribute: kAXWindowsAttribute) {
            if let match = findBanner(in: window, depth: 0) {
                found = match
                bannerWindow = window
                break
            }
        }
        guard let (banner, accept, decline, texts) = found else {
            ignoredRequestID = nil
            clear()
            return
        }
        // Give every banner back to Notification Center after 30 seconds.
        if let hiddenSince, Date().timeIntervalSince(hiddenSince) > 30 {
            ignoredRequestID = request?.id
            clear()
            return
        }
        let id = texts.joined(separator: "|")
        guard id != ignoredRequestID,
              let kind = Self.kind(of: texts),
              let bannerWindow,
              // Never both at once: Ledge only takes over once Apple's own
              // banner is out of sight. If macOS won't let it move, Apple's
              // banner stays and Ledge shows nothing.
              hide(bannerWindow) else {
            clear()
            return
        }
        let title: String
        let subtitle: String
        var file = ""
        switch kind {
        case .airDrop:
            title = "AirDrop"
            let offer = Self.airDropOffer(texts)
            subtitle = offer.sender.isEmpty ? "" : "From \(offer.sender)"
            file = offer.file
        case .call:
            title = texts.first ?? "Incoming call"
            subtitle = texts.dropFirst().first ?? ""
        }
        let next = BannerRequest(id: id, kind: kind,
                                 title: title, subtitle: subtitle, file: file)
        element = banner
        acceptAction = accept
        declineAction = decline
        if request != next { request = next }
    }

    /// Notification Center draws every banner in one full-screen window, so
    /// hiding the request hides all banners. Its place is remembered and it
    /// goes back the moment the request ends, and when Ledge quits.
    private var hiddenWindow: AXUIElement?
    private var hiddenWindowOrigin = CGPoint.zero
    private var hiddenSince: Date?

    func restoreHiddenWindow() {
        guard let window = hiddenWindow else { return }
        var origin = hiddenWindowOrigin
        if let value = AXValueCreate(.cgPoint, &origin) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
        }
        hiddenWindow = nil
        hiddenSince = nil
    }

    private func restoreIfLeftHidden() {
        guard AXIsProcessTrusted(),
              let app = NSRunningApplication.runningApplications(
                withBundleIdentifier: "com.apple.notificationcenterui").first else { return }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        for window in children(of: root, attribute: kAXWindowsAttribute) {
            guard let point = position(of: window), point.y <= Self.hiddenY + 1 else { continue }
            var origin = CGPoint.zero
            if let value = AXValueCreate(.cgPoint, &origin) {
                AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
            }
        }
    }

    private func position(of window: AXUIElement) -> CGPoint? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        AXValueGetValue(value as! AXValue, .cgPoint, &point)
        return point
    }

    /// Moves Apple's banner above the top of the screen, where it keeps
    /// working (its actions still answer) but can't be seen. True once it is
    /// out of sight.
    private func hide(_ window: AXUIElement) -> Bool {
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &value) == .success,
           let value, CFGetTypeID(value) == AXValueGetTypeID() {
            var point = CGPoint.zero
            AXValueGetValue(value as! AXValue, .cgPoint, &point)
            if point.y <= Self.hiddenY + 1 { return true }
            hiddenWindowOrigin = point
        }
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(window, kAXPositionAttribute as CFString, &settable) == .success,
              settable.boolValue else { return false }
        var target = CGPoint(x: 0, y: Self.hiddenY)
        guard let position = AXValueCreate(.cgPoint, &target),
              AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position) == .success
        else { return false }
        // Check it really moved; some windows accept the call and stay put.
        var moved: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &moved) == .success,
              let moved, CFGetTypeID(moved) == AXValueGetTypeID() else { return false }
        var point = CGPoint.zero
        AXValueGetValue(moved as! AXValue, .cgPoint, &point)
        guard point.y <= Self.hiddenY + 1 else { return false }
        hiddenWindow = window
        hiddenSince = Date()
        return true
    }

    private static let hiddenY: CGFloat = -10_000

    /// A banner is any element offering both an Accept and a Decline action.
    private func findBanner(in element: AXUIElement, depth: Int) -> (AXUIElement, String, String, [String])? {
        guard depth < 12 else { return nil }
        var names: CFArray?
        if AXUIElementCopyActionNames(element, &names) == .success,
           let actions = names as? [String],
           let accept = actions.first(where: { Self.actionTitle($0) == "accept" }),
           let decline = actions.first(where: { Self.actionTitle($0) == "decline" }) {
            return (element, accept, decline, texts(in: element, depth: 0))
        }
        for child in children(of: element, attribute: kAXChildrenAttribute) {
            if let match = findBanner(in: child, depth: depth + 1) { return match }
        }
        return nil
    }

    /// Custom actions read "Name:Accept\nTarget:…"; plain ones are just the name.
    nonisolated static func actionTitle(_ action: String) -> String {
        let line = action.split(separator: "\n").first.map(String.init) ?? action
        let name = line.hasPrefix("Name:") ? String(line.dropFirst(5)) : line
        return name.trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// Who is sending and what, from an AirDrop banner's text, which reads
    /// like `Aixa Rodriguez would like to share “Portfolio.pdf”.`
    nonisolated static func airDropOffer(_ texts: [String]) -> (sender: String, file: String) {
        let body = texts.first(where: { $0.localizedCaseInsensitiveContains("share") })
            ?? texts.first(where: { !$0.localizedCaseInsensitiveContains("airdrop") }) ?? ""
        guard let share = body.range(of: " would like to share ", options: .caseInsensitive)
                ?? body.range(of: " wants to share ", options: .caseInsensitive) else {
            return (body.replacingOccurrences(of: "From ", with: ""), "")
        }
        let sender = String(body[..<share.lowerBound])
        var file = String(body[share.upperBound...])
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        let quotes = CharacterSet(charactersIn: "\"“”'‘’")
        file = file.trimmingCharacters(in: quotes)
        // "with you" and similar tails, after a quoted name.
        if let close = file.firstIndex(where: { "\"”’".contains($0) }) { file = String(file[..<close]) }
        return (sender, file)
    }

    /// Calendar invitations offer Accept and Decline too, so only AirDrop and
    /// call banners are taken.
    nonisolated static func kind(of texts: [String]) -> BannerRequest.Kind? {
        let joined = texts.joined(separator: " ").lowercased()
        if joined.contains("airdrop") { return .airDrop }
        let invitationWords = ["invitation", "invited", "invite", "event"]
        if invitationWords.contains(where: { joined.contains($0) }) { return nil }
        let callPhrases = ["facetime", "is calling", "incoming call", "call from",
                           "audio call", "video call", "phone call", "iphone"]
        if callPhrases.contains(where: { joined.contains($0) }) { return .call }
        return nil
    }

    private func texts(in element: AXUIElement, depth: Int) -> [String] {
        guard depth < 10 else { return [] }
        var result: [String] = []
        if role(of: element) == kAXStaticTextRole as String,
           let value = string(element, kAXValueAttribute), !value.isEmpty {
            result.append(value)
        }
        for child in children(of: element, attribute: kAXChildrenAttribute) {
            result += texts(in: child, depth: depth + 1)
        }
        if result.isEmpty, depth == 0, let description = string(element, kAXDescriptionAttribute) {
            // Some banners carry their text only as one description.
            result = description.components(separatedBy: ", ").filter { !$0.isEmpty }
        }
        return result
    }

    private func children(of element: AXUIElement, attribute: String) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }

    private func role(of element: AXUIElement) -> String? { string(element, kAXRoleAttribute) }

    private func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }
}

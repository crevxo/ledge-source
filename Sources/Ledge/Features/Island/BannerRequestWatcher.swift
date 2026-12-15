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
}

/// Brings AirDrop requests and incoming calls into the island.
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
        // For previews: `defaults write com.santiago.ledge debug.request airDrop`
        // (or `call`) shows a sample request on the next launch.
        if let sample = UserDefaults.standard.string(forKey: "debug.request") {
            UserDefaults.standard.removeObject(forKey: "debug.request")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                self?.request = sample == "call"
                    ? BannerRequest(id: "sample", kind: .call, title: "Aixa Rodriguez", subtitle: "FaceTime Audio")
                    : BannerRequest(id: "sample", kind: .airDrop, title: "AirDrop", subtitle: "From Aixa Rodriguez")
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
    }

    // MARK: Reading Notification Center

    private var sampleUntil = Date.distantPast

    private func scan() {
        if Date() < sampleUntil { return }
        guard AXIsProcessTrusted(),
              let app = NSRunningApplication.runningApplications(
                withBundleIdentifier: "com.apple.notificationcenterui").first else {
            clear()
            return
        }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        var found: (AXUIElement, String, String, [String])?
        for window in children(of: root, attribute: kAXWindowsAttribute) {
            if let match = findBanner(in: window, depth: 0) {
                found = match
                break
            }
        }
        guard let (banner, accept, decline, texts) = found,
              let kind = Self.kind(of: texts) else {
            clear()
            return
        }
        let title: String
        let subtitle: String
        switch kind {
        case .airDrop:
            title = "AirDrop"
            subtitle = texts.first(where: { !$0.localizedCaseInsensitiveContains("airdrop") }) ?? ""
        case .call:
            title = texts.first ?? "Incoming call"
            subtitle = texts.dropFirst().first ?? ""
        }
        let next = BannerRequest(id: texts.joined(separator: "|"), kind: kind,
                                 title: title, subtitle: subtitle)
        element = banner
        acceptAction = accept
        declineAction = decline
        if request != next { request = next }
    }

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

    /// Calendar invitations offer Accept and Decline too, so only AirDrop and
    /// call banners are taken.
    nonisolated static func kind(of texts: [String]) -> BannerRequest.Kind? {
        let joined = texts.joined(separator: " ").lowercased()
        if joined.contains("airdrop") { return .airDrop }
        let callWords = ["facetime", "call", "audio", "video", "phone", "iphone"]
        if callWords.contains(where: { joined.contains($0) }) { return .call }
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

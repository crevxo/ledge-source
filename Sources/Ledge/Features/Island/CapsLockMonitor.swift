import AppKit
import Combine

/// Caps Lock is the Mac's nearest thing to the iPhone's silent switch: a
/// hardware toggle whose state is otherwise easy to miss.
@MainActor
final class CapsLockMonitor: ObservableObject {
    static let shared = CapsLockMonitor()

    @Published private(set) var isOn = NSEvent.modifierFlags.contains(.capsLock)
    let changes = PassthroughSubject<Bool, Never>()

    private var globalMonitor: Any?
    private var localMonitor: Any?

    private init() {}

    func start() {
        guard globalMonitor == nil else { return }
        isOn = NSEvent.modifierFlags.contains(.capsLock)
        // Other apps' key events need Accessibility, which Ledge already holds
        // for the media keys; the local monitor covers Ledge's own windows.
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            MainActor.assumeIsolated { self?.update(event.modifierFlags) }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            MainActor.assumeIsolated { self?.update(event.modifierFlags) }
            return event
        }
    }

    func stop() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        globalMonitor = nil
        localMonitor = nil
    }

    private func update(_ flags: NSEvent.ModifierFlags) {
        let on = flags.contains(.capsLock)
        guard on != isOn else { return }
        isOn = on
        changes.send(on)
    }
}

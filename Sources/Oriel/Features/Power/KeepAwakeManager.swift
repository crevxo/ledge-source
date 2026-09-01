import Foundation
import IOKit.pwr_mgt
import SwiftUI

@MainActor
final class KeepAwakeManager: ObservableObject {
    static let shared = KeepAwakeManager()

    @Published private(set) var isActive = false
    @Published private(set) var endsAt: Date?
    @Published private(set) var lastResult = ""

    private var assertionID = IOPMAssertionID(0)
    private var expiryTimer: Timer?

    private init() {}

    func start(for duration: TimeInterval? = nil) {
        stop(report: false)
        let timeout = max(0, duration ?? 0)
        var newID = IOPMAssertionID(0)
        let status = IOPMAssertionCreateWithDescription(
            kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
            "Lunette Keep Awake" as CFString,
            "User enabled Keep Awake from Lunette." as CFString,
            "Lunette is keeping this Mac awake." as CFString,
            nil,
            timeout,
            kIOPMAssertionTimeoutActionRelease as CFString,
            &newID
        )
        guard status == kIOReturnSuccess else {
            lastResult = "Keep Awake did not start (IOKit error \(status))."
            return
        }
        assertionID = newID
        isActive = true
        endsAt = duration.map { Date().addingTimeInterval($0) }
        lastResult = duration == nil ? "Keeping the Mac awake until turned off." : "Keep Awake started."
        if let endsAt {
            expiryTimer = Timer.scheduledTimer(withTimeInterval: max(1, endsAt.timeIntervalSinceNow), repeats: false) { [weak self] _ in
                Task { @MainActor in self?.finishExpired() }
            }
        }
    }

    func stop() { stop(report: true) }

    private func stop(report: Bool) {
        expiryTimer?.invalidate()
        expiryTimer = nil
        if assertionID != 0 {
            let status = IOPMAssertionRelease(assertionID)
            if report {
                lastResult = status == kIOReturnSuccess
                    ? "Keep Awake is off."
                    : "Keep Awake release returned IOKit error \(status)."
            }
        }
        assertionID = 0
        isActive = false
        endsAt = nil
    }

    private func finishExpired() {
        assertionID = 0 // IOKit released it at the configured timeout.
        isActive = false
        endsAt = nil
        expiryTimer = nil
        lastResult = "Keep Awake ended at its verified timeout."
    }
}

struct KeepAwakeView: View {
    @ObservedObject private var manager = KeepAwakeManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(manager.isActive ? "Mac stays awake" : "Keep Awake", systemImage: manager.isActive ? "cup.and.saucer.fill" : "cup.and.saucer")
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                if manager.isActive {
                    Button("Turn Off") { manager.stop() }
                        .buttonStyle(.borderedProminent)
                }
            }
            if !manager.isActive {
                HStack(spacing: 8) {
                    Button("30 min") { manager.start(for: 30 * 60) }
                    Button("1 hour") { manager.start(for: 60 * 60) }
                    Button("Until turned off") { manager.start() }
                }
                .buttonStyle(.bordered)
            } else if let endsAt = manager.endsAt {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text("Ends in \(Self.duration(max(0, endsAt.timeIntervalSinceNow)))")
                        .monospacedDigit()
                }
            }
            if !manager.lastResult.isEmpty {
                Text(manager.lastResult).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
    }

    private static func duration(_ value: TimeInterval) -> String {
        let seconds = Int(value.rounded(.up))
        return String(format: "%d:%02d:%02d", seconds / 3600, (seconds / 60) % 60, seconds % 60)
    }
}

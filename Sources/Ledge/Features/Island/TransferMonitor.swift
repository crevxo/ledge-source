import AppKit
import Combine

/// A file arriving on this Mac: a browser download, an AirDrop, a Finder copy.
struct FileTransfer: Equatable, Identifiable {
    enum Kind: Equatable {
        case download
        case airDrop
        case copy
    }

    let id: ObjectIdentifier
    let kind: Kind
    let name: String
    let fileURL: URL?
    var fractionCompleted: Double
    var completedBytes: Int64
    var totalBytes: Int64
    var secondsRemaining: TimeInterval?
}

/// Follows transfers into Downloads by subscribing to the progress other apps
/// publish for files there. Safari, Finder and AirDrop all publish; apps that
/// write the file without publishing progress (Chrome among them) are simply
/// not seen.
@MainActor
final class TransferMonitor: ObservableObject {
    static let shared = TransferMonitor()

    @Published private(set) var transfers: [FileTransfer] = []

    /// Sample transfers for the offscreen preview renderer.
    func showPreview(_ sample: [FileTransfer]) { transfers = sample }
    /// A transfer that ran to completion, for the "done" alert.
    let completions = PassthroughSubject<FileTransfer, Never>()

    private var subscriptionID: UUID?
    private var subscriber: Any?
    private var tracked: [ObjectIdentifier: Tracked] = [:]
    private var publishScheduled = false

    private final class Tracked {
        let progress: Progress
        var observations: [NSKeyValueObservation] = []
        init(progress: Progress) { self.progress = progress }
    }

    private init() {}

    func start() {
        guard subscriber == nil,
              let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        else { return }
        let subscription = UUID()
        subscriptionID = subscription
        subscriber = Progress.addSubscriber(forFileURL: downloads) { [weak self] progress in
            // Called on an arbitrary queue; the returned block runs when the
            // publisher unpublishes, which is how completion is learned.
            DispatchQueue.main.async { [weak self] in
                guard self?.subscriptionID == subscription else { return }
                self?.track(progress)
            }
            return { [weak self] in
                DispatchQueue.main.async { [weak self] in
                    guard self?.subscriptionID == subscription else { return }
                    self?.untrack(progress)
                }
            }
        }
    }

    func stop() {
        guard subscriber != nil else { return }
        subscriptionID = nil
        if let subscriber { Progress.removeSubscriber(subscriber) }
        subscriber = nil
        tracked.values.forEach { $0.observations.forEach { $0.invalidate() } }
        tracked.removeAll()
        transfers = []
    }

    private func track(_ progress: Progress) {
        let id = ObjectIdentifier(progress)
        guard tracked[id] == nil else { return }
        let entry = Tracked(progress: progress)
        let changed: (Progress) -> Void = { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.schedulePublish() }
        }
        entry.observations = [
            progress.observe(\.fractionCompleted) { progress, _ in changed(progress) },
            progress.observe(\.completedUnitCount) { progress, _ in changed(progress) },
        ]
        tracked[id] = entry
        schedulePublish()
    }

    nonisolated static func completed(_ progress: Progress) -> Bool {
        !progress.isCancelled && (progress.isFinished || progress.fractionCompleted >= 1)
    }

    private func untrack(_ progress: Progress) {
        let id = ObjectIdentifier(progress)
        guard let entry = tracked.removeValue(forKey: id) else { return }
        entry.observations.forEach { $0.invalidate() }
        let snapshot = Self.snapshot(of: progress)
        if Self.completed(progress) {
            completions.send(snapshot)
        }
        schedulePublish()
    }

    /// Progress can tick hundreds of times a second on a fast transfer. The
    /// island only needs to move smoothly, so updates are coalesced to ten a
    /// second.
    private func schedulePublish() {
        guard !publishScheduled else { return }
        publishScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self else { return }
            self.publishScheduled = false
            let next = self.tracked.values
                .map { Self.snapshot(of: $0.progress) }
                .sorted { $0.name < $1.name }
            if next != self.transfers { self.transfers = next }
        }
    }

    private static func snapshot(of progress: Progress) -> FileTransfer {
        let url = progress.fileURL ?? progress.userInfo[.fileURLKey] as? URL
        let kind: FileTransfer.Kind
        switch progress.fileOperationKind {
        case .some(.receiving): kind = .airDrop
        case .some(.copying), .some(.duplicating): kind = .copy
        default: kind = .download
        }
        return FileTransfer(
            id: ObjectIdentifier(progress),
            kind: kind,
            name: url.map { Self.displayName(for: $0) } ?? progress.localizedDescription ?? "File",
            fileURL: url,
            fractionCompleted: min(1, max(0, progress.fractionCompleted)),
            completedBytes: progress.completedUnitCount,
            totalBytes: progress.totalUnitCount,
            secondsRemaining: progress.estimatedTimeRemaining.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        )
    }

    /// Safari writes into a `.download` bundle until the file is complete.
    private static func displayName(for url: URL) -> String {
        url.pathExtension == "download" ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent
    }
}

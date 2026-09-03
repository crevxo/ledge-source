import AppKit
import Foundation

/// Event-driven folder intake. It owns no polling timer and no watcher while disabled.
@MainActor
final class ShelfAutomationManager {
    static let shared = ShelfAutomationManager()

    private struct Watch {
        let directory: URL
        let screenshotsOnly: Bool
        let handle: FileHandle
        let source: DispatchSourceFileSystemObject
        var knownPaths: Set<String>
    }

    private var watches: [Watch] = []
    private var scanTask: Task<Void, Never>?
    private init() {}

    func configure(screenshots: Bool, downloads: Bool) {
        let desired = (screenshots ? 1 : 0) + (downloads ? 2 : 0)
        let current = watches.reduce(0) { $0 + ($1.screenshotsOnly ? 1 : 2) }
        guard desired != current else { return }
        stop()
        if screenshots {
            addWatch(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop"), screenshotsOnly: true)
        }
        if downloads {
            addWatch(FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                     ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads"), screenshotsOnly: false)
        }
    }

    func stop() {
        scanTask?.cancel()
        scanTask = nil
        for watch in watches { watch.source.cancel() }
        watches.removeAll()
    }

    private func addWatch(_ directory: URL, screenshotsOnly: Bool) {
        guard let handle = try? FileHandle(forReadingFrom: directory) else { return }
        let known = eligibleFiles(in: directory, screenshotsOnly: screenshotsOnly)
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: handle.fileDescriptor,
            eventMask: [.write, .rename],
            queue: .main
        )
        source.setEventHandler { [weak self] in self?.scheduleScan() }
        source.setCancelHandler { try? handle.close() }
        watches.append(Watch(directory: directory, screenshotsOnly: screenshotsOnly, handle: handle, source: source, knownPaths: Set(known.map(\.path))))
        source.resume()
    }

    private func scheduleScan() {
        scanTask?.cancel()
        scanTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.scan()
        }
    }

    private func scan() {
        for index in watches.indices {
            let watch = watches[index]
            let files = eligibleFiles(in: watch.directory, screenshotsOnly: watch.screenshotsOnly)
            let fresh = files.filter { !watch.knownPaths.contains($0.path) }
            watches[index].knownPaths = Set(files.map(\.path))
            for file in fresh.prefix(12) {
                _ = ShelfStore.shared.stashFile(at: file, move: false)
            }
        }
    }

    private func eligibleFiles(in directory: URL, screenshotsOnly: Bool) -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        let cutoff = Date().addingTimeInterval(-10 * 60)
        return files.filter { url in
            guard !["download", "crdownload", "part"].contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true,
                  (values.contentModificationDate ?? .distantPast) > cutoff else { return false }
            if !screenshotsOnly { return true }
            let name = url.lastPathComponent.lowercased()
            return name.hasPrefix("screenshot") || name.hasPrefix("screen shot")
        }
    }
}

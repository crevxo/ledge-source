import Foundation

enum AppSupport {
    /// ~/Library/Application Support/Ledge
    static let directory: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("Ledge", isDirectory: true)
    }()
}

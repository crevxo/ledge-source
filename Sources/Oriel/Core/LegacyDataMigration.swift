import Foundation

/// Preserves user state across the Oriel -> Lunette bundle rename.
/// The legacy data is copied, never deleted, so a failed migration is recoverable.
enum LegacyDataMigration {
    private static let legacyBundleIdentifier = "com.santiago.oriel"
    private static let migrationMarker = "migration.orielToLunette.v1"

    static func run() {
        migratePreferences()
        migrateApplicationSupport()
    }

    private static func migratePreferences() {
        let current = UserDefaults.standard
        guard !current.bool(forKey: migrationMarker) else { return }

        if let legacy = UserDefaults(suiteName: legacyBundleIdentifier),
           let values = legacy.persistentDomain(forName: legacyBundleIdentifier) {
            for (key, value) in values where current.object(forKey: key) == nil {
                current.set(value, forKey: key)
            }
        }

        current.set(true, forKey: migrationMarker)
    }

    private static func migrateApplicationSupport() {
        let fileManager = FileManager.default
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        let legacy = base.appendingPathComponent("Oriel", isDirectory: true)
        let current = base.appendingPathComponent("Lunette", isDirectory: true)

        guard !fileManager.fileExists(atPath: current.path),
              fileManager.fileExists(atPath: legacy.path) else { return }

        do {
            try fileManager.copyItem(at: legacy, to: current)
        } catch {
            NSLog("Lunette: legacy data migration failed; Oriel data was left untouched: %@",
                  error.localizedDescription)
        }
    }
}

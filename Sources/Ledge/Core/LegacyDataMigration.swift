import Foundation

/// Carries user state across the app's renames: Atoll -> Oriel -> Lunette -> Ledge.
///
/// Each rename changed the bundle identifier, which gives the app a fresh
/// preferences domain and a fresh Application Support directory. Legacy data is
/// copied, never deleted, so a failed migration is recoverable by hand.
enum LegacyDataMigration {
    /// Newest first: whichever is found first wins, so a user coming from
    /// Lunette does not get overwritten by staler Oriel values.
    private static let legacyBundleIdentifiers = [
        "com.santiago.lunette",
        "com.santiago.oriel",
    ]
    private static let legacySupportDirectories = ["Lunette", "Oriel"]
    private static let supportDirectory = "Ledge"
    private static let migrationMarker = "migration.ledge.v1"

    static func run() {
        migratePreferences()
        migrateApplicationSupport()
    }

    private static func migratePreferences() {
        let current = UserDefaults.standard
        guard !current.bool(forKey: migrationMarker) else { return }

        for identifier in legacyBundleIdentifiers {
            guard let legacy = UserDefaults(suiteName: identifier),
                  let values = legacy.persistentDomain(forName: identifier),
                  !values.isEmpty
            else { continue }
            for (key, value) in values where current.object(forKey: key) == nil {
                current.set(value, forKey: key)
            }
            break
        }

        current.set(true, forKey: migrationMarker)
    }

    private static func migrateApplicationSupport() {
        let fileManager = FileManager.default
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        let current = base.appendingPathComponent(supportDirectory, isDirectory: true)
        guard !fileManager.fileExists(atPath: current.path) else { return }

        for name in legacySupportDirectories {
            let legacy = base.appendingPathComponent(name, isDirectory: true)
            guard fileManager.fileExists(atPath: legacy.path) else { continue }
            do {
                try fileManager.copyItem(at: legacy, to: current)
            } catch {
                NSLog("Ledge: legacy data migration failed; %@ was left untouched: %@",
                      name, error.localizedDescription)
            }
            return
        }
    }
}

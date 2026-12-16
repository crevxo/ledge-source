import AppKit

@main
@MainActor
enum LedgeApp {
    private static let delegate = AppDelegate()

    static func main() {
        if UpdateInstaller.runHelperIfRequested() { return }
        let defaults = UserDefaults.standard
        let existing = defaults.bool(forKey: "migration.ledge.v1")
        LegacyDataMigration.run()
        if !CommandLine.arguments.contains(where: { $0.hasPrefix("--render-") || $0.contains("snapshot") }) {
            delegate.showQuickStartAtLaunch = FirstLaunch.prepare(defaults,
                existingInstall: existing || defaults.object(forKey: "updates.lastAutomaticCheck") != nil)
        }
        let app = NSApplication.shared
        app.delegate = delegate
        app.run()
    }
}

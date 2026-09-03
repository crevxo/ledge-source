import AppKit

@main
@MainActor
enum LedgeApp {
    private static let delegate = AppDelegate()

    static func main() {
        if UpdateInstaller.runHelperIfRequested() { return }
        LegacyDataMigration.run()
        let app = NSApplication.shared
        app.delegate = delegate
        app.run()
    }
}

import Foundation

enum FirstLaunch {
    static let marker = "setup.quickStartSeen"
    // These were implicit defaults through 2.2.8. Write only missing values
    // on upgrade, before any @AppStorage property is initialized.
    static let previousDefaults = ["media.realAudioWaveform", "island.requests", "island.capsLock", "mediaLiveActivity"]

    static func prepare(_ defaults: UserDefaults, existingInstall: Bool) -> Bool {
        guard !defaults.bool(forKey: marker) else { return false }
        if existingInstall {
            for key in previousDefaults where defaults.object(forKey: key) == nil {
                defaults.set(true, forKey: key)
            }
        }
        defaults.set(true, forKey: marker)
        return !existingInstall
    }
}

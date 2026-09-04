import Foundation

enum AppMetadata {
    static let version = Bundle.main.object(
        forInfoDictionaryKey: "CFBundleShortVersionString"
    ) as? String ?? "development"

    static let userAgent = "Ledge/\(version) (https://github.com/crevxo/ledge)"
}

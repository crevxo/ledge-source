import AppKit
import CryptoKit
import Foundation
import Security

struct LedgeRelease: Sendable {
    let version: String
    let pageURL: URL
    let assetName: String?
    let assetURL: URL?
    let assetDigest: String?
}

@MainActor
final class UpdateManager: ObservableObject {
    static let shared = UpdateManager()

    @Published private(set) var statusText = "Updates have not been checked."
    @Published private(set) var isBusy = false
    @Published private(set) var availableRelease: LedgeRelease?

    var installedVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
    }

    var installedBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
    }

    var repositoryName: String { "\(repositoryOwner)/\(repository)" }

    var canInstall: Bool {
        guard let release = availableRelease else { return false }
        return release.assetURL != nil && release.assetDigest?.hasPrefix("sha256:") == true
    }

    private var repositoryOwner: String {
        Bundle.main.object(forInfoDictionaryKey: "LedgeGitHubOwner") as? String ?? ""
    }

    private var repository: String {
        Bundle.main.object(forInfoDictionaryKey: "LedgeGitHubRepository") as? String ?? ""
    }

    private init() {}

    func checkAutomaticallyIfNeeded() {
        let key = "updates.lastAutomaticCheck"
        let lastCheck = UserDefaults.standard.object(forKey: key) as? Date ?? .distantPast
        guard Date().timeIntervalSince(lastCheck) >= 24 * 60 * 60 else { return }
        Task {
            await checkForUpdates()
            // Record the attempt, not just a success. Otherwise one launch
            // while offline means retrying on every launch thereafter instead
            // of honouring the daily interval.
            UserDefaults.standard.set(Date(), forKey: key)
        }
    }

    @discardableResult
    func checkForUpdates() async -> Bool {
        guard !isBusy else { return false }
        availableRelease = nil
        isBusy = true
        statusText = "Checking GitHub Releases…"
        defer { isBusy = false }

        do {
            let release = try await fetchLatestRelease()
            guard Self.compareVersions(release.version, installedVersion) == .orderedDescending else {
                statusText = "Ledge \(installedVersion) is current."
                return true
            }

            availableRelease = release
            if release.assetURL == nil {
                statusText = "Ledge \(release.version) is available, but the release has no Ledge DMG."
            } else if release.assetDigest?.hasPrefix("sha256:") != true {
                statusText = "Ledge \(release.version) is available, but its DMG has no SHA-256 digest. Automatic installation is blocked."
            } else {
                statusText = "Ledge \(release.version) is available."
            }
            return true
        } catch {
            statusText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return false
        }
    }

    func installAvailableUpdate() async {
        guard !isBusy,
              let release = availableRelease,
              let assetURL = release.assetURL,
              let expectedDigest = release.assetDigest,
              expectedDigest.hasPrefix("sha256:") else { return }

        isBusy = true
        statusText = "Downloading \(release.assetName ?? "Ledge update")…"
        do {
            var request = URLRequest(url: assetURL)
            request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
            let (downloadedURL, response) = try await URLSession.shared.download(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw UpdateError.downloadFailed
            }

            statusText = "Verifying the download…"
            let stagedApp = try await Task.detached(priority: .userInitiated) {
                try UpdateInstaller.stage(
                    dmgURL: downloadedURL,
                    expectedDigest: expectedDigest,
                    expectedVersion: release.version
                )
            }.value

            statusText = "Installing Ledge \(release.version)…"
            try UpdateInstaller.launchHelper(stagedApp: stagedApp)
            NSApp.terminate(nil)
        } catch {
            statusText = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            isBusy = false
        }
    }

    func openReleasePage() {
        guard let url = availableRelease?.pageURL else { return }
        NSWorkspace.shared.open(url)
    }

    private func fetchLatestRelease() async throws -> LedgeRelease {
        guard !repositoryOwner.isEmpty, !repository.isEmpty else {
            throw UpdateError.feedNotConfigured
        }
        guard let url = URL(string: "https://api.github.com/repos/\(repositoryOwner)/\(repository)/releases/latest") else {
            throw UpdateError.feedNotConfigured
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Ledge/\(installedVersion)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw UpdateError.invalidResponse }
        if http.statusCode == 404 { throw UpdateError.noPublishedRelease(repositoryName) }
        guard (200..<300).contains(http.statusCode) else { throw UpdateError.server(http.statusCode) }

        let payload = try JSONDecoder().decode(GitHubRelease.self, from: data)
        guard !payload.draft, !payload.prerelease,
              let pageURL = URL(string: payload.htmlURL) else {
            throw UpdateError.invalidResponse
        }
        let version = Self.normalizedVersion(payload.tagName)
        guard !version.isEmpty else { throw UpdateError.invalidResponse }
        let asset = payload.assets.first {
            $0.name.lowercased().hasSuffix(".dmg") && $0.name.lowercased().contains("ledge")
        }
        return LedgeRelease(
            version: version,
            pageURL: pageURL,
            assetName: asset?.name,
            assetURL: asset.flatMap { URL(string: $0.browserDownloadURL) },
            assetDigest: asset?.digest
        )
    }

    nonisolated static func normalizedVersion(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.lowercased().hasPrefix("v") ? String(trimmed.dropFirst()) : trimmed
    }

    nonisolated static func compareVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        normalizedVersion(lhs).compare(normalizedVersion(rhs), options: [.numeric, .caseInsensitive])
    }
}

private struct GitHubRelease: Decodable {
    struct Asset: Decodable {
        let name: String
        let browserDownloadURL: String
        let digest: String?

        enum CodingKeys: String, CodingKey {
            case name, digest
            case browserDownloadURL = "browser_download_url"
        }
    }

    let tagName: String
    let htmlURL: String
    let draft: Bool
    let prerelease: Bool
    let assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case draft, prerelease, assets
        case tagName = "tag_name"
        case htmlURL = "html_url"
    }
}

enum UpdateError: LocalizedError {
    case feedNotConfigured
    case noPublishedRelease(String)
    case server(Int)
    case invalidResponse
    case downloadFailed
    case missingDigest
    case digestMismatch
    case mountFailed
    case appMissing
    case invalidBundle
    case invalidSignature
    case publisherMismatch
    case versionMismatch(expected: String, found: String)
    case notRunningFromApp
    case installLocationNotWritable
    case helperFailed

    var errorDescription: String? {
        switch self {
        case .feedNotConfigured: return "The update repository is not configured."
        case .noPublishedRelease(let repo): return "No published Ledge release was found at \(repo)."
        case .server(let status): return "GitHub returned HTTP \(status) while checking for updates."
        case .invalidResponse: return "GitHub returned release data Ledge could not verify."
        case .downloadFailed: return "The update download did not complete."
        case .missingDigest: return "The release asset has no SHA-256 digest. Automatic installation is blocked."
        case .digestMismatch: return "The downloaded DMG does not match GitHub's published SHA-256 digest. Nothing was installed."
        case .mountFailed: return "The downloaded DMG could not be mounted read-only. Nothing was installed."
        case .appMissing: return "The DMG does not contain Ledge.app. Nothing was installed."
        case .invalidBundle: return "The downloaded app is not com.santiago.ledge. Nothing was installed."
        case .invalidSignature: return "The downloaded app's code signature is invalid. Nothing was installed."
        case .publisherMismatch: return "The update is not signed by the same publisher as this copy of Ledge. Nothing was installed."
        case .versionMismatch(let expected, let found): return "The release says \(expected), but the app inside is \(found). Nothing was installed."
        case .notRunningFromApp: return "Automatic installation works only when Ledge is running from Ledge.app."
        case .installLocationNotWritable: return "Ledge cannot replace the installed app at its current location."
        case .helperFailed: return "Ledge could not start its update helper. Nothing was installed."
        }
    }
}

enum UpdateInstaller {
    private static let bundleIdentifier = "com.santiago.ledge"
    private static let helperFlag = "--apply-ledge-update"

    /// Staging lives in a per-update subdirectory of the temp directory.
    /// `URL.path` drops the trailing slash, so the separator is explicit here.
    private static var stagedRootPrefix: String {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("LedgeUpdate-", isDirectory: false)
            .standardizedFileURL.path
    }

    static func stage(dmgURL: URL, expectedDigest: String, expectedVersion: String) throws -> URL {
        guard expectedDigest.hasPrefix("sha256:") else { throw UpdateError.missingDigest }
        let expectedHash = String(expectedDigest.dropFirst("sha256:".count)).lowercased()
        guard try sha256(of: dmgURL) == expectedHash else { throw UpdateError.digestMismatch }

        let output = try run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-plist", dmgURL.path])
        guard let plist = try PropertyListSerialization.propertyList(from: output, format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]],
              let mountPath = entities.compactMap({ $0["mount-point"] as? String }).last else {
            throw UpdateError.mountFailed
        }
        let mountURL = URL(fileURLWithPath: mountPath, isDirectory: true)
        defer { _ = try? run("/usr/bin/hdiutil", ["detach", mountURL.path]) }

        let sourceApp = mountURL.appendingPathComponent("Ledge.app", isDirectory: true)
        guard FileManager.default.fileExists(atPath: sourceApp.path) else { throw UpdateError.appMissing }
        try validate(app: sourceApp, expectedVersion: expectedVersion)

        let stageDirectory = URL(fileURLWithPath: stagedRootPrefix + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: stageDirectory, withIntermediateDirectories: false)
        let stagedApp = stageDirectory.appendingPathComponent("Ledge.app", isDirectory: true)
        do {
            try FileManager.default.copyItem(at: sourceApp, to: stagedApp)
            try validate(app: stagedApp, expectedVersion: expectedVersion)
            return stagedApp
        } catch {
            try? FileManager.default.removeItem(at: stageDirectory)
            throw error
        }
    }

    @MainActor
    static func launchHelper(stagedApp: URL) throws {
        let installedApp = Bundle.main.bundleURL.standardizedFileURL
        guard installedApp.pathExtension == "app", installedApp.lastPathComponent == "Ledge.app",
              let executable = Bundle.main.executableURL else { throw UpdateError.notRunningFromApp }
        let parent = installedApp.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            throw UpdateError.installLocationNotWritable
        }

        let process = Process()
        process.executableURL = executable
        process.arguments = [helperFlag, stagedApp.path, installedApp.path, String(ProcessInfo.processInfo.processIdentifier)]
        do {
            try process.run()
        } catch {
            throw UpdateError.helperFailed
        }
    }

    static func runHelperIfRequested() -> Bool {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flagIndex = arguments.firstIndex(of: helperFlag) else { return false }
        let values = arguments.dropFirst(flagIndex + 1)
        guard values.count == 3,
              let stagedPath = values.first,
              let installedPath = values.dropFirst().first,
              let pidString = values.last,
              let parentPID = pid_t(pidString) else { return true }

        let stagedApp = URL(fileURLWithPath: stagedPath).standardizedFileURL
        let installedApp = URL(fileURLWithPath: installedPath).standardizedFileURL
        let actualBundle = Bundle.main.bundleURL.standardizedFileURL
        guard installedApp == actualBundle,
              installedApp.lastPathComponent == "Ledge.app",
              stagedApp.lastPathComponent == "Ledge.app",
              stagedApp.path.hasPrefix(stagedRootPrefix) else {
            return true
        }

        for _ in 0..<200 where kill(parentPID, 0) == 0 { usleep(50_000) }
        let parent = installedApp.deletingLastPathComponent()
        let backup = parent.appendingPathComponent(".Ledge-update-backup-\(UUID().uuidString).app")

        do {
            let stagedVersion = try bundleVersion(at: stagedApp)
            try validate(app: stagedApp, expectedVersion: stagedVersion)
            try FileManager.default.moveItem(at: installedApp, to: backup)
            do {
                try FileManager.default.moveItem(at: stagedApp, to: installedApp)
                try validate(app: installedApp, expectedVersion: stagedVersion, trustedApp: backup)
                let openResult = try run("/usr/bin/open", [installedApp.path])
                _ = openResult
                try? FileManager.default.removeItem(at: backup)
                try? FileManager.default.removeItem(at: stagedApp.deletingLastPathComponent())
            } catch {
                try? FileManager.default.removeItem(at: installedApp)
                try? FileManager.default.moveItem(at: backup, to: installedApp)
                _ = try? run("/usr/bin/open", [installedApp.path])
            }
        } catch {
            _ = try? run("/usr/bin/open", [installedApp.path])
        }
        return true
    }

    private static func validate(app: URL, expectedVersion: String,
                                 trustedApp: URL = Bundle.main.bundleURL) throws {
        guard let bundle = Bundle(url: app), bundle.bundleIdentifier == bundleIdentifier else {
            throw UpdateError.invalidBundle
        }
        let foundVersion = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        guard UpdateManager.compareVersions(foundVersion, expectedVersion) == .orderedSame else {
            throw UpdateError.versionMismatch(expected: expectedVersion, found: foundVersion)
        }
        _ = try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path], mapFailureTo: UpdateError.invalidSignature)
        // A valid signature alone proves only that *someone* signed the app.
        // Require the current installed app's designated requirement as well;
        // this pins the publisher (or the exact hash for an ad-hoc build).
        var trustedCode: SecStaticCode?
        var candidateCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(trustedApp as CFURL, [], &trustedCode) == errSecSuccess,
              let trustedCode,
              SecStaticCodeCreateWithPath(app as CFURL, [], &candidateCode) == errSecSuccess,
              let candidateCode else { throw UpdateError.publisherMismatch }
        var requirement: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(trustedCode, [], &requirement) == errSecSuccess,
              let requirement,
              SecStaticCodeCheckValidity(candidateCode, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess
        else { throw UpdateError.publisherMismatch }
    }

    private static func bundleVersion(at app: URL) throws -> String {
        guard let bundle = Bundle(url: app), bundle.bundleIdentifier == bundleIdentifier,
              let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else {
            throw UpdateError.invalidBundle
        }
        return version
    }

    private static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let data = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if data.isEmpty { break }
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    @discardableResult
    private static func run(_ executable: String, _ arguments: [String], mapFailureTo mappedError: Error? = nil) throws -> Data {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        // Drain stdout while the child is running. Waiting first can deadlock
        // if a command fills the pipe's finite kernel buffer.
        let outputData = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            if let mappedError { throw mappedError }
            throw UpdateError.helperFailed
        }
        return outputData
    }
}

import AppKit
import CryptoKit
import SwiftUI

enum ClipboardKind: String, Codable, CaseIterable {
    case text, link, image, color, code

    var icon: String {
        switch self {
        case .text: return "text.alignleft"
        case .link: return "link"
        case .image: return "photo"
        case .color: return "paintpalette"
        case .code: return "chevron.left.forwardslash.chevron.right"
        }
    }
}

struct ClipboardEntry: Identifiable, Codable, Equatable {
    let id: UUID
    let kind: ClipboardKind
    let text: String
    let imageFilename: String?
    let createdAt: Date
    var isPinned: Bool
    let digest: String
}

@MainActor
final class ClipboardStore: ObservableObject {
    static let shared = ClipboardStore()

    @Published private(set) var entries: [ClipboardEntry] = []
    @Published private(set) var isMonitoring = false
    @Published var searchText = ""
    @Published private(set) var lastResult = "Clipboard history is off."

    @AppStorage("clipboard.maxItems") var maxItems = 100
    @AppStorage("clipboard.sensitiveGuard") var sensitiveGuard = true

    private var timer: Timer?
    private var lastChangeCount = NSPasteboard.general.changeCount
    private let fileManager = FileManager.default
    private var activationObserver: NSObjectProtocol?
    /// Bundle identifiers seen frontmost recently. The poll runs up to one
    /// interval after the copy, by which time the user may already have
    /// switched apps, so the app that was frontmost when the copy happened
    /// must still be able to veto the capture.
    private var recentFrontmost: [(id: String, at: Date)] = []
    /// `NSCache` rather than a dictionary: history holds up to 500 items and
    /// screenshots are the common case, so an unbounded map would pin every
    /// bitmap the user ever scrolled past. This also evicts under memory
    /// pressure, which matters on a 8 GB machine.
    private let imageCache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 40
        return cache
    }()

    private init() { load() }

    var filteredEntries: [ClipboardEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return entries }
        return entries.filter {
            $0.text.localizedCaseInsensitiveContains(query) || $0.kind.rawValue.localizedCaseInsensitiveContains(query)
        }
    }

    func start() {
        guard !isMonitoring else { return }
        lastChangeCount = NSPasteboard.general.changeCount
        noteFrontmostApplication()
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let bundleID = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            MainActor.assumeIsolated { self?.noteFrontmost(bundleID) }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        timer?.tolerance = 0.1
        isMonitoring = true
        lastResult = "Clipboard history is monitoring locally."
    }

    func stop() {
        guard isMonitoring else { return }
        timer?.invalidate()
        timer = nil
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
        }
        activationObserver = nil
        recentFrontmost.removeAll()
        isMonitoring = false
        lastResult = "Clipboard history is paused."
    }

    func togglePin(_ entry: ClipboardEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[index].isPinned.toggle()
        sortAndSave()
    }

    func copy(_ entry: ClipboardEntry) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let wrote: Bool
        if entry.kind == .image, let filename = entry.imageFilename,
           let image = NSImage(contentsOf: Self.assetsDirectory.appendingPathComponent(filename)) {
            wrote = pasteboard.writeObjects([image])
        } else {
            wrote = pasteboard.setString(entry.text, forType: .string)
        }
        lastChangeCount = pasteboard.changeCount
        lastResult = wrote ? "Copied the selected clipboard item." : "macOS did not accept the clipboard item."
    }

    func delete(_ entry: ClipboardEntry) {
        entries.removeAll { $0.id == entry.id }
        discardImage(entry.imageFilename)
        save()
    }

    func clearUnpinned() {
        let removed = entries.filter { !$0.isPinned }
        for entry in removed { discardImage(entry.imageFilename) }
        entries.removeAll { !$0.isPinned }
        save()
        lastResult = "Removed \(removed.count) unpinned clipboard item\(removed.count == 1 ? "" : "s")."
    }

    /// Decoded once per file. SwiftUI re-renders this list on every capture and
    /// on every keystroke in the search field, so re-reading the PNGs from disk
    /// each time would put multi-megabyte decodes on the main thread.
    func image(for entry: ClipboardEntry) -> NSImage? {
        guard let filename = entry.imageFilename else { return nil }
        if let cached = imageCache.object(forKey: filename as NSString) { return cached }
        guard let image = NSImage(contentsOf: Self.assetsDirectory.appendingPathComponent(filename)) else { return nil }
        imageCache.setObject(image, forKey: filename as NSString)
        return image
    }

    private func discardImage(_ filename: String?) {
        guard let filename else { return }
        imageCache.removeObject(forKey: filename as NSString)
        try? fileManager.removeItem(at: Self.assetsDirectory.appendingPathComponent(filename))
    }

    private func poll() {
        let pasteboard = NSPasteboard.general
        guard pasteboard.changeCount != lastChangeCount else { return }
        lastChangeCount = pasteboard.changeCount
        guard !shouldSuppress(pasteboard) else {
            lastResult = "Skipped clipboard data marked sensitive or transient."
            return
        }

        if let image = NSImage(pasteboard: pasteboard),
           let tiff = image.tiffRepresentation,
           let rep = NSBitmapImageRep(data: tiff),
           let png = rep.representation(using: .png, properties: [:]) {
            insertImage(png)
            return
        }
        guard let raw = pasteboard.string(forType: .string) else { return }
        let text = String(raw.prefix(100_000))
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let kind = Self.classify(text)
        insert(ClipboardEntry(
            id: UUID(), kind: kind, text: text, imageFilename: nil,
            createdAt: Date(), isPinned: false, digest: Self.digest(Data(text.utf8))
        ))
    }

    private func noteFrontmostApplication() {
        noteFrontmost(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    }

    private func noteFrontmost(_ bundleID: String?) {
        let cutoff = Date().addingTimeInterval(-Self.frontmostMemory)
        recentFrontmost.removeAll { $0.at < cutoff }
        guard let bundleID else { return }
        recentFrontmost.append((bundleID, Date()))
    }

    private func shouldSuppress(_ pasteboard: NSPasteboard) -> Bool {
        guard sensitiveGuard else { return false }
        let suspicious = ["concealed", "transient", "password", "autogenerated"]
        if (pasteboard.types ?? []).contains(where: { type in suspicious.contains { type.rawValue.lowercased().contains($0) } }) {
            return true
        }
        noteFrontmostApplication()
        let cutoff = Date().addingTimeInterval(-Self.frontmostMemory)
        return recentFrontmost.contains { $0.at >= cutoff && Self.excludedApps.contains($0.id) }
    }

    /// How far back a frontmost app can still veto a capture. It must exceed
    /// the poll interval so a copy followed by an immediate app switch is
    /// still attributed to the app the copy came from.
    private static let frontmostMemory: TimeInterval = 2.5

    private static let excludedApps: Set<String> = [
        "com.1password.1password", "com.1password.1password7", "com.agilebits.onepassword7",
        "com.agilebits.onepassword", "com.bitwarden.desktop", "com.lastpass.LastPass",
        "com.dashlane.Dashlane", "org.keepassxc.keepassxc", "com.apple.keychainaccess",
        "in.sinew.Enpass-Desktop", "com.nordpass.macos", "com.proton.pass.electron",
    ]

    private func insertImage(_ data: Data) {
        let digest = Self.digest(data)
        guard entries.first?.digest != digest else { return }
        do {
            try fileManager.createDirectory(at: Self.assetsDirectory, withIntermediateDirectories: true)
            let filename = "\(UUID().uuidString).png"
            try data.write(to: Self.assetsDirectory.appendingPathComponent(filename), options: .atomic)
            insert(ClipboardEntry(
                id: UUID(), kind: .image, text: "Image", imageFilename: filename,
                createdAt: Date(), isPinned: false, digest: digest
            ))
        } catch {
            lastResult = "Clipboard image was not saved: \(error.localizedDescription)"
        }
    }

    private func insert(_ entry: ClipboardEntry) {
        if let existing = entries.firstIndex(where: { $0.digest == entry.digest }) {
            let old = entries.remove(at: existing)
            if old.imageFilename != entry.imageFilename {
                discardImage(old.imageFilename)
            }
            var refreshed = entry
            refreshed.isPinned = old.isPinned
            entries.insert(refreshed, at: 0)
        } else {
            entries.insert(entry, at: 0)
        }
        trim()
        save()
        lastResult = "Captured a local \(entry.kind.rawValue) clipboard item."
    }

    private func trim() {
        let limit = max(20, min(maxItems, 500))
        let unpinned = entries.filter { !$0.isPinned }
        guard unpinned.count > limit else { return }
        let removeIDs = Set(unpinned.dropFirst(limit).map(\.id))
        for entry in entries where removeIDs.contains(entry.id) {
            discardImage(entry.imageFilename)
        }
        entries.removeAll { removeIDs.contains($0.id) }
    }

    private func sortAndSave() {
        entries.sort {
            if $0.isPinned != $1.isPinned { return $0.isPinned }
            return $0.createdAt > $1.createdAt
        }
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: Self.storeURL) else { return }
        guard let decoded = Self.decodeEntries(data) else { return }
        entries = decoded
        trim()
    }

    nonisolated static func decodeEntries(_ data: Data) -> [ClipboardEntry]? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode([ClipboardEntry].self, from: data)
    }

    private func save() {
        do {
            try fileManager.createDirectory(at: Self.supportDirectory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(entries).write(to: Self.storeURL, options: .atomic)
        } catch {
            lastResult = "Clipboard history was not saved: \(error.localizedDescription)"
        }
    }

    private static let supportDirectory = ShelfLocations.supportDirectory.appendingPathComponent("Clipboard", isDirectory: true)
    private static let assetsDirectory = supportDirectory.appendingPathComponent("Assets", isDirectory: true)
    private static let storeURL = supportDirectory.appendingPathComponent("history.json")

    private nonisolated static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func classify(_ value: String) -> ClipboardKind {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed), url.scheme != nil { return .link }
        if trimmed.range(of: #"^#[0-9A-Fa-f]{6}(?:[0-9A-Fa-f]{2})?$"#, options: .regularExpression) != nil { return .color }
        let codeTokens = ["func ", "let ", "const ", "class ", "import ", "</", "=>", "#!/", "git "]
        if trimmed.contains("\n") && codeTokens.contains(where: trimmed.contains) { return .code }
        return .text
    }
}

struct ClipboardWidgetView: View {
    @ObservedObject private var store = ClipboardStore.shared
    @AppStorage("clipboard.enabled") private var enabled = false

    var body: some View {
        VStack(spacing: 7) {
            HStack {
                Label("Clipboard", systemImage: "doc.on.clipboard")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Button(store.isMonitoring ? "Pause" : "Resume") {
                    enabled = !store.isMonitoring
                    store.isMonitoring ? store.stop() : store.start()
                }.buttonStyle(.ledgePlain).font(.caption)
                Button { store.clearUnpinned() } label: { Image(systemName: "trash") }.buttonStyle(.ledgePlain)
            }
            TextField("Search clipboard", text: $store.searchText)
                .textFieldStyle(.plain)
                .padding(.horizontal, 9).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.08)))
            ScrollView {
                LazyVStack(spacing: 5) {
                    ForEach(store.filteredEntries) { entry in
                        HStack(spacing: 8) {
                                if let image = store.image(for: entry) {
                                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill).frame(width: 34, height: 30).clipShape(RoundedRectangle(cornerRadius: 5))
                                } else {
                                    Image(systemName: entry.kind.icon).frame(width: 22).foregroundStyle(.secondary)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.text).font(.system(size: 11)).lineLimit(2).multilineTextAlignment(.leading)
                                    Text(entry.createdAt.formatted(date: .omitted, time: .shortened)).font(.system(size: 8)).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button { store.togglePin(entry) } label: { Image(systemName: entry.isPinned ? "pin.fill" : "pin") }.buttonStyle(.ledgePlain)
                                Button { store.delete(entry) } label: { Image(systemName: "xmark") }.buttonStyle(.ledgePlain)
                        }
                        .padding(7)
                        .background(RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.05)))
                        .contentShape(Rectangle())
                        .onTapGesture { store.copy(entry) }
                    }
                }
            }
            Text(store.lastResult).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
        }.padding(10)
    }
}

import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Wings

/// One side of the island. Each side is laid out at the presentation's full
/// wing width so that, while the wing is still opening, the content is
/// uncovered from behind the cutout instead of being squeezed.
struct IslandWing: View {
    enum Side { case leading, trailing }

    let presentation: IslandPresentation
    let side: Side
    let height: CGFloat

    var body: some View {
        content
            .frame(width: presentation.wingWidth, height: height)
            .foregroundStyle(.white)
    }

    @ViewBuilder
    private var content: some View {
        switch presentation {
        case .idle:
            Color.clear
        case .compact(let activity):
            compact(activity)
        case .alert(let alert):
            alertContent(alert)
        }
    }

    // MARK: Compact

    @ViewBuilder
    private func compact(_ activity: IslandActivity) -> some View {
        switch (activity, side) {
        case (.nowPlaying, .leading):
            MediaClosedWingLeft()
        case (.nowPlaying, .trailing):
            MediaClosedWingRight()
        case (.transfers(let transfers), .leading):
            outer(TransferGlyph(kind: transfers.first?.kind ?? .download, size: 15))
        case (.transfers(let transfers), .trailing):
            inner(ProgressRing(fraction: TransferMath.fraction(transfers), size: 17))
        }
    }

    // MARK: Alerts

    @ViewBuilder
    private func alertContent(_ alert: IslandAlert) -> some View {
        switch (alert, side) {
        case (.airPodsControls, .leading):
            outer(Label("AirPods", systemImage: "airpodspro")
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(.orange))
        case (.airPodsControls, .trailing):
            inner(Text("Check controls ›").font(.system(size: 12, weight: .semibold)))
        case (.trackChange, .leading):
            outer(TrackChangeArtwork())
        case (.trackChange, .trailing):
            inner(TrackChangeTitle())

        case (.battery(let event), .leading):
            outer(BatteryAlertStatus(event: event))
        case (.battery, .trailing):
            inner(BatteryAlertLevel())

        case (.bluetooth(let event), .leading):
            outer(HStack(spacing: 6) {
                Image(systemName: event.deviceKind.symbolName)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(event.connected ? Color(red: 0.36, green: 0.63, blue: 1) : .white.opacity(0.45))
                Text(event.deviceName)
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
            })
        case (.bluetooth(let event), .trailing):
            inner(BluetoothAlertDetail(event: event))

        case (.capsLock(let on), .leading):
            outer(HStack(spacing: 6) {
                Image(systemName: on ? "capslock.fill" : "capslock")
                    .font(.system(size: 12, weight: .semibold))
                Text("Caps Lock")
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
            })
        case (.capsLock(let on), .trailing):
            inner(Text(on ? "On" : "Off")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(on ? .green : .white.opacity(0.55)))

        case (.transferFinished(let transfer), .leading):
            outer(HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.green)
                Text(TransferMath.finishedVerb(transfer.kind))
                    .font(.system(size: 11.5, weight: .semibold))
                    .lineLimit(1)
            })
        case (.transferFinished(let transfer), .trailing):
            inner(Text(transfer.name)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
                .truncationMode(.middle))

        case (.hud, .leading):
            HUDWingLeftView()
        case (.hud, .trailing):
            HUDWingRightView()
        }
    }

    /// Content hugging the outer edge, clear of the bezel flare.
    private func outer<V: View>(_ view: V) -> some View {
        HStack(spacing: 0) {
            if side == .leading {
                view
                Spacer(minLength: 0)
            } else {
                Spacer(minLength: 0)
                view
            }
        }
        .padding(side == .leading ? .leading : .trailing, 14)
        .padding(side == .leading ? .trailing : .leading, 8)
    }

    /// Content on the side facing the cutout, aligned to the outer edge too:
    /// on iPhone both halves of a compact activity sit toward the ends.
    private func inner<V: View>(_ view: V) -> some View {
        outer(view)
    }
}

// MARK: - Minimal bubble

/// The second of two running activities, detached beside the island.
struct IslandMinimalBubble: View {
    let activity: IslandActivity
    let diameter: CGFloat
    @ObservedObject private var music = MusicManager.shared

    var body: some View {
        content
            .frame(width: diameter, height: diameter)
            .background(Circle().fill(Color.black))
            .clipShape(Circle())
            .contentShape(Circle())
            .onTapGesture {
                IslandCoordinator.shared.promoteSecondary()
            }
            .help("Show in the island")
    }

    @ViewBuilder
    private var content: some View {
        switch activity {
        case .nowPlaying:
            if let artwork = music.playback?.artworkImage {
                Image(nsImage: artwork)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: diameter - 12, height: diameter - 12)
                    .clipShape(Circle())
            } else {
                MediaAudioVisualizer(isPlaying: true, tint: music.artworkTint,
                                     barCount: IslandWaveform.bars, maxBarHeight: 12,
                                     barWidth: IslandWaveform.barWidth, spacing: IslandWaveform.spacing)
            }
        case .transfers(let transfers):
            ProgressRing(fraction: TransferMath.fraction(transfers), size: diameter - 14)
        }
    }
}

// MARK: - Building blocks

struct ElapsedTime: View {
    let since: Date
    let size: CGFloat

    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { context in
            Text(Self.format(context.date.timeIntervalSince(since)))
                .font(.system(size: size, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    nonisolated static func format(_ interval: TimeInterval) -> String {
        MediaPlaybackState.formatTime(interval)
    }
}

struct ProgressRing: View {
    let fraction: Double
    let size: CGFloat
    var tint: Color = Color(red: 0.36, green: 0.63, blue: 1)

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.18), lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: max(0.02, fraction))
                .stroke(tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.25), value: fraction)
        }
        .frame(width: size, height: size)
    }
}

struct TransferGlyph: View {
    let kind: FileTransfer.Kind
    let size: CGFloat

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(Color(red: 0.36, green: 0.63, blue: 1))
    }

    private var symbol: String {
        switch kind {
        case .download: return "arrow.down.circle.fill"
        case .airDrop: return "dot.radiowaves.left.and.right"
        case .copy: return "doc.on.doc.fill"
        }
    }
}

enum TransferMath {
    /// Weighted by size where sizes are known, so one large file is not
    /// reported as half done because a tiny one finished.
    static func fraction(_ transfers: [FileTransfer]) -> Double {
        guard !transfers.isEmpty else { return 0 }
        let sized = transfers.filter { $0.totalBytes > 0 }
        // A byte-weighted value is only honest when *every* transfer reports a
        // size. Otherwise it could say 100% while an unknown-size copy runs.
        if sized.count == transfers.count {
            let total = sized.reduce(0.0) { $0 + Double($1.totalBytes) }
            let done = sized.reduce(0.0) { $0 + Double(min(max(0, $1.completedBytes), $1.totalBytes)) }
            return total > 0 ? done / total : 0
        }
        return transfers.reduce(0.0) { $0 + min(1, max(0, $1.fractionCompleted)) }
            / Double(transfers.count)
    }

    static func finishedVerb(_ kind: FileTransfer.Kind) -> String {
        switch kind {
        case .download: return "Downloaded"
        case .airDrop: return "Received"
        case .copy: return "Copied"
        }
    }
}

private struct TrackChangeArtwork: View {
    @ObservedObject private var music = MusicManager.shared

    var body: some View {
        Group {
            if let image = (music.quickPeekPlayback ?? music.playback)?.artworkImage {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else if let icon = music.sourceAppIcon {
                Image(nsImage: icon).resizable().aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "music.note")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.5))
            }
        }
        .frame(width: 22, height: 22)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

private struct TrackChangeTitle: View {
    @ObservedObject private var music = MusicManager.shared

    var body: some View {
        let playback = music.quickPeekPlayback ?? music.playback
        VStack(alignment: .trailing, spacing: 0) {
            Text(playback?.title.isEmpty == false ? playback!.title : "Now Playing")
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
            if let artist = playback?.artist, !artist.isEmpty {
                Text(artist)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            }
        }
    }
}

private struct BatteryAlertStatus: View {
    let event: BatteryEvent
    @ObservedObject private var battery = BatteryMonitor.shared

    var body: some View {
        Text(BatteryMonitor.statusText(for: event, isCharging: battery.isCharging))
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(color)
            .lineLimit(1)
    }

    private var color: Color {
        switch event {
        case .pluggedIn, .chargedFull: return .green
        case .lowBattery: return .red
        case .lowPowerModeChanged(let enabled): return enabled ? .yellow : .white
        case .unplugged: return .white
        }
    }
}

private struct BatteryAlertLevel: View {
    @ObservedObject private var battery = BatteryMonitor.shared

    var body: some View {
        HStack(spacing: 5) {
            Text("\(battery.percentage)%")
                .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
            BatteryGlyph(level: Double(battery.percentage) / 100, charging: battery.isCharging, tint: tint)
        }
    }

    private var tint: Color {
        if battery.isLowPowerMode { return .yellow }
        if battery.isCharging || (battery.isPluggedIn && battery.percentage >= 95) { return .green }
        if battery.percentage <= 20 { return .red }
        return .white.opacity(0.9)
    }
}

private struct BluetoothAlertDetail: View {
    let event: BluetoothEvent

    var body: some View {
        if event.connected, let level = event.battery?.headline {
            HStack(spacing: 5) {
                ProgressRing(fraction: Double(level) / 100, size: 13,
                             tint: level <= 20 ? .red : .green)
                Text("\(level)%")
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            }
        } else {
            Text(event.connected ? "Connected" : "Disconnected")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(event.connected ? 0.75 : 0.5))
                .lineLimit(1)
        }
    }
}

// MARK: - Expanded

/// What the island opens into while files arrive, laid out like the iPhone's
/// AirDrop card: what is happening on the left, the file on the right, and one
/// action below.
struct TransferExpandedView: View {
    @ObservedObject private var monitor = TransferMonitor.shared

    var body: some View {
        if let transfer = monitor.transfers.first {
            card(transfer, others: monitor.transfers.count - 1)
        } else {
            Label("Done", systemImage: "checkmark.circle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The card's height below the cutout.
    static let cardHeight: CGFloat = 151

    /// Without a file to reveal there is no button, so the card is shorter
    /// instead of leaving the button's space empty.
    @MainActor static var currentHeight: CGFloat {
        TransferMonitor.shared.transfers.first?.fileURL == nil ? cardHeight - 58 : cardHeight
    }

    private func card(_ transfer: FileTransfer, others: Int) -> some View {
        VStack(spacing: 13) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    TransferGlyph(kind: transfer.kind, size: 24)
                        .frame(height: 28, alignment: .leading)
                        .padding(.bottom, 4)
                    Text(title(transfer.kind))
                        .font(.system(size: 15, weight: .semibold))
                    Text(others > 0 ? "\(transfer.name) and \(others) more" : transfer.name)
                        .font(.system(size: 13.5))
                        .foregroundStyle(.white.opacity(0.5))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                Group {
                    if let url = transfer.fileURL {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable()
                    } else {
                        Image(nsImage: NSWorkspace.shared.icon(for: .data)).resizable()
                    }
                }
                .aspectRatio(contentMode: .fit)
                .frame(width: 58, height: 58)
            }
            progress(transfer)
            if let url = transfer.fileURL {
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
                .buttonStyle(IslandCapsuleButtonStyle())
            }
        }
    }

    private func progress(_ transfer: FileTransfer) -> some View {
        HStack(spacing: 10) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.2))
                    Capsule()
                        .fill(Color.white.opacity(0.85))
                        .frame(width: max(5, geo.size.width * transfer.fractionCompleted))
                        .animation(.easeOut(duration: 0.25), value: transfer.fractionCompleted)
                }
            }
            .frame(height: 5)
            Text(detail(transfer))
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(.white.opacity(0.5))
                .fixedSize()
        }
    }

    private func title(_ kind: FileTransfer.Kind) -> String {
        switch kind {
        case .airDrop: return "AirDrop"
        case .download: return "Downloading"
        case .copy: return "Copying"
        }
    }

    private func detail(_ transfer: FileTransfer) -> String {
        if let remaining = transfer.secondsRemaining, remaining >= 1 {
            let formatter = DateComponentsFormatter()
            formatter.unitsStyle = .abbreviated
            formatter.maximumUnitCount = 1
            if let text = formatter.string(from: remaining) { return "\(text) left" }
        }
        return "\(Int((transfer.fractionCompleted * 100).rounded(.down)))%"
    }
}

/// An AirDrop request or a call: who and what centred on top, Decline and
/// Accept below.
struct RequestExpandedView: View {
    @ObservedObject private var watcher = BannerRequestWatcher.shared

    static let height: CGFloat = 132
    /// An AirDrop naming its file has one more line.
    static let fileLineHeight: CGFloat = 20

    @MainActor static var currentHeight: CGFloat {
        BannerRequestWatcher.shared.request?.file.isEmpty == false ? height + fileLineHeight : height
    }

    var body: some View {
        if let request = watcher.request {
            VStack(spacing: 14) {
                if request.kind == .airDrop {
                    airDropHeader(request)
                } else {
                    centredHeader(request)
                }
                HStack(spacing: 10) {
                    Button("Decline") { watcher.decline() }
                        .buttonStyle(IslandCapsuleButtonStyle(role: request.kind == .call ? .destructive : .neutral))
                    Button("Accept") { watcher.accept() }
                        .buttonStyle(IslandCapsuleButtonStyle(role: request.kind == .call ? .confirm : .prominent))
                }
            }
        }
    }

    /// AirDrop as Apple lays it out: who and what on the left, the file's
    /// icon on the right. The file isn't on this Mac until it's accepted, so
    /// its type icon stands in for a preview.
    private func airDropHeader(_ request: BannerRequest) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                glyph(.airDrop)
                    .frame(height: 28, alignment: .leading)
                    .padding(.bottom, 4)
                Text(request.title)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                if !request.file.isEmpty {
                    Text(request.file)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Text(request.subtitle)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Image(nsImage: Self.icon(forOffer: request.file))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 58, height: 58)
        }
    }

    /// The type icon for what's offered: the file's own type when it has an
    /// extension, a photo or video icon for "a photo" / "a video", otherwise
    /// a plain document.
    static func icon(forOffer file: String) -> NSImage {
        let ext = (file as NSString).pathExtension
        let lower = file.lowercased()
        let type: UTType
        if !ext.isEmpty, let byExt = UTType(filenameExtension: ext) {
            type = byExt
        } else if lower.contains("photo") || lower.contains("image") {
            type = .image
        } else if lower.contains("video") {
            type = .movie
        } else if lower.contains("item") {
            type = .folder
        } else {
            type = .data
        }
        return NSWorkspace.shared.icon(for: type)
    }

    private func centredHeader(_ request: BannerRequest) -> some View {
                VStack(spacing: 2) {
                    glyph(request.kind)
                        .frame(height: 28)
                        .padding(.bottom, 5)
                    Text(request.title)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                    if !request.file.isEmpty {
                        Text(request.file)
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.85))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Text(request.subtitle)
                        .font(.system(size: 13.5))
                        .foregroundStyle(.white.opacity(0.5))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
    }

    @ViewBuilder
    private func glyph(_ kind: BannerRequest.Kind) -> some View {
        switch kind {
        case .airDrop:
            AirDropGlyph()
                .stroke(Color(red: 0.2, green: 0.6, blue: 1),
                        style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                .frame(width: 30, height: 30)
        case .call:
            Image(systemName: "phone.fill")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(Color(red: 0.2, green: 0.8, blue: 0.35))
        }
    }
}

/// AirDrop's mark: rings around a centre, open at the bottom. SF Symbols has
/// no public AirDrop glyph.
struct AirDropGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let outer = min(rect.width, rect.height) / 2 - 1.5
        path.addEllipse(in: CGRect(x: center.x - 0.6, y: center.y - 0.6, width: 1.2, height: 1.2))
        for ring in 1...3 {
            let radius = outer * (CGFloat(ring) + 0.4) / 3.4
            let start = Angle.degrees(140).radians
            path.move(to: CGPoint(x: center.x + radius * cos(start), y: center.y + radius * sin(start)))
            path.addRelativeArc(center: center, radius: radius,
                                startAngle: .degrees(140), delta: .degrees(260))
        }
        return path
    }
}

/// The island's buttons: full-width capsules, grey by default and dark blue
/// with blue text for the one that goes ahead, as on iPhone.
struct IslandCapsuleButtonStyle: ButtonStyle {
    enum Role { case neutral, prominent, confirm, destructive }
    var role: Role = .neutral

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(foreground)
            .frame(maxWidth: .infinity)
            .frame(height: 42)
            .background(Capsule(style: .continuous).fill(background))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Capsule())
    }

    private var foreground: Color {
        switch role {
        case .prominent: return Color(red: 0.35, green: 0.65, blue: 1)
        default: return .white
        }
    }

    private var background: Color {
        switch role {
        case .neutral: return .white.opacity(0.22)
        case .prominent: return Color(red: 0.06, green: 0.2, blue: 0.4)
        case .confirm: return Color(red: 0.2, green: 0.75, blue: 0.33)
        case .destructive: return Color(red: 0.95, green: 0.25, blue: 0.22)
        }
    }
}

struct AppIcon: View {
    let bundleID: String
    let fallbackSymbol: String

    var body: some View {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
        } else {
            Image(systemName: fallbackSymbol)
                .font(.system(size: 22, weight: .semibold))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.1)))
        }
    }
}

enum AppLauncher {
    /// Tapping an activity opens the app behind it, as on iPhone.
    static func activate(bundleID: String?) {
        guard let bundleID else { return }
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
            running.activate()
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}

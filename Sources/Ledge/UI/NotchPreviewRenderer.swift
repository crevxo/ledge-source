import AVFoundation
import AppKit
import SwiftUI

/// Draws the open island offscreen with sample content, for screenshots that
/// don't depend on what is playing or on the screen being awake.
/// `Ledge --render-preview <folder>` writes one PNG per state and quits.
@MainActor
enum NotchPreviewRenderer {
    static let notchSize = CGSize(width: 185, height: 32)

    static func render(to folder: URL) {
        Task { @MainActor in
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let cover = await sampleCover()
            MusicManager.shared.showPreview(MediaPlaybackState(
                title: "At Your Best (You Are Love)", artist: "Frank Ocean", album: "Endless",
                artworkImage: cover, bundleIdentifier: "com.spotify.client", appName: "Spotify",
                isPlaying: true, duration: 299, elapsed: 121, timestamp: Date(), playbackRate: 1
            ))
            let settings = SettingsStore.shared
            let width = max(340, settings.openWidth)

            write(island(MediaPlayerCard(), size: CGSize(width: width, height: max(180, settings.openHeight) + LyricLayout.minCover - LyricLayout.baseCover)),
                  to: folder.appendingPathComponent("player.png"))

            BannerRequestWatcher.shared.showPreview(
                BannerRequest(id: "a", kind: .airDrop, title: "AirDrop",
                              subtitle: "From Aixa Rodriguez", file: "Portfolio Final.pdf"))
            write(island(RequestExpandedView(),
                         size: CGSize(width: width, height: IslandLayout.height(content: RequestExpandedView.currentHeight, notch: notchSize.height))),
                  to: folder.appendingPathComponent("airdrop.png"))

            BannerRequestWatcher.shared.showPreview(
                BannerRequest(id: "c", kind: .call, title: "Aixa Rodriguez", subtitle: "FaceTime Audio"))
            write(island(RequestExpandedView(),
                         size: CGSize(width: width, height: IslandLayout.height(content: RequestExpandedView.currentHeight, notch: notchSize.height))),
                  to: folder.appendingPathComponent("call.png"))

            let token = NSObject()
            let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
            for (file, name) in [(downloads.appendingPathComponent("Portfolio Final.pdf") as URL?, "download.png"),
                                 (nil, "download-nofile.png")] {
                TransferMonitor.shared.showPreview([FileTransfer(
                    id: ObjectIdentifier(token), kind: .download, name: "Portfolio Final.pdf",
                    fileURL: file, fractionCompleted: 0.62, completedBytes: 31_000_000,
                    totalBytes: 50_000_000, secondsRemaining: 14)])
                write(island(TransferExpandedView(),
                             size: CGSize(width: width, height: IslandLayout.height(content: TransferExpandedView.currentHeight, notch: notchSize.height))),
                      to: folder.appendingPathComponent(name))
            }
            withExtendedLifetime(token) {}


            write(closedWings(), to: folder.appendingPathComponent("closed.png"))
            NSApp.terminate(nil)
        }
    }

    // MARK: Website

    /// `Ledge --render-site <folder>`: the open player and the closed notch on
    /// the Sonoma wallpaper, waveform caught mid-song, for the website. The
    /// closed notch is drawn without its bars; the site animates those.
    static func renderSite(to folder: URL) {
        Task { @MainActor in
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let cover = await sampleCover()
            MusicManager.shared.showPreview(MediaPlaybackState(
                title: "At Your Best (You Are Love)", artist: "Frank Ocean", album: "Endless",
                artworkImage: cover, bundleIdentifier: "com.spotify.client", appName: "Spotify",
                isPlaying: true, duration: 299, elapsed: 121, timestamp: Date(), playbackRate: 1
            ))
            LyricsManager.hiddenForRender = true
            WaveformFreeze.levels = [0.55, 0.9, 0.7, 1.0, 0.6, 0.8]

            let wallpaper = NSImage(contentsOfFile: "/System/Library/Desktop Pictures/Sonoma.heic")
            let settings = SettingsStore.shared
            let island = CGSize(width: 380, height: max(180, settings.openHeight) + LyricLayout.minCover - LyricLayout.baseCover)
            // Rendered well past 2x so the site's enlarged view stays sharp on
            // Retina screens instead of looking like a zoomed screenshot.
            let openScene = CGSize(width: 720, height: 300)
            write(siteScene(wallpaper, size: openScene, focusY: 0.08) {
                openIsland(MediaPlayerCard(), size: island)
            }, to: folder.appendingPathComponent("ledge-open.png"), scale: 4)

            let wings = CGSize(width: notchSize.width + 2 * 44, height: notchSize.height)
            // Close in on the notch: the site shows it as wide as the open shot.
            let closedScene = CGSize(width: 320, height: 52)
            write(siteScene(wallpaper, size: closedScene, focusY: 0.08) {
                closedNotch(size: wings)
            }, to: folder.appendingPathComponent("ledge-closed.png"), scale: 8)

            let tint = NSColor(MusicManager.shared.artworkTint).usingColorSpace(.sRGB)
            let geometry = """
            {"scene": [\(closedScene.width), \(closedScene.height)],
             "wings": [\(wings.width), \(wings.height)],
             "barsRightInset": 12, "barWidth": \(IslandWaveform.barWidth),
             "barSpacing": \(IslandWaveform.spacing), "bars": \(IslandWaveform.bars), "barMaxHeight": 13,
             "tint": [\(tint?.redComponent ?? 1), \(tint?.greenComponent ?? 1), \(tint?.blueComponent ?? 1), \(tint?.alphaComponent ?? 1)]}
            """
            try? geometry.write(to: folder.appendingPathComponent("ledge-closed.json"), atomically: true, encoding: .utf8)

            WaveformFreeze.levels = nil
            NSApp.terminate(nil)
        }
    }

    /// The wallpaper filling `size`, with the island hanging from its top edge.
    private static func siteScene<Content: View>(_ wallpaper: NSImage?, size: CGSize, focusY: CGFloat,
                                                 @ViewBuilder content: () -> Content) -> some View {
        ZStack(alignment: .top) {
            if let wallpaper {
                Image(nsImage: wallpaper)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size.width, height: size.height, alignment: .top)
                    .offset(y: -size.height * focusY)
                    .clipped()
            } else {
                Color(white: 0.3)
            }
            content()
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .environment(\.colorScheme, .dark)
    }

    private static func openIsland<Content: View>(_ content: Content, size: CGSize) -> some View {
        let radius = SettingsStore.shared.openCornerRadius
        return ZStack(alignment: .topTrailing) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.top, notchSize.height + IslandLayout.topGap)
                .padding(.horizontal, IslandLayout.sideInset)
                .padding(.bottom, IslandLayout.bottomInset)
            Image(systemName: "gearshape")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.55))
                .frame(width: 24, height: notchSize.height)
                .padding(.trailing, IslandLayout.sideInset - 4)
        }
        .foregroundStyle(.white)
        .frame(width: size.width, height: size.height)
        .background(NotchShape(topCornerRadius: 12, bottomCornerRadius: radius).fill(.black))
        .clipShape(NotchShape(topCornerRadius: 12, bottomCornerRadius: radius))
        .shadow(color: .black.opacity(0.4), radius: 18, y: 8)
    }

    /// The closed notch with the cover on the left and room on the right for
    /// the bars the site draws.
    private static func closedNotch(size: CGSize) -> some View {
        HStack(spacing: 0) {
            if let cover = MusicManager.shared.playback?.artworkImage {
                Image(nsImage: cover).resizable().aspectRatio(contentMode: .fill)
                    .frame(width: 22, height: 22)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .frame(width: size.width, height: size.height)
        .background(NotchShape(topCornerRadius: 6, bottomCornerRadius: 13).fill(.black))
    }

    /// The open island as it hangs from the notch, on a desktop-coloured
    /// backdrop so its shape and shadow read.
    private static func island<Content: View>(_ content: Content, size: CGSize) -> some View {
        let radius = SettingsStore.shared.openCornerRadius
        return ZStack(alignment: .top) {
            LinearGradient(colors: [Color(white: 0.55), Color(white: 0.35)], startPoint: .top, endPoint: .bottom)
            Rectangle().fill(Color(white: 0.12)).frame(height: notchSize.height)
            ZStack(alignment: .topTrailing) {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.top, notchSize.height + IslandLayout.topGap)
                    .padding(.horizontal, IslandLayout.sideInset)
                    .padding(.bottom, IslandLayout.bottomInset)
                Image(systemName: "gearshape")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
                    .frame(width: 24, height: notchSize.height)
                    .padding(.trailing, IslandLayout.sideInset - 4)
            }
            .foregroundStyle(.white)
            .frame(width: size.width, height: size.height)
            .background(NotchShape(topCornerRadius: 12, bottomCornerRadius: radius).fill(.black))
            .clipShape(NotchShape(topCornerRadius: 12, bottomCornerRadius: radius))
            .shadow(color: .black.opacity(0.4), radius: 18, y: 8)
        }
        .frame(width: size.width + 160, height: size.height + 60)
        .environment(\.colorScheme, .dark)
    }

    /// The closed notch with the music wings, for the waveform.
    private static func closedWings() -> some View {
        let tint = MusicManager.shared.artworkTint
        return ZStack(alignment: .top) {
            LinearGradient(colors: [Color(white: 0.55), Color(white: 0.35)], startPoint: .top, endPoint: .bottom)
            Rectangle().fill(Color(white: 0.12)).frame(height: notchSize.height)
            HStack(spacing: 0) {
                if let cover = MusicManager.shared.playback?.artworkImage {
                    Image(nsImage: cover).resizable().aspectRatio(contentMode: .fill)
                        .frame(width: 22, height: 22)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                Spacer()
                MediaAudioVisualizer(isPlaying: true, tint: tint, barCount: IslandWaveform.bars,
                                     maxBarHeight: 13, barWidth: IslandWaveform.barWidth,
                                     spacing: IslandWaveform.spacing)
            }
            .padding(.horizontal, 12)
            .frame(width: notchSize.width + 2 * 44, height: notchSize.height)
            .background(NotchShape(topCornerRadius: 6, bottomCornerRadius: 13).fill(.black))
        }
        .frame(width: notchSize.width + 2 * 44 + 120, height: notchSize.height + 30)
    }

    private static func write<V: View>(_ view: V, to url: URL, scale: CGFloat = 2) {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        guard let image = renderer.nsImage,
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: url)
    }

    private static func sampleCover() async -> NSImage? {
        let music = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Downloads/Unreleased/Frank Ocean - Endless/01 At Your Best (You Are Love).mp3")
        let asset = AVURLAsset(url: music)
        guard let items = try? await asset.load(.commonMetadata) else { return nil }
        for item in items where item.commonKey == .commonKeyArtwork {
            if let data = try? await item.load(.dataValue), let image = NSImage(data: data) { return image }
        }
        return nil
    }
}

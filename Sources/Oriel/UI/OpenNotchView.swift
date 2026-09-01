import SwiftUI

extension Notification.Name {
    static let lunetteOpenSettings = Notification.Name("Lunette.openSettings")
}

/// The expanded notch hub: tab bar + active feature pane.
struct OpenNotchView: View {
    @EnvironmentObject var vm: NotchViewModel
    @EnvironmentObject var settings: SettingsStore

    private var visibleTabs: [NotchTab] {
        let names = Set(settings.visibleTabsCSV.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
        let tabs = NotchTab.allCases.filter { $0 == .home || names.contains($0.rawValue) }
        return tabs.isEmpty ? [.home] : tabs
    }

    enum ToolPane: String, CaseIterable, Identifiable {
        case timers = "Timers"
        case notes = "Notes"
        case todos = "To-dos"
        case shortcuts = "Shortcuts"
        case mirror = "Mirror"
        case clipboard = "Clipboard"
        case reminders = "Reminders"
        case keepAwake = "Keep Awake"
        case weather = "Weather"
        case systemStats = "Stats"

        var id: String { rawValue }

        var systemImage: String {
            switch self {
            case .timers: return "timer"
            case .notes: return "note.text"
            case .todos: return "checklist"
            case .shortcuts: return "app.connected.to.app.below.fill"
            case .mirror: return "web.camera"
            case .clipboard: return "doc.on.clipboard"
            case .reminders: return "checklist"
            case .keepAwake: return "cup.and.saucer"
            case .weather: return "cloud.sun"
            case .systemStats: return "gauge.with.dots.needle.50percent"
            }
        }
    }

    @AppStorage("tools.selectedPane") private var toolPaneRaw = ToolPane.timers.rawValue
    @State private var isHoveringDivider = false
    @State private var liveSideWidth: CGFloat?
    @State private var dividerStartWidth: CGFloat?

    private var visibleToolPanes: [ToolPane] {
        let requested = settings.visibleToolsCSV.split(separator: ",").compactMap {
            ToolPane(rawValue: $0.trimmingCharacters(in: .whitespaces))
        }
        return requested.isEmpty ? [.timers] : requested
    }

    var body: some View {
        VStack(spacing: 6) {
            tabBar
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.top, vm.geometry.notchSize.height + 2)
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
        .foregroundStyle(.white)
        .overlay(alignment: .bottomTrailing) {
            // `fileExists` is deliberately not checked here: `body` runs on
            // every render, and a missing file simply leaves the image nil.
            if settings.customGIFEnabled, !settings.customGIFPath.isEmpty {
                AnimatedGIFView(path: settings.customGIFPath)
                    .frame(width: 58, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .padding(.trailing, 18)
                    .padding(.bottom, 16)
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: Tab bar

    private var tabBar: some View {
        HStack(spacing: 5) {
            ForEach(visibleTabs) { tab in
                tabButton(tab)
            }
            Spacer()
            Button {
                vm.isPinned.toggle()
                if vm.isPinned { vm.cancelPendingClose() }
            } label: {
                Image(systemName: vm.isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(vm.isPinned ? settings.accentColor : Color.white.opacity(0.55))
                    .frame(width: 24, height: 22)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(vm.isPinned ? 0.12 : 0)))
            }
            .buttonStyle(.lunettePlain)
            .help(vm.isPinned ? "Unpin Lunette" : "Keep Lunette open")
            Button {
                NotificationCenter.default.post(name: .lunetteOpenSettings, object: nil)
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .frame(width: 24, height: 22)
            }
            .buttonStyle(.lunettePlain)
            .help("Lunette Settings")
            Button {
                NSApp.terminate(nil)
            } label: {
                Image(systemName: "power")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.55))
                    .frame(width: 26, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.lunettePlain)
            .help("Quit Lunette")
        }
    }

    private func tabButton(_ tab: NotchTab) -> some View {
        Button {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                vm.tab = tab
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: tab.systemImage)
                    .font(.system(size: 11, weight: .medium))
                Text(tab.rawValue)
                    .font(.system(size: 11.5, weight: .medium))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(vm.tab == tab ? Color.white.opacity(0.16) : .clear)
            )
        }
        .buttonStyle(.lunettePlain)
    }

    // MARK: Panes

    @ViewBuilder
    private var content: some View {
        switch vm.tab {
        case .home:
            // Artwork shrinks on a narrow nook; the side panel has its own
            // threshold, because what it actually competes for is the width the
            // media card needs, not one hard-coded number.
            let compact = vm.openSize.width < 600
            let artworkSize: CGFloat = compact ? 118 : 152
            let side = HomePanel(rawValue: settings.homeSidePanel) ?? .calendar
            let showsSide = side != .none && vm.openSize.width >= side.minimumNookWidth
            let sideRange = side.minimumWidth...max(side.minimumWidth, vm.openSize.width - 260 - 42)
            let sideWidth = (liveSideWidth ?? settings.homeSideWidth).clamped(to: sideRange)

            if settings.homeShowsMedia {
                if showsSide {
                    HStack(spacing: 0) {
                        MediaPlayerCard(artworkSize: artworkSize)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        sideDivider(current: sideWidth, range: sideRange)
                        homeSide(side)
                            .frame(width: sideWidth)
                            .frame(maxHeight: .infinity)
                            .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.05)))
                    }
                } else {
                    MediaPlayerCard(artworkSize: artworkSize)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else if side != .none {
                // No media card: the chosen panel gets the whole tab.
                homeSide(side)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                MediaPlayerCard(artworkSize: artworkSize)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        case .shelf:
            ShelfView()
        case .tools:
            HStack(spacing: 8) {
                toolRail
                toolContent(toolPane)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var toolPane: ToolPane {
        let selected = ToolPane(rawValue: toolPaneRaw)
        return selected.flatMap { visibleToolPanes.contains($0) ? $0 : nil }
            ?? visibleToolPanes.first
            ?? .timers
    }

    private var toolRail: some View {
        ScrollViewReader { proxy in
          ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 4) {
              ForEach(visibleToolPanes) { pane in
                Button {
                    // Ask at the explicit moment the user chooses Mirror. Waiting
                    // for the preview's appearance can defer the system sheet until
                    // after the notch animation, which feels like a lost tap.
                    if pane == .mirror {
                        MirrorManager.shared.requestAccess()
                    }
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        toolPaneRaw = pane.rawValue
                    }
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: pane.systemImage)
                            .font(.system(size: 13, weight: .medium))
                        Text(pane.rawValue)
                            .font(.system(size: 8.5))
                    }
                    .frame(width: 52, height: 42)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(toolPane == pane ? Color.white.opacity(0.16) : Color.white.opacity(0.04))
                    )
                    .foregroundStyle(toolPane == pane ? .white : Color.white.opacity(0.6))
                }
                .buttonStyle(.lunettePlain)
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .id(pane)
              }
            }
          }
          .onAppear { proxy.scrollTo(toolPane, anchor: .center) }
          .onChange(of: toolPaneRaw) { _, _ in
              withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo(toolPane, anchor: .center) }
          }
        }
        .frame(width: 54)
    }

    /// Drag handle between the media card and the side panel. Held in memory
    /// while dragging so a settings write does not fire on every frame.
    @ViewBuilder
    private func sideDivider(current: CGFloat, range: ClosedRange<CGFloat>) -> some View {
        Capsule()
            .fill(Color.white.opacity(isHoveringDivider || liveSideWidth != nil ? 0.3 : 0.1))
            .frame(width: 3, height: 40)
            .frame(width: 10)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { hovering in
                isHoveringDivider = hovering
                (hovering ? NSCursor.resizeLeftRight : NSCursor.arrow).set()
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let base = dividerStartWidth ?? current
                        if dividerStartWidth == nil { dividerStartWidth = base }
                        // The panel is on the right, so dragging left widens it.
                        liveSideWidth = (base - value.translation.width).clamped(to: range)
                    }
                    .onEnded { _ in
                        dividerStartWidth = nil
                        if let liveSideWidth {
                            settings.homeSideWidth = Double(liveSideWidth.rounded())
                        }
                        liveSideWidth = nil
                    }
            )
            .animation(.easeOut(duration: 0.15), value: isHoveringDivider)
    }

    /// What can sit beside (or instead of) the media player on Home. Calendar
    /// is its own case because it is not one of the Tools-tab panes.
    enum HomePanel: String, CaseIterable, Identifiable {
        case none = "None"
        case calendar = "Calendar"
        case timers = "Timers"
        case notes = "Notes"
        case todos = "To-dos"
        case shortcuts = "Shortcuts"
        case mirror = "Mirror"
        case clipboard = "Clipboard"
        case reminders = "Reminders"
        case keepAwake = "Keep Awake"
        case weather = "Weather"
        case systemStats = "Stats"

        var id: String { rawValue }

        /// The Tools-tab pane that renders this panel, if any.
        var toolPane: ToolPane? { ToolPane(rawValue: rawValue) }

        /// Narrowest this panel can be drawn. Timers declares a 260 pt minimum
        /// of its own, so a smaller column would clip it.
        var minimumWidth: CGFloat {
            switch self {
            case .timers: return 268
            case .mirror, .clipboard, .reminders: return 250
            default: return 232
            }
        }

        /// The narrowest nook that fits this panel beside the media card, which
        /// needs roughly 260 pt to stay readable. Settings and the Home tab must
        /// use this same number or the panel silently disappears at widths the
        /// settings screen calls fine.
        var minimumNookWidth: CGFloat { self == .none ? 0 : 260 + minimumWidth + 42 }
    }

    @ViewBuilder
    private func homeSide(_ panel: HomePanel) -> some View {
        if panel == .calendar {
            CalendarWidgetView()
        } else if let pane = panel.toolPane {
            toolContent(pane)
        }
    }

    @ViewBuilder
    private func toolContent(_ pane: ToolPane) -> some View {
        switch pane {
        case .timers: TimersWidgetView()
        case .notes: NotesWidgetView()
        case .todos: TodosWidgetView()
        case .shortcuts: ShortcutsWidgetView()
        case .mirror: MirrorView()
        case .clipboard: ClipboardWidgetView()
        case .reminders: RemindersWidgetView()
        case .keepAwake: KeepAwakeView()
        case .weather: WeatherWidgetView()
        case .systemStats: SystemStatsWidgetView()
        }
    }
}

private struct AnimatedGIFView: NSViewRepresentable {
    let path: String

    /// The open notch re-renders constantly (media position, timers, hover).
    /// Reloading on every update pass would re-decode the file from disk and
    /// restart the animation at frame 0 each time.
    final class Coordinator {
        var loadedPath: String?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyUpOrDown
        view.animates = true
        return view
    }

    func updateNSView(_ view: NSImageView, context: Context) {
        guard context.coordinator.loadedPath != path else { return }
        context.coordinator.loadedPath = path
        view.image = NSImage(contentsOfFile: path)
        view.animates = true
    }
}

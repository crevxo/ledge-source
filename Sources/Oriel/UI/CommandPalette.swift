import AppKit
import SwiftUI

struct LunetteCommand: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let systemImage: String
    let action: @MainActor () -> Void
}

@MainActor
final class CommandPaletteController: NSObject, NSWindowDelegate {
    static let shared = CommandPaletteController()
    private var panel: NSPanel?

    func show(commands: [LunetteCommand]) {
        if panel == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 520, height: 390),
                styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isReleasedWhenClosed = false
            panel.delegate = self
            self.panel = panel
        }
        panel?.contentView = NSHostingView(rootView: CommandPaletteView(commands: commands) { [weak self] in self?.panel?.orderOut(nil) })
        panel?.center()
        panel?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

private struct CommandPaletteView: View {
    let commands: [LunetteCommand]
    let dismiss: () -> Void
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var matches: [LunetteCommand] {
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return commands }
        return commands.filter { $0.title.localizedCaseInsensitiveContains(clean) || $0.subtitle.localizedCaseInsensitiveContains(clean) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "command")
                    .foregroundStyle(.secondary)
                TextField("Search Lunette actions", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 17))
                    .focused($searchFocused)
                    .onSubmit { if let first = matches.first { run(first) } }
            }
            .padding(16)
            Divider()
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(matches) { command in
                        Button { run(command) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: command.systemImage)
                                    .frame(width: 22)
                                    .foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(command.title).font(.system(size: 13, weight: .medium))
                                    Text(command.subtitle).font(.system(size: 10)).foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.lunettePlain)
                        .background(RoundedRectangle(cornerRadius: 8).fill(.primary.opacity(0.04)))
                    }
                }.padding(8)
            }
            HStack {
                Text("Return runs the first result")
                Spacer()
                Text("⌃⌥K")
            }.font(.system(size: 9)).foregroundStyle(.tertiary).padding(10)
        }
        .frame(width: 520, height: 390)
        .background(.regularMaterial)
        .onAppear { searchFocused = true }
    }

    private func run(_ command: LunetteCommand) {
        dismiss()
        command.action()
    }
}

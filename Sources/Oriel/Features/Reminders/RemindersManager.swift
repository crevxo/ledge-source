import AppKit
import EventKit
import SwiftUI

struct LunetteReminder: Identifiable, Equatable {
    let id: String
    let title: String
    let dueDate: Date?
    let calendarTitle: String
}

@MainActor
final class RemindersManager: ObservableObject {
    static let shared = RemindersManager()

    @Published private(set) var reminders: [LunetteReminder] = []
    @Published private(set) var authorization = EKEventStore.authorizationStatus(for: .reminder)
    @Published private(set) var isLoading = false
    @Published private(set) var lastResult = ""

    private let store = EKEventStore()
    private init() {}

    var hasAccess: Bool {
        if #available(macOS 14, *) { return authorization == .fullAccess }
        return authorization.rawValue == 3
    }

    func requestAccess() async {
        do {
            let granted = try await store.requestFullAccessToReminders()
            authorization = EKEventStore.authorizationStatus(for: .reminder)
            lastResult = granted ? "Reminders access granted." : "Reminders access was not granted."
            if granted { await refresh() }
        } catch {
            authorization = EKEventStore.authorizationStatus(for: .reminder)
            lastResult = "Reminders permission failed: \(error.localizedDescription)"
        }
    }

    func refresh() async {
        authorization = EKEventStore.authorizationStatus(for: .reminder)
        guard hasAccess else { return }
        isLoading = true
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        let result: [EKReminder] = await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { continuation.resume(returning: $0 ?? []) }
        }
        reminders = result.map {
            LunetteReminder(
                id: $0.calendarItemIdentifier,
                title: $0.title ?? "Untitled reminder",
                dueDate: $0.dueDateComponents?.date,
                calendarTitle: $0.calendar.title
            )
        }.sorted {
            switch ($0.dueDate, $1.dueDate) {
            case let (a?, b?): return a < b
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
        }
        isLoading = false
        lastResult = "Loaded \(reminders.count) incomplete reminder\(reminders.count == 1 ? "" : "s")."
    }

    func add(title: String, dueDate: Date? = nil) async {
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if !hasAccess {
            await requestAccess()
            guard hasAccess else { return }
        }
        let reminder = EKReminder(eventStore: store)
        reminder.title = clean
        reminder.calendar = store.defaultCalendarForNewReminders()
        if let dueDate {
            reminder.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: dueDate)
        }
        do {
            try store.save(reminder, commit: true)
            lastResult = "Created “\(clean)” in Apple Reminders."
            await refresh()
        } catch {
            lastResult = "The reminder was not created: \(error.localizedDescription)"
        }
    }

    func complete(_ item: LunetteReminder) async {
        guard let reminder = store.calendarItem(withIdentifier: item.id) as? EKReminder else {
            lastResult = "That reminder no longer exists in Apple Reminders."
            await refresh()
            return
        }
        reminder.isCompleted = true
        reminder.completionDate = Date()
        do {
            try store.save(reminder, commit: true)
            lastResult = "Completed “\(item.title)” in Apple Reminders."
            await refresh()
        } catch {
            lastResult = "The reminder was not completed: \(error.localizedDescription)"
        }
    }
}

struct RemindersWidgetView: View {
    @ObservedObject private var manager = RemindersManager.shared
    @State private var draft = ""

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Label("Reminders", systemImage: "checklist")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                if manager.hasAccess {
                    Button { Task { await manager.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.lunettePlain)
                }
            }
            if manager.authorization == .notDetermined {
                permissionState("Lunette reads and completes Apple Reminders only after you allow access.", button: "Allow Reminders") {
                    Task { await manager.requestAccess() }
                }
            } else if !manager.hasAccess {
                permissionState("Reminders access is off in Privacy & Security.", button: "Open Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders") { NSWorkspace.shared.open(url) }
                }
            } else {
                HStack {
                    TextField("New reminder", text: $draft)
                        .textFieldStyle(.plain)
                        .onSubmit { create() }
                    Button(action: create) { Image(systemName: "plus.circle.fill") }.buttonStyle(.lunettePlain)
                }
                .padding(.horizontal, 9).padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.08)))
                ScrollView {
                    LazyVStack(spacing: 5) {
                        ForEach(manager.reminders) { item in
                            HStack(spacing: 8) {
                                Button { Task { await manager.complete(item) } } label: { Image(systemName: "circle") }
                                    .buttonStyle(.lunettePlain)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.title).lineLimit(1)
                                    HStack(spacing: 4) {
                                        Text(item.calendarTitle)
                                        if let due = item.dueDate { Text("· \(due.formatted(date: .abbreviated, time: .shortened))") }
                                    }.font(.system(size: 9)).foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .padding(7)
                            .background(RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.05)))
                        }
                    }
                }
                .task { await manager.refresh() }
            }
            if !manager.lastResult.isEmpty { Text(manager.lastResult).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1) }
        }
        .padding(10)
    }

    private func create() {
        let value = draft
        draft = ""
        Task { await manager.add(title: value) }
    }

    private func permissionState(_ text: String, button: String, action: @escaping () -> Void) -> some View {
        VStack(spacing: 10) {
            Text(text).multilineTextAlignment(.center).foregroundStyle(.secondary)
            Button(button, action: action).buttonStyle(.borderedProminent)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

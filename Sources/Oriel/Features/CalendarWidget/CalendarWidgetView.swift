import EventKit
import SwiftUI

/// Open-notch calendar pane: day header with prev/next paging + Today button,
/// scrolling event list, permission prompts, empty state.
/// Designed for the black expanded notch (white/secondary text on dark).
struct CalendarWidgetView: View {
    @ObservedObject private var manager = CalendarManager.shared
    @State private var isComposing = false

    var body: some View {
        VStack(spacing: 8) {
            header
            if isComposing {
                // Composed inline rather than in a popover: the column is only
                // ~232 pt wide and a popover leaving the notch panel would fight
                // the close-on-exit behaviour.
                CalendarComposer(day: manager.displayedDate) { isComposing = false }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { manager.refresh() }
        .onDisappear { isComposing = false }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(manager.displayedDate.formatted(.dateTime.weekday(.wide)))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                Text(manager.displayedDate.formatted(.dateTime.month(.abbreviated).day().year()))
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.55))
            }

            Spacer(minLength: 4)

            if !manager.isDisplayingToday {
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        manager.goToToday()
                    }
                } label: {
                    Text("Today")
                        .font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.lunettePlain)
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }

            pagerButton(systemImage: "chevron.left", help: "Previous day") {
                manager.goToPreviousDay()
            }
            pagerButton(systemImage: "chevron.right", help: "Next day") {
                manager.goToNextDay()
            }
            if manager.hasFullAccess {
                pagerButton(
                    systemImage: isComposing ? "xmark" : "plus",
                    help: isComposing ? "Cancel" : "Add an event on this day"
                ) {
                    manager.clearCreateResult()
                    isComposing.toggle()
                }
            }
        }
    }

    private func pagerButton(systemImage: String, help: String,
                             action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { action() }
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white.opacity(0.8))
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.white.opacity(0.1)))
                .contentShape(Circle())
        }
        .buttonStyle(.lunettePlain)
        .help(help)
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        switch manager.authorizationStatus {
        case .fullAccess:
            if manager.displayedEvents.isEmpty {
                emptyState
            } else {
                eventList
            }
        case .notDetermined:
            CalendarPermissionPrompt(
                message: "Allow access to show today's events here.",
                buttonTitle: "Enable Calendar Access",
                isWorking: manager.isRequestingAccess
            ) {
                manager.requestAccess()
            }
        default: // .denied, .restricted, .writeOnly, @unknown
            CalendarPermissionPrompt(
                message: "Calendar access is turned off. Grant full access in System Settings to see your events.",
                buttonTitle: "Open System Settings",
                isWorking: false
            ) {
                manager.openCalendarPrivacySettings()
            }
        }
    }

    private var eventList: some View {
        ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(spacing: 4) {
                ForEach(manager.displayedEvents, id: \.calendarRowID) { event in
                    CalendarEventRow(event: event) {
                        manager.openInCalendarApp(event)
                    }
                }
            }
            .padding(.bottom, 2)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "calendar")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.white.opacity(0.3))
            Text("No events")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.55))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}


// MARK: - Composer

/// Compact "new event" form for the notch column. The day comes from whatever
/// the widget is showing, so paging to Sep 1 and pressing + adds to Sep 1.
private struct CalendarComposer: View {
    let day: Date
    let onDismiss: () -> Void

    @ObservedObject private var manager = CalendarManager.shared
    @State private var title = ""
    @State private var startTime = CalendarComposer.defaultStart()
    @State private var durationMinutes = 60
    @State private var isAllDay = false
    @FocusState private var titleFocused: Bool

    private static let durations = [15, 30, 45, 60, 90, 120, 180]

    /// Next half hour, so the common case needs no time editing at all.
    private static func defaultStart() -> Date {
        let calendar = Calendar.current
        let now = Date()
        let minute = calendar.component(.minute, from: now)
        let bump = minute < 30 ? 30 - minute : 60 - minute
        return calendar.date(byAdding: .minute, value: bump, to: now)
            .map { calendar.date(bySetting: .second, value: 0, of: $0) ?? $0 } ?? now
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.5))

            TextField("Event title", text: $title)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(.white)
                .focused($titleFocused)
                .onSubmit(save)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.1)))

            Toggle("All-day", isOn: $isAllDay)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.8))

            if !isAllDay {
                HStack(spacing: 6) {
                    DatePicker("", selection: $startTime, displayedComponents: .hourAndMinute)
                        .labelsHidden()
                        .datePickerStyle(.field)
                        .controlSize(.small)
                    Picker("", selection: $durationMinutes) {
                        ForEach(Self.durations, id: \.self) { minutes in
                            Text(minutes < 60 ? "\(minutes)m" : "\(minutes / 60)h\(minutes % 60 == 0 ? "" : " \(minutes % 60)m")")
                                .tag(minutes)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 74)
                }
            }

            if manager.writableCalendars.count > 1 {
                Picker("", selection: $manager.newEventCalendarID) {
                    ForEach(manager.writableCalendars, id: \.calendarIdentifier) { calendar in
                        Text(calendar.title).tag(calendar.calendarIdentifier)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
            }

            HStack(spacing: 6) {
                Button("Add", action: save)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Cancel") { onDismiss() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }

            if let result = manager.lastCreateResult {
                Text(result)
                    .font(.system(size: 9))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(2)
            }

            Spacer(minLength: 0)
        }
        .onAppear {
            // The picker binds to the stored id; seed it so it does not show blank.
            if manager.newEventCalendarID.isEmpty,
               let current = manager.calendarForNewEvents {
                manager.newEventCalendarID = current.calendarIdentifier
            }
            titleFocused = true
        }
    }

    private func save() {
        guard manager.createEvent(
            title: title,
            on: day,
            startTime: startTime,
            duration: TimeInterval(durationMinutes * 60),
            isAllDay: isAllDay
        ) else { return }
        title = ""
        onDismiss()
    }
}

// MARK: - Event row

private struct CalendarEventRow: View {
    let event: EKEvent
    let onOpen: () -> Void

    @State private var isHovered = false

    private var calendarColor: Color {
        Color(nsColor: event.calendar?.color ?? .systemBlue)
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(alignment: .center, spacing: 9) {
                Capsule()
                    .fill(calendarColor)
                    .frame(width: 4, height: 30)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(event.title ?? "Untitled Event")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if event.isAllDay {
                            Text("All-day")
                                .font(.system(size: 9, weight: .semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(calendarColor.opacity(0.25)))
                                .foregroundStyle(calendarColor)
                        }
                    }

                    if !event.isAllDay {
                        Text(timeRangeText)
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.55))
                            .monospacedDigit()
                            .lineLimit(1)
                    }

                    if let location = trimmedLocation {
                        HStack(spacing: 3) {
                            Image(systemName: "mappin.and.ellipse")
                                .font(.system(size: 8))
                            Text(location)
                                .font(.system(size: 10))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .foregroundStyle(.white.opacity(0.4))
                    }
                }

                Spacer(minLength: 0)

                if isHovered {
                    Image(systemName: "arrow.up.forward.app")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.45))
                        .transition(.opacity)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.white.opacity(isHovered ? 0.1 : 0.05))
            )
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.lunettePlain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) { isHovered = hovering }
        }
        .help("Open in Calendar")
    }

    private var trimmedLocation: String? {
        guard let raw = event.location?
            .trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        // Locations are often multi-line addresses; keep the first line.
        return raw.components(separatedBy: .newlines).first
    }

    private var timeRangeText: String {
        guard let start = event.startDate, let end = event.endDate else { return "" }
        let startText = start.formatted(date: .omitted, time: .shortened)
        if CalendarManager.isMultiDay(event) {
            let endText = end.formatted(.dateTime.month(.abbreviated).day().hour().minute())
            return "\(startText) \u{2013} \(endText)"
        }
        let endText = end.formatted(date: .omitted, time: .shortened)
        return "\(startText) \u{2013} \(endText)"
    }
}

// MARK: - Permission prompt

/// Shared prompt used for both the "not yet asked" and "denied" states.
private struct CalendarPermissionPrompt: View {
    let message: String
    let buttonTitle: String
    let isWorking: Bool
    let action: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "calendar.badge.exclamationmark")
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(.white.opacity(0.35))
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.6))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 300)
            Button(action: action) {
                HStack(spacing: 6) {
                    if isWorking {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                    }
                    Text(buttonTitle)
                        .font(.system(size: 11, weight: .semibold))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color.white.opacity(0.14)))
                .foregroundStyle(.white)
            }
            .buttonStyle(.lunettePlain)
            .disabled(isWorking)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Row identity

extension EKEvent {
    /// Stable-enough ForEach identity: recurring events share `eventIdentifier`
    /// across occurrences, so mix in the occurrence start date.
    var calendarRowID: String {
        let base = eventIdentifier ?? calendarItemIdentifier
        let stamp = startDate?.timeIntervalSinceReferenceDate ?? 0
        return "\(base)#\(stamp)"
    }
}

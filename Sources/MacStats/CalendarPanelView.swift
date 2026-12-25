import AppKit
import MacStatsCore
import SwiftUI

/// Every area has a fixed height, so the panel has the same size for any month, any number of
/// events and any state of calendar access.
private enum CalendarMetrics {
    static let weekWidth: CGFloat = 24
    static let dayHeight: CGFloat = 29
    static let nextHeight: CGFloat = 38
    static let rowHeight: CGFloat = 20
    static let listHeight: CGFloat = 170
    /// Title line of a section, and the space around its content (see `PanelSection`).
    static let titleHeight: CGFloat = 16
    static let spacing: CGFloat = 6
    static let sectionPadding: CGFloat = 20
    /// The "Next Event" and list sections together, which the access message replaces.
    static let eventsHeight = 2 * (titleHeight + spacing + sectionPadding) + nextHeight + listHeight
}

private extension Color {
    init(_ rgb: CalendarEvent.RGB) { self.init(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue) }
}

struct CalendarPanelView: View {
    var model: CalendarModel

    var body: some View {
        VStack(spacing: 0) {
            PanelSection {
                MonthHeader(model: model)
                MonthView(model: model)
            }
            if model.access == .granted {
                PanelSection {
                    SectionTitle(text: "Next Event")
                    NextEventView(model: model)
                }
                PanelSection(showsDivider: false) {
                    if let day = model.selectedDay {
                        SectionTitle(text: model.format.day(day)) { model.clearSelection() }
                    } else {
                        SectionTitle(text: "Upcoming")
                    }
                    EventList(model: model)
                }
            } else {
                AccessMessage(access: model.access)
                    .frame(height: CalendarMetrics.eventsHeight)
            }
        }
    }
}

/// Like the title of a `PanelSection`, with a fixed height and an optional close button.
private struct SectionTitle: View {
    var text: String
    var onClose: (() -> Void)?

    init(text: String, onClose: (() -> Void)? = nil) {
        self.text = text
        self.onClose = onClose
    }

    var body: some View {
        Text(text.uppercased())
            .font(.system(size: 10.5, weight: .bold))
            .tracking(1.1)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(Color(Palette.accent))
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity)
            .frame(height: CalendarMetrics.titleHeight)
            .overlay(alignment: .trailing) {
                if let onClose {
                    Button(action: onClose) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.panelSecondary)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Show upcoming events")
                    .accessibilityLabel("Show upcoming events")
                }
            }
    }
}

// MARK: - Month

private struct MonthHeader: View {
    var model: CalendarModel

    var body: some View {
        HStack(spacing: 2) {
            Text(model.format.month(model.grid.month))
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)
            Spacer(minLength: 4)
            Button { model.showToday() } label: {
                Text("Today")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color(Palette.accent))
                    .padding(.horizontal, 6)
                    .frame(height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(model.isShowingToday ? 0 : 1)
            .disabled(model.isShowingToday)
            .accessibilityHidden(model.isShowingToday)
            arrow("chevron.left", "Previous month") { model.showMonth(offset: -1) }
            arrow("chevron.right", "Next month") { model.showMonth(offset: 1) }
        }
        .frame(height: 22)
    }

    private func arrow(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Color.panelSecondary)
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

private struct MonthView: View {
    var model: CalendarModel

    var body: some View {
        let today = model.today
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text("Wk")
                    .frame(width: CalendarMetrics.weekWidth)
                    .foregroundStyle(Color.white.opacity(0.34))
                    .help("ISO week number")
                ForEach(Array(MonthGrid.weekdaySymbols(calendar: model.calendar).enumerated()), id: \.offset) { _, name in
                    Text(name).frame(maxWidth: .infinity).foregroundStyle(Color.panelSecondary)
                }
            }
            .font(.system(size: 9.5, weight: .medium))
            .lineLimit(1)
            .frame(height: 16)
            ForEach(model.grid.weeks) { week in
                HStack(spacing: 0) {
                    Text(verbatim: "\(week.number)")
                        .font(.system(size: 9.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(Color.white.opacity(0.34))
                        .frame(width: CalendarMetrics.weekWidth)
                        .offset(y: -3) // level with the day numbers, which have dots below
                        .accessibilityLabel("Week \(week.number)")
                    ForEach(week.days) { day in
                        let events = model.eventsByDay[day.date] ?? []
                        DayCell(day: day, isToday: day.date == today, isSelected: day.date == model.selectedDay,
                                dots: Agenda.dots(events),
                                label: "\(model.format.day(day.date)), \(events.count) event\(events.count == 1 ? "" : "s")") {
                            model.select(day)
                        }
                    }
                }
            }
        }
    }
}

private struct DayCell: View {
    var day: MonthGrid.Day
    var isToday: Bool
    var isSelected: Bool
    var dots: [CalendarEvent.RGB]
    var label: String
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 1) {
                Text(verbatim: "\(day.number)")
                    .font(.system(size: 12, weight: isToday ? .bold : .medium))
                    .monospacedDigit()
                    .foregroundStyle(isToday ? Color.black.opacity(0.85) : Color.white.opacity(day.isInMonth ? 0.92 : 0.3))
                    .frame(width: 26, height: 19)
                    .background(Capsule().fill(isToday ? Color(Palette.accent) : .clear))
                HStack(spacing: 2.5) {
                    ForEach(dots, id: \.self) { Circle().fill(Color($0)).frame(width: 4, height: 4) }
                }
                .opacity(day.isInMonth ? 1 : 0.4)
                .frame(height: 5)
            }
            .frame(maxWidth: .infinity)
            .frame(height: CalendarMetrics.dayHeight)
            .background {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.white.opacity(isSelected ? 0.16 : (hovering ? 0.08 : 0)))
                    .padding(.horizontal, 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Events

private struct NextEventView: View {
    var model: CalendarModel
    @Environment(PanelActions.self) private var actions

    var body: some View {
        Group {
            if let event = model.next {
                HStack(spacing: 8) {
                    Capsule().fill(Color(event.color)).frame(width: 3.5)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(event.title)
                            .font(.system(size: 13, weight: .semibold))
                        HStack(spacing: 5) {
                            Text(Countdown.text(start: event.start, end: event.end, now: model.now, calendar: model.calendar))
                                .fontWeight(.semibold)
                                .foregroundStyle(Color(Palette.accent))
                                .layoutPriority(1)
                            Text("· " + detail(event))
                                .foregroundStyle(Color.panelSecondary)
                        }
                        .font(.system(size: 11.5))
                        .monospacedDigit()
                    }
                    .lineLimit(1)
                    Spacer(minLength: 4)
                    if let meeting = event.meeting {
                        Button { actions.join(meeting) } label: {
                            Text("Join")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(Color.black.opacity(0.85))
                                .padding(.horizontal, 12)
                                .frame(height: 24)
                                .background(Capsule().fill(Color(Palette.good)))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("Join with \(meeting.service) (\(meeting.url.host() ?? ""))")
                    }
                }
                .help(EventRow.tooltip(event, format: model.format))
            } else if model.isLoaded {
                Text("Nothing in the next \(CalendarModel.agendaDays) days")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.panelSecondary)
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: CalendarMetrics.nextHeight)
    }

    private func detail(_ event: CalendarEvent) -> String {
        model.format.time(event.start) + ((event.meeting?.service ?? event.place).map { " · \($0)" } ?? "")
    }
}

/// The selected day's events, or the upcoming ones grouped by day. Scrolls inside a fixed height.
private struct EventList: View {
    var model: CalendarModel

    var body: some View {
        Group {
            if let day = model.selectedDay {
                let events = model.eventsByDay[day] ?? []
                if events.isEmpty {
                    placeholder("No events")
                } else {
                    list { rows(events) }
                        .id(day) // start at the top for every day
                }
            } else if model.upcoming.isEmpty {
                placeholder("No events in the next \(CalendarModel.agendaDays) days")
            } else {
                list {
                    ForEach(model.upcoming) { day in
                        Text(model.format.agendaDay(day.date, now: model.now))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.panelSecondary)
                            .padding(.top, day.id == model.upcoming.first?.id ? 0 : 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        rows(day.events)
                    }
                }
            }
        }
        .frame(height: CalendarMetrics.listHeight, alignment: .top)
    }

    private func list<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 2) { content() }
                .padding(.bottom, 14)
                .background(OverlayScrollers())
        }
        .scrollBounceBehavior(.basedOnSize)
        // The faded edge shows that there is more.
        .mask {
            VStack(spacing: 0) {
                Rectangle()
                LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 14)
            }
        }
    }

    private func rows(_ events: [CalendarEvent]) -> some View {
        ForEach(events) { EventRow(event: $0, format: model.format, isOver: $0.end <= model.now) }
    }

    private func placeholder(_ text: String) -> some View {
        Text(model.isLoaded ? text : "")
            .font(.system(size: 12))
            .foregroundStyle(Color.panelSecondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct EventRow: View {
    var event: CalendarEvent
    var format: CalendarFormat
    var isOver: Bool
    @Environment(PanelActions.self) private var actions

    var body: some View {
        HStack(spacing: 7) {
            Capsule().fill(Color(event.color)).frame(width: 3, height: 14)
            Text(event.title)
                .foregroundStyle(Color.primary.opacity(0.9))
            Spacer(minLength: 6)
            if let meeting = event.meeting {
                Button { actions.join(meeting) } label: {
                    Image(systemName: "video.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(Color(Palette.good))
                        .frame(width: 20, height: CalendarMetrics.rowHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Join with \(meeting.service) (\(meeting.url.host() ?? ""))")
                .accessibilityLabel("Join \(event.title)")
            }
            Text(event.isAllDay ? "All day" : format.time(event.start))
                .foregroundStyle(Color.panelSecondary)
                .monospacedDigit()
                .fixedSize()
        }
        .font(.system(size: 12.5))
        .lineLimit(1)
        .frame(height: CalendarMetrics.rowHeight)
        .opacity(isOver ? 0.5 : 1)
        .help(Self.tooltip(event, format: format))
    }

    static func tooltip(_ event: CalendarEvent, format: CalendarFormat) -> String {
        [event.title, format.range(event), event.place, event.calendarName]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

// MARK: - Access

private struct AccessMessage: View {
    var access: CalendarModel.Access
    @Environment(PanelActions.self) private var actions

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: access == .notRequested ? "calendar.badge.clock" : "calendar.badge.exclamationmark")
                .font(.system(size: 26))
                .foregroundStyle(Color(Palette.accent))
            Text(title).font(.system(size: 13, weight: .semibold))
            Text(message)
                .font(.system(size: 11.5))
                .foregroundStyle(Color.panelSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            switch access {
            case .notRequested: button("Allow Calendar Access…") { actions.requestCalendarAccess() }
            case .denied: button("Open System Settings") { actions.openCalendarPrivacySettings() }
            default: EmptyView()
            }
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var title: String {
        switch access {
        case .notRequested: "See your events here"
        default: "No calendar access"
        }
    }

    private var message: String {
        switch access {
        case .granted: ""
        case .notRequested: "mac-stats only reads your events to show them in this panel. It never changes them, and nothing leaves this Mac."
        case .denied: "Turn on full access for mac-stats in System Settings › Privacy & Security › Calendars."
        case .restricted: "A profile or Screen Time on this Mac doesn't allow apps to read calendars."
        case .unavailable: "Events are only available in the bundled mac-stats.app."
        }
    }

    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color.black.opacity(0.85))
                .padding(.horizontal, 14)
                .frame(height: 26)
                .background(Capsule().fill(Color(Palette.accent)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .padding(.top, 4)
    }
}

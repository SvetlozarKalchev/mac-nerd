import Foundation

/// A calendar event reduced to what the calendar panel shows.
public struct CalendarEvent: Sendable, Equatable, Identifiable {
    public struct RGB: Sendable, Hashable {
        public var red, green, blue: Double
        public init(red: Double, green: Double, blue: Double) {
            self.red = red; self.green = green; self.blue = blue
        }
    }

    public var id: String
    public var title: String
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    public var color: RGB
    public var calendarName: String
    /// Place to show; nil when the location is empty or just a link.
    public var place: String?
    public var meeting: MeetingLink?

    public init(id: String, title: String, start: Date, end: Date, isAllDay: Bool = false, color: RGB,
                calendarName: String = "", place: String? = nil, meeting: MeetingLink? = nil) {
        self.id = id; self.title = title; self.start = start; self.end = end; self.isAllDay = isAllDay
        self.color = color; self.calendarName = calendarName; self.place = place; self.meeting = meeting
    }

    /// First line of a location, unless it is a link.
    public static func place(from location: String?) -> String? {
        guard let line = location?.split(whereSeparator: \.isNewline).first?.trimmingCharacters(in: .whitespaces),
              !line.isEmpty, !line.contains("://") else { return nil }
        return line
    }
}

public struct AgendaDay: Sendable, Equatable, Identifiable {
    /// Start of the day.
    public var date: Date
    public var events: [CalendarEvent]
    public var id: Date { date }
}

public enum Agenda {
    /// All-day events first, then by start time.
    public static func sorted(_ events: [CalendarEvent]) -> [CalendarEvent] {
        events.sorted {
            if $0.isAllDay != $1.isAllDay { return $0.isAllDay }
            if $0.start != $1.start { return $0.start < $1.start }
            if $0.title != $1.title { return $0.title < $1.title }
            return $0.id < $1.id
        }
    }

    /// Events that take place on the day starting at `day`. An event that ends at midnight does
    /// not count for the day that begins then.
    public static func events(on day: Date, in events: [CalendarEvent], calendar: Calendar) -> [CalendarEvent] {
        guard let end = calendar.date(byAdding: .day, value: 1, to: day) else { return [] }
        return sorted(events.filter { $0.start < end && ($0.end > day || $0.start >= day) })
    }

    /// Events that have not ended, up to `days` days from today, each listed once: on the day it
    /// starts, or today if it is already running.
    public static func upcoming(_ events: [CalendarEvent], now: Date, days: Int, calendar: Calendar) -> [AgendaDay] {
        let today = calendar.startOfDay(for: now)
        guard let limit = calendar.date(byAdding: .day, value: days, to: today) else { return [] }
        let open = events.filter { ($0.end > now || $0.start >= now) && $0.start < limit }
        return Dictionary(grouping: open) { max(today, calendar.startOfDay(for: $0.start)) }
            .map { AgendaDay(date: $0.key, events: sorted($0.value)) }
            .sorted { $0.date < $1.date }
    }

    /// The event for the "Next Event" section. A running event stays there for its first
    /// 15 minutes, or while it can be joined, but gives way to one that starts within 10 minutes.
    public static func next(_ events: [CalendarEvent], now: Date) -> CalendarEvent? {
        let timed = events.filter { !$0.isAllDay }
        let upcoming = timed.filter { $0.start > now }.min { ($0.start, $0.id) < ($1.start, $1.id) }
        if let upcoming, upcoming.start.timeIntervalSince(now) <= 600 { return upcoming }
        let running = timed
            .filter { $0.start <= now && $0.end > now && ($0.meeting != nil || now.timeIntervalSince($0.start) < 900) }
            .max { ($0.start, $0.id) < ($1.start, $1.id) }
        return running ?? upcoming
    }

    /// Up to `limit` different calendar colours of a day's events, in list order.
    public static func dots(_ events: [CalendarEvent], limit: Int = 3) -> [CalendarEvent.RGB] {
        var colors: [CalendarEvent.RGB] = []
        for event in events where !colors.contains(event.color) {
            colors.append(event.color)
            if colors.count == limit { break }
        }
        return colors
    }
}

public enum Countdown {
    /// "in 12 min", "in 2 h 5 min", "tomorrow", "in 3 days", or "now, 20 min left".
    /// Counts from the minute the clock shows, so 13:48 to 14:00 is 12 minutes throughout 13:48.
    public static func text(start: Date, end: Date, now: Date, calendar: Calendar) -> String {
        let clock = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 60).rounded(.down) * 60)
        if start > now {
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: start)).day ?? 0
            let minutes = minutes(from: clock, to: start)
            if minutes < 24 * 60 { return "in " + duration(minutes) }
            return days <= 1 ? "tomorrow" : "in \(days) days"
        }
        guard end > now else { return "ended" }
        return "now, \(duration(minutes(from: clock, to: end))) left"
    }

    private static func minutes(from: Date, to: Date) -> Int {
        max(1, Int((to.timeIntervalSince(from) / 60).rounded(.up)))
    }

    static func duration(_ minutes: Int) -> String {
        if minutes < 60 { return "\(minutes) min" }
        let rest = minutes % 60
        return rest == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(rest) min"
    }
}

/// Dates and times as text, following the locale's language, order and 12/24-hour clock.
public struct CalendarFormat: Sendable, Equatable {
    public let calendar: Calendar
    private let locale: Locale

    public init(calendar: Calendar, locale: Locale) {
        var calendar = calendar
        calendar.locale = locale
        self.calendar = calendar
        self.locale = locale
    }

    private var style: Date.FormatStyle { Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone) }

    /// "14:05" or "2:05 PM".
    public func time(_ date: Date) -> String { date.formatted(style.hour().minute()) }

    /// Menu bar text, e.g. "Fri 02:53".
    public func clock(_ date: Date) -> String {
        "\(calendar.shortStandaloneWeekdaySymbols[calendar.component(.weekday, from: date) - 1]) \(time(date))"
    }

    /// One menu bar text per weekday and hour, to find the widest.
    public var clockSamples: [String] {
        let start = calendar.startOfDay(for: Date(timeIntervalSince1970: 0))
        return (0..<7).flatMap { day in
            (0..<24).compactMap { calendar.date(byAdding: .hour, value: day * 24 + $0, to: start).map(clock) }
        }
    }

    /// "December 2026".
    public func month(_ date: Date) -> String { date.formatted(style.month(.wide).year()) }

    /// "Friday, December 25".
    public func day(_ date: Date) -> String { date.formatted(style.weekday(.wide).month(.wide).day()) }

    /// "Today", "Tomorrow" or "Fri, Dec 25".
    public func agendaDay(_ date: Date, now: Date) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) { return "Tomorrow" }
        return date.formatted(style.weekday(.abbreviated).month(.abbreviated).day())
    }

    /// "14:00 – 14:30".
    public func range(_ event: CalendarEvent) -> String {
        if event.isAllDay { return "All day" }
        return event.end > event.start ? "\(time(event.start)) – \(time(event.end))" : time(event.start)
    }
}

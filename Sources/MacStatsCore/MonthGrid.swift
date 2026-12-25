import Foundation

/// The days a month view shows: always six weeks, so the view has the same height for every month.
public struct MonthGrid: Sendable, Equatable {
    public struct Day: Sendable, Equatable, Identifiable {
        /// Start of the day.
        public var date: Date
        public var number: Int
        public var isInMonth: Bool
        public var id: Date { date }
    }

    public struct Week: Sendable, Equatable, Identifiable {
        /// ISO 8601 week number.
        public var number: Int
        public var days: [Day]
        public var id: Date { days[0].date }
    }

    public static let weekCount = 6

    /// Start of the first day of the month.
    public let month: Date
    public let weeks: [Week]
    /// From the start of the first day shown to the end of the last one.
    public let interval: DateInterval

    /// `calendar` decides the time zone and the first day of the week.
    public init(containing date: Date, calendar: Calendar) {
        let monthStart = calendar.dateInterval(of: .month, for: date)?.start ?? calendar.startOfDay(for: date)
        month = monthStart
        let weekday = calendar.component(.weekday, from: monthStart)
        let leading = (weekday - calendar.firstWeekday + 7) % 7
        // Step from noon, so days with a missing or repeated hour (daylight saving) can't shift the date.
        let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: monthStart) ?? monthStart
        func day(_ offset: Int) -> Date {
            calendar.startOfDay(for: calendar.date(byAdding: .day, value: offset - leading, to: noon) ?? noon)
        }
        weeks = (0..<Self.weekCount).map { row in
            let days = (0..<7).map { column in
                let date = day(row * 7 + column)
                return Day(date: date, number: calendar.component(.day, from: date),
                           isInMonth: calendar.isDate(date, equalTo: monthStart, toGranularity: .month))
            }
            return Week(number: Self.isoWeek(of: days.map(\.date), calendar: calendar), days: days)
        }
        interval = DateInterval(start: day(0), end: day(Self.weekCount * 7))
    }

    /// ISO week of a row of seven days. An ISO week belongs to its Thursday, and every row has
    /// exactly one, so this also holds where weeks start on Saturday or Sunday.
    static func isoWeek(of days: [Date], calendar: Calendar) -> Int {
        var iso = Calendar(identifier: .iso8601)
        iso.timeZone = calendar.timeZone
        let thursday = days.first { iso.component(.weekday, from: $0) == 5 } ?? days[0]
        return iso.component(.weekOfYear, from: thursday)
    }

    /// The month `offset` months away from this one.
    public func adding(months offset: Int, calendar: Calendar) -> MonthGrid {
        MonthGrid(containing: calendar.date(byAdding: .month, value: offset, to: month) ?? month, calendar: calendar)
    }

    /// Short weekday names in display order.
    public static func weekdaySymbols(calendar: Calendar) -> [String] {
        let symbols = calendar.shortStandaloneWeekdaySymbols
        return (0..<symbols.count).map { symbols[($0 + calendar.firstWeekday - 1) % symbols.count] }
    }
}

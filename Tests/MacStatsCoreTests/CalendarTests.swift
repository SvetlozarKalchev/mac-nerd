import Foundation
import Testing
@testable import MacStatsCore

private func gregorian(firstWeekday: Int = 2, zone: String = "Europe/Berlin", locale: String = "en_GB") -> Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: zone)!
    c.locale = Locale(identifier: locale)
    c.firstWeekday = firstWeekday
    return c
}

private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0, _ s: Int = 0, _ c: Calendar = gregorian()) -> Date {
    c.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min, second: s))!
}

private let blue = CalendarEvent.RGB(red: 0, green: 0, blue: 1)
private let red = CalendarEvent.RGB(red: 1, green: 0, blue: 0)

private func event(_ id: String, _ start: Date, _ end: Date, allDay: Bool = false, color: CalendarEvent.RGB = blue, link: String? = nil) -> CalendarEvent {
    CalendarEvent(id: id, title: id, start: start, end: end, isAllDay: allDay, color: color,
                  meeting: link.flatMap { MeetingLink(URL(string: $0)!) })
}

@Suite struct MonthGridTests {
    @Test func mondayFirst() {
        let grid = MonthGrid(containing: date(2026, 12, 25, 2, 53), calendar: gregorian())
        #expect(grid.weeks[0].days.map(\.number) == [30, 1, 2, 3, 4, 5, 6])
        #expect(grid.weeks[0].days.map(\.isInMonth) == [false, true, true, true, true, true, true])
        #expect(grid.weeks.map(\.number) == [49, 50, 51, 52, 53, 1])
        #expect(grid.month == date(2026, 12, 1))
        #expect(grid.interval == DateInterval(start: date(2026, 11, 30), end: date(2027, 1, 11)))
    }

    @Test func sundayFirstUsesTheThursday() {
        let c = gregorian(firstWeekday: 1)
        let grid = MonthGrid(containing: date(2027, 1, 15), calendar: c)
        #expect(grid.weeks[0].days.map(\.number) == [27, 28, 29, 30, 31, 1, 2])
        #expect(grid.weeks[0].number == 53) // Thursday 31 December 2026
        #expect(grid.weeks[1].number == 1)
        #expect(MonthGrid.weekdaySymbols(calendar: c).first == "Sun")
        #expect(MonthGrid.weekdaySymbols(calendar: gregorian()).first == "Mon")
    }

    @Test(arguments: [1, 2, 7]) func alwaysSixFullWeeks(firstWeekday: Int) {
        // Zones whose clocks change at 02:00, and at midnight (a day without 00:00).
        for zone in ["Europe/Berlin", "America/Santiago", "Asia/Kolkata"] {
            let c = gregorian(firstWeekday: firstWeekday, zone: zone)
            var grid = MonthGrid(containing: date(2024, 1, 31, 12, 0, 0, c), calendar: c)
            for _ in 0..<48 {
                let days = grid.weeks.flatMap(\.days)
                #expect(grid.weeks.count == 6 && days.count == 42)
                #expect(Set(days.map(\.date)).count == 42)
                #expect(days.allSatisfy { $0.date == c.startOfDay(for: $0.date) })
                #expect(days.filter(\.isInMonth).count == c.range(of: .day, in: .month, for: grid.month)!.count)
                #expect(c.component(.weekday, from: days[0].date) == firstWeekday)
                #expect(zip(days, days.dropFirst()).allSatisfy { c.dateComponents([.day], from: $0.date, to: $1.date.addingTimeInterval(7200)).day == 1 })
                let next = grid.adding(months: 1, calendar: c)
                #expect(next.adding(months: -1, calendar: c) == grid)
                grid = next
            }
        }
    }
}

@Suite struct AgendaTests {
    let calendar = gregorian()

    @Test func eventsOnDay() {
        let events = [
            event("late", date(2026, 10, 15, 22), date(2026, 10, 16, 0)),
            event("overnight", date(2026, 10, 15, 23), date(2026, 10, 16, 1)),
            event("moment", date(2026, 10, 16), date(2026, 10, 16)),
            event("trip", date(2026, 10, 14), date(2026, 10, 16, 23, 59, 59), allDay: true),
        ]
        func ids(_ d: Int) -> [String] { Agenda.events(on: date(2026, 10, d), in: events, calendar: calendar).map(\.id) }
        #expect(ids(14) == ["trip"])
        #expect(ids(15) == ["trip", "late", "overnight"])
        #expect(ids(16) == ["trip", "overnight", "moment"])
        #expect(ids(17).isEmpty)
    }

    @Test func upcomingListsEachEventOnce() {
        let now = date(2026, 10, 15, 9, 48)
        let days = Agenda.upcoming([
            event("done", date(2026, 10, 15, 8), date(2026, 10, 15, 9)),
            event("running", date(2026, 10, 14, 8), date(2026, 10, 17, 9)),
            event("next", date(2026, 10, 15, 10), date(2026, 10, 15, 11)),
            event("last", date(2026, 10, 28, 10), date(2026, 10, 28, 11)),
            event("beyond", date(2026, 10, 29), date(2026, 10, 29, 1)),
        ], now: now, days: 14, calendar: calendar)
        #expect(days.map(\.date) == [date(2026, 10, 15), date(2026, 10, 28)])
        #expect(days.map { $0.events.map(\.id) } == [["running", "next"], ["last"]])
    }

    @Test func nextEvent() {
        let zoom = "https://zoom.us/j/123"
        let plain = event("plain", date(2026, 10, 15, 9), date(2026, 10, 15, 12))
        let call = event("call", date(2026, 10, 15, 9), date(2026, 10, 15, 12), link: zoom)
        let later = event("later", date(2026, 10, 15, 11), date(2026, 10, 15, 12))
        let allDay = event("day", date(2026, 10, 15), date(2026, 10, 15, 23, 59, 59), allDay: true)
        func next(_ events: [CalendarEvent], _ h: Int, _ m: Int) -> String? { Agenda.next(events, now: date(2026, 10, 15, h, m))?.id }
        #expect(next([plain, later, allDay], 8, 0) == "plain")
        #expect(next([plain, later], 9, 14) == "plain")
        #expect(next([plain, later], 9, 15) == "later")
        #expect(next([call, later], 10, 30) == "call")
        #expect(next([call, later], 10, 50) == "later")
        #expect(next([allDay], 8, 0) == nil)
        #expect(next([plain, later], 12, 0) == nil)
    }

    @Test func dots() {
        let d = date(2026, 10, 15)
        #expect(Agenda.dots([event("a", d, d), event("b", d, d), event("c", d, d, color: red)]) == [blue, red])
        #expect(Agenda.dots([event("a", d, d), event("c", d, d, color: red)], limit: 1) == [blue])
    }

    @Test func countdown() {
        func text(_ start: Date, _ now: Date) -> String {
            Countdown.text(start: start, end: start.addingTimeInterval(1800), now: now, calendar: calendar)
        }
        let start = date(2026, 10, 15, 14)
        #expect(text(start, date(2026, 10, 15, 13, 48)) == "in 12 min")
        #expect(text(start, date(2026, 10, 15, 13, 48, 59)) == "in 12 min")
        #expect(text(start, date(2026, 10, 15, 13, 59, 59)) == "in 1 min")
        #expect(text(start, date(2026, 10, 15, 13)) == "in 1 h")
        #expect(text(start, date(2026, 10, 15, 11, 55)) == "in 2 h 5 min")
        #expect(text(start, date(2026, 10, 14, 15)) == "in 23 h")
        #expect(text(start, date(2026, 10, 14, 9)) == "tomorrow")
        #expect(text(start, date(2026, 10, 12, 23)) == "in 3 days")
        #expect(text(start, start) == "now, 30 min left")
        #expect(text(start, date(2026, 10, 15, 14, 29, 30)) == "now, 1 min left")
        #expect(text(start, date(2026, 10, 15, 14, 30)) == "ended")
    }

    @Test func formats() {
        let day = date(2026, 12, 25, 2, 53)
        func clock(_ id: String) -> String {
            CalendarFormat(calendar: calendar, locale: Locale(identifier: id)).clock(day).replacingOccurrences(of: "\u{202F}", with: " ")
        }
        #expect(clock("en_GB") == "Fri 02:53")
        #expect(clock("en_US") == "Fri 2:53 AM")
        #expect(clock("en_US@hours=h23") == "Fri 02:53")
        #expect(clock("de_DE") == "Fr 02:53")
        let gb = CalendarFormat(calendar: calendar, locale: Locale(identifier: "en_GB"))
        #expect(gb.month(day) == "December 2026")
        #expect(gb.agendaDay(day, now: date(2026, 12, 25)) == "Today")
        #expect(gb.agendaDay(day, now: date(2026, 12, 24, 23)) == "Tomorrow")
        #expect(Set(gb.clockSamples).count == 7 * 24)
    }

    @Test func place() {
        #expect(CalendarEvent.place(from: "Room 4\nSecond floor") == "Room 4")
        #expect(CalendarEvent.place(from: "https://zoom.us/j/123") == nil)
        #expect(CalendarEvent.place(from: "  ") == nil)
        #expect(CalendarEvent.place(from: nil) == nil)
    }
}

@Suite struct MeetingLinkTests {
    @Test(arguments: [
        ("https://zoom.us/j/123456789?pwd=abc.1", "Zoom"),
        ("https://example.zoom.us/my/room", "Zoom"),
        ("https://meet.google.com/abc-defg-hij", "Google Meet"),
        ("https://teams.microsoft.com/l/meetup-join/19%3ameeting_x%40thread.v2/0?context=%7b%7d", "Teams"),
        ("https://teams.microsoft.com/meet/123?p=x", "Teams"),
        ("https://teams.live.com/meet/123", "Teams"),
        ("https://example.webex.com/example/j.php?MTID=m1", "Webex"),
        ("https://facetime.apple.com/join#v=1&p=x", "FaceTime"),
        ("https://meet.jit.si/ExampleRoom", "Jitsi Meet"),
        ("HTTPS://ZOOM.US/j/1", "Zoom"),
        ("zoommtg://zoom.us/join?confno=1", "Zoom"),
        ("msteams://teams.microsoft.com/l/meetup-join/x", "Teams"),
    ]) func recognised(link: String, service: String) {
        #expect(MeetingLink(URL(string: link)!)?.service == service)
    }

    @Test(arguments: [
        "https://example.com/j/123",
        "https://zoom.us.example.com/j/123",
        "https://notzoom.us/j/123",
        "https://zoom.us@example.com/j/123",
        "https://user:pw@zoom.us/j/123",
        "https://zoom.us:8443/j/123",
        "https://example.com/?u=https://zoom.us/j/123",
        "https://zoom.us/download",
        "https://meet.google.com/",
        "https://teams.microsoft.com/meetingOptions/?x=1",
        "https://help.webex.com/en-us/article",
        "file:///j/123",
        "javascript://zoom.us/j/%0Aalert(1)",
        "ftp://zoom.us/j/123",
        "zoommtg://example.com/join?confno=1",
        "msteams://example.com/l/meetup-join/x",
        "msteams:/l/meetup-join/x",
        "facetime://zoom.us/j/1",
    ]) func rejected(link: String) {
        #expect(MeetingLink(URL(string: link)!) == nil)
    }

    @Test func unwrapsOutlookLinks() {
        let safe = "https://eur01.safelinks.protection.outlook.com/?url="
        #expect(MeetingLink(URL(string: safe + "https%3A%2F%2Fzoom.us%2Fj%2F123&data=x")!)?.url.absoluteString == "https://zoom.us/j/123")
        #expect(MeetingLink(URL(string: safe + "https%3A%2F%2Fexample.com%2Fj%2F123")!) == nil)
    }

    @Test func searchOrder() {
        let url = URL(string: "https://meet.google.com/abc-defg-hij")!
        let location = "https://zoom.us/j/1", notes = "https://teams.live.com/meet/2"
        #expect(MeetingLink.find(url: url, location: location, notes: notes)?.service == "Google Meet")
        #expect(MeetingLink.find(url: URL(string: "https://example.com"), location: location, notes: notes)?.service == "Zoom")
        #expect(MeetingLink.find(url: nil, location: "Room 4", notes: notes)?.service == "Teams")
        #expect(MeetingLink.find(url: nil, location: nil, notes: nil) == nil)
    }

    @Test func findsLinksInText() {
        func find(_ text: String) -> String? { MeetingLink.find(in: text)?.url.absoluteString }
        #expect(find("Agenda: https://example.com/doc. Join (https://zoom.us/j/123).") == "https://zoom.us/j/123")
        #expect(find("Join here<https://teams.live.com/meet/9?p=a>\nHelp") == "https://teams.live.com/meet/9?p=a")
        #expect(find(#"<a href="https://zoom.us/j/1?pwd=a&amp;from=b">Join</a>"#) == "https://zoom.us/j/1?pwd=a&from=b")
        #expect(find("Download at https://zoom.us/download") == nil)
        #expect(find("No link") == nil)
    }
}

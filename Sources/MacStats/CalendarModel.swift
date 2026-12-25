import AppKit
import EventKit
import MacStatsCore
import Observation

/// The clock shown in the menu bar and the state of the calendar panel. Events are read only
/// while the panel is open; the event store exists only during that time.
@MainActor
@Observable
final class CalendarModel {
    enum Access: Equatable {
        case granted
        /// Not asked yet: the panel offers a button that makes macOS ask.
        case notRequested
        case denied
        /// Blocked by a profile or parental controls.
        case restricted
        /// Not running as the bundled app, so macOS has no usage description to show.
        case unavailable
    }

    /// Made-up events and a fixed time, for `--snapshot` and `--snapshot-calendar`.
    struct Sample {
        var now: Date
        var access: Access = .granted
        var events: [CalendarEvent] = []
        var locale: Locale = .current
    }

    /// How far ahead the "Upcoming" list looks.
    static let agendaDays = 14

    /// Updated once a minute.
    private(set) var now: Date
    private(set) var clockText = ""
    private(set) var format: CalendarFormat
    private(set) var access: Access = .notRequested
    private(set) var grid: MonthGrid
    /// Day whose events are listed; nil = upcoming events.
    private(set) var selectedDay: Date?
    /// False until events were read for the first time.
    private(set) var isLoaded = false
    private(set) var next: CalendarEvent?
    private(set) var upcoming: [AgendaDay] = []
    /// Events by day, for the days in `grid`.
    private(set) var eventsByDay: [Date: [CalendarEvent]] = [:]

    @ObservationIgnored private let sample: Sample?
    @ObservationIgnored private var events: [CalendarEvent] = []
    @ObservationIgnored private var minute = Int.min
    @ObservationIgnored private var reader: CalendarReader?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var storeObserver: NSObjectProtocol?
    @ObservationIgnored private var clockObservers: [NSObjectProtocol] = []

    var calendar: Calendar { format.calendar }
    var today: Date { calendar.startOfDay(for: now) }

    init(sample: Sample? = nil) {
        self.sample = sample
        let now = sample?.now ?? Date()
        let format = CalendarFormat(calendar: .current, locale: sample?.locale ?? .current)
        self.now = now
        self.format = format
        grid = MonthGrid(containing: now, calendar: format.calendar)
        tick()
    }

    // MARK: Clock

    /// Called on every sampling tick (these fall on whole minutes); does nothing until the
    /// minute changes.
    func tick() {
        let date = sample?.now ?? Date()
        let current = Int((date.timeIntervalSince1970 / 60).rounded(.down))
        guard current != minute else { return }
        minute = current
        let dayChanged = !calendar.isDate(date, inSameDayAs: now)
        now = date
        clockText = format.clock(date)
        guard isPanelOpen else { return }
        if dayChanged { load() } else { updateUpcoming() }
    }

    /// Follows changes of the clock, time zone, language and 12/24-hour setting.
    func observeClockChanges(_ onChange: @escaping @MainActor () -> Void) {
        for name in [Notification.Name.NSSystemClockDidChange, .NSSystemTimeZoneDidChange, NSLocale.currentLocaleDidChangeNotification] {
            clockObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.reloadFormat()
                    onChange()
                }
            })
        }
    }

    private func reloadFormat() {
        NSTimeZone.resetSystemTimeZone()
        format = CalendarFormat(calendar: .current, locale: .current)
        minute = .min
        selectedDay = nil
        grid = MonthGrid(containing: Date(), calendar: calendar)
        tick()
        if isPanelOpen { load() }
    }

    // MARK: Panel

    var isPanelOpen = false {
        didSet {
            guard isPanelOpen != oldValue else { return }
            if isPanelOpen { opened() } else { closed() }
        }
    }

    private func opened() {
        tick()
        selectedDay = nil
        grid = MonthGrid(containing: now, calendar: calendar)
        load()
    }

    private func closed() {
        loadTask?.cancel(); loadTask = nil
        if let storeObserver { NotificationCenter.default.removeObserver(storeObserver) }
        storeObserver = nil
        reader = nil
    }

    var isShowingToday: Bool {
        selectedDay == nil && calendar.isDate(grid.month, equalTo: now, toGranularity: .month)
    }

    func showMonth(offset: Int) {
        selectedDay = nil
        grid = grid.adding(months: offset, calendar: calendar)
        load()
    }

    func showToday() {
        selectedDay = nil
        guard !isShowingToday else { return }
        grid = MonthGrid(containing: now, calendar: calendar)
        load()
    }

    /// Lists a day's events; a second click goes back to the upcoming ones.
    func select(_ day: MonthGrid.Day) {
        selectedDay = selectedDay == day.date ? nil : day.date
        guard selectedDay != nil, !day.isInMonth else { return }
        grid = MonthGrid(containing: day.date, calendar: calendar)
        load()
    }

    func clearSelection() { selectedDay = nil }

    // MARK: Events

    private func load() {
        access = sample?.access ?? CalendarReader.access
        guard access == .granted else {
            events = []
            isLoaded = false
            updateDays()
            updateUpcoming()
            return
        }
        let end = calendar.date(byAdding: .day, value: Self.agendaDays, to: today) ?? now
        let agenda = DateInterval(start: today, end: end)
        if let sample {
            show(sample.events)
            return
        }
        updateDays() // what is known already, until the new events arrive
        let reader = self.reader ?? CalendarReader()
        self.reader = reader
        observeStore()
        loadTask?.cancel()
        loadTask = Task { [weak self, interval = grid.interval] in
            let events = await reader.events(in: [interval, agenda])
            guard let self, !Task.isCancelled else { return }
            self.show(events)
        }
    }

    private func show(_ events: [CalendarEvent]) {
        self.events = events
        isLoaded = true
        updateDays()
        updateUpcoming()
    }

    private func updateDays() {
        var days: [Date: [CalendarEvent]] = [:]
        if !events.isEmpty {
            for day in grid.weeks.flatMap(\.days) {
                let list = Agenda.events(on: day.date, in: events, calendar: calendar)
                if !list.isEmpty { days[day.date] = list }
            }
        }
        if days != eventsByDay { eventsByDay = days }
    }

    private func updateUpcoming() {
        next = Agenda.next(events, now: now)
        upcoming = Agenda.upcoming(events, now: now, days: Self.agendaDays, calendar: calendar)
    }

    /// Reads the events again when a calendar changes. Changes come in bursts while accounts sync.
    private func observeStore() {
        guard storeObserver == nil else { return }
        storeObserver = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isPanelOpen else { return }
                self.loadTask?.cancel()
                self.loadTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(500))
                    guard !Task.isCancelled else { return }
                    self?.load()
                }
            }
        }
    }

    /// Makes macOS ask for calendar access. Only called from the button in the panel.
    func requestAccess() async {
        guard sample == nil, CalendarReader.access == .notRequested else { return }
        await CalendarReader().requestAccess()
        if isPanelOpen { load() }
    }
}

/// Reads events with EventKit, off the main thread. Never creates or changes any.
actor CalendarReader {
    private let store = EKEventStore()

    /// Checking the status does not make macOS ask.
    static var access: CalendarModel.Access {
        guard Bundle.main.object(forInfoDictionaryKey: "NSCalendarsFullAccessUsageDescription") != nil else { return .unavailable }
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: return .granted
        case .notDetermined: return .notRequested
        case .restricted: return .restricted
        default: return .denied // also "add events only", which can't read
        }
    }

    func requestAccess() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            store.requestFullAccessToEvents { _, _ in continuation.resume() }
        }
    }

    func events(in intervals: [DateInterval]) -> [CalendarEvent] {
        var seen = Set<String>()
        var result: [CalendarEvent] = []
        for interval in intervals {
            guard !Task.isCancelled else { return [] }
            let predicate = store.predicateForEvents(withStart: interval.start, end: interval.end, calendars: nil)
            for event in store.events(matching: predicate) where event.status != .canceled && !isDeclined(event) {
                // Occurrences of a repeating event share their identifier.
                let id = "\(event.eventIdentifier ?? event.calendarItemIdentifier)|\(event.startDate.timeIntervalSince1970)"
                guard seen.insert(id).inserted else { continue }
                let title = event.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                result.append(CalendarEvent(
                    id: id, title: title.isEmpty ? "Untitled" : title,
                    start: event.startDate, end: event.endDate, isAllDay: event.isAllDay,
                    color: rgb(event.calendar?.cgColor), calendarName: event.calendar?.title ?? "",
                    place: CalendarEvent.place(from: event.location),
                    meeting: MeetingLink.find(url: event.url, location: event.location, notes: event.hasNotes ? event.notes : nil)))
            }
        }
        return result
    }

    private func isDeclined(_ event: EKEvent) -> Bool {
        event.hasAttendees && event.attendees?.contains { $0.isCurrentUser && $0.participantStatus == .declined } == true
    }

    private func rgb(_ color: CGColor?) -> CalendarEvent.RGB {
        guard let color = color.flatMap(NSColor.init(cgColor:))?.usingColorSpace(.sRGB) else {
            return CalendarEvent.RGB(red: 0.6, green: 0.6, blue: 0.6)
        }
        return CalendarEvent.RGB(red: color.redComponent, green: color.greenComponent, blue: color.blueComponent)
    }
}

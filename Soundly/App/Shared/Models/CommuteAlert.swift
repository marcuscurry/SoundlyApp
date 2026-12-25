import Foundation

/// Which station the saved commute time refers to.
enum CommuteTimeAnchor: String, Codable, Hashable, CaseIterable {
    /// The usual train arrives at the saved route's destination at `minutesAfterMidnight` (default).
    case destination
    /// The usual train arrives at the saved route's origin (boarding) station at `minutesAfterMidnight`.
    case origin
}

/// A recurring "usual train" the rider wants Soundly to keep an eye on.
///
/// `minutesAfterMidnight` is when the usual train arrives at the station picked by `timeAnchor`.
/// For `.destination`, the boarding time at the origin is derived by subtracting the route's ride time.
struct CommuteAlert: Identifiable, Codable, Hashable {
    let id: String
    var routeID: String
    /// Pinned directional endpoints so tapping `↔` on a Saved Route card never silently flips an existing commute alert.
    var originStationID: String?
    var destinationStationID: String?
    var transitMethod: TransitMethod?
    /// `Calendar` weekday numbers: 1 = Sunday ... 7 = Saturday.
    var weekdays: Set<Int>
    var minutesAfterMidnight: Int
    var timeAnchor: CommuteTimeAnchor
    /// Minutes before boarding at the origin to send each "leave now" reminder (e.g. 15, 30, 60).
    var reminderMinutesBefore: [Int]
    var isEnabled: Bool
    var notifyLeaveNow: Bool
    var notifyDelays: Bool

    /// Reminder lead times offered in the editor.
    static let reminderOptions: [Int] = [5, 10, 15, 30, 45, 60, 90, 120]
    /// iOS keeps at most 64 pending local notifications per app, so cap reminders per alert.
    static let maximumReminderCount = 3
    static let defaultReminderMinutesBefore: [Int] = [15]

    init(
        id: String = UUID().uuidString,
        routeID: String,
        originStationID: String? = nil,
        destinationStationID: String? = nil,
        transitMethod: TransitMethod? = nil,
        weekdays: Set<Int> = [2, 3, 4, 5, 6],
        minutesAfterMidnight: Int = 8 * 60,
        timeAnchor: CommuteTimeAnchor = .destination,
        reminderMinutesBefore: [Int] = CommuteAlert.defaultReminderMinutesBefore,
        isEnabled: Bool = true,
        notifyLeaveNow: Bool = true,
        notifyDelays: Bool = true
    ) {
        self.id = id
        self.routeID = routeID
        self.originStationID = originStationID
        self.destinationStationID = destinationStationID
        self.transitMethod = transitMethod
        self.weekdays = weekdays
        self.minutesAfterMidnight = minutesAfterMidnight
        self.timeAnchor = timeAnchor
        self.reminderMinutesBefore = Self.normalizedReminders(reminderMinutesBefore)
        self.isEnabled = isEnabled
        self.notifyLeaveNow = notifyLeaveNow
        self.notifyDelays = notifyDelays
    }

    /// Resolves the directional route for this alert so reversing a Saved Route card via `↔`
    /// never flips the rider's scheduled morning or evening commute alert backward.
    func resolvedRoute(matching savedRoute: SavedRoute) -> SavedRoute {
        guard let originStationID, !originStationID.isEmpty,
              let destinationStationID, !destinationStationID.isEmpty else {
            return savedRoute
        }
        return SavedRoute(
            id: savedRoute.id,
            name: savedRoute.name,
            symbol: savedRoute.symbol,
            transitMethod: transitMethod ?? savedRoute.transitMethod,
            originStationID: originStationID,
            destinationStationID: destinationStationID
        )
    }

    private enum CodingKeys: String, CodingKey {
        case id, routeID, originStationID, destinationStationID, transitMethod
        case weekdays, minutesAfterMidnight, timeAnchor, reminderMinutesBefore
        case isEnabled, notifyLeaveNow, notifyDelays
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        routeID = try container.decode(String.self, forKey: .routeID)
        originStationID = try container.decodeIfPresent(String.self, forKey: .originStationID)
        destinationStationID = try container.decodeIfPresent(String.self, forKey: .destinationStationID)
        transitMethod = try container.decodeIfPresent(TransitMethod.self, forKey: .transitMethod)
        weekdays = try container.decode(Set<Int>.self, forKey: .weekdays)
        minutesAfterMidnight = try container.decode(Int.self, forKey: .minutesAfterMidnight)
        // Alerts saved before `timeAnchor` existed stored the origin arrival time.
        timeAnchor = try container.decodeIfPresent(CommuteTimeAnchor.self, forKey: .timeAnchor) ?? .origin
        let storedReminders = try container.decodeIfPresent([Int].self, forKey: .reminderMinutesBefore)
        let reminders = Self.normalizedReminders(storedReminders ?? [])
        reminderMinutesBefore = reminders.isEmpty ? Self.defaultReminderMinutesBefore : reminders
        isEnabled = try container.decode(Bool.self, forKey: .isEnabled)
        notifyLeaveNow = try container.decode(Bool.self, forKey: .notifyLeaveNow)
        notifyDelays = try container.decode(Bool.self, forKey: .notifyDelays)
    }

    /// Unique, positive, at most a day, sorted longest-first, capped at `maximumReminderCount`.
    static func normalizedReminders(_ minutes: [Int]) -> [Int] {
        Array(Set(minutes.filter { $0 > 0 && $0 <= 24 * 60 }).sorted(by: >).prefix(maximumReminderCount))
    }

    static func reminderLabel(minutes: Int) -> String {
        if minutes % 60 == 0 {
            let hours = minutes / 60
            return hours == 1 ? "1 hour before" : "\(hours) hours before"
        }
        if minutes > 60 {
            return "\(minutes / 60) hr \(minutes % 60) min before"
        }
        return "\(minutes) min before"
    }

    /// Compact "in 30 min" / "in 1 hr" phrasing for notification text.
    static func shortDuration(minutes: Int) -> String {
        if minutes % 60 == 0 { return minutes == 60 ? "1 hr" : "\(minutes / 60) hr" }
        if minutes > 60 { return "\(minutes / 60) hr \(minutes % 60) min" }
        return "\(minutes) min"
    }

    var hour: Int { minutesAfterMidnight / 60 }
    var minute: Int { minutesAfterMidnight % 60 }

    /// The saved time (at the anchor station).
    var clockText: String { Self.clockText(minutesAfterMidnight: minutesAfterMidnight) }

    /// Minute-of-day the usual train leaves the origin. May be negative when a destination time just after
    /// midnight implies boarding the previous evening.
    func boardingMinutesAfterMidnight(rideMinutes: Int) -> Int {
        switch timeAnchor {
        case .origin: return minutesAfterMidnight
        case .destination: return minutesAfterMidnight - max(0, rideMinutes)
        }
    }

    /// Boarding time at the origin, formatted for notifications.
    func boardingClockText(rideMinutes: Int) -> String {
        Self.clockText(minutesAfterMidnight: boardingMinutesAfterMidnight(rideMinutes: rideMinutes))
    }

    /// Expected arrival time at the destination, formatted for notifications.
    func destinationClockText(rideMinutes: Int) -> String {
        Self.clockText(minutesAfterMidnight: boardingMinutesAfterMidnight(rideMinutes: rideMinutes) + max(0, rideMinutes))
    }

    static func clockText(minutesAfterMidnight: Int) -> String {
        let normalized = ((minutesAfterMidnight % (24 * 60)) + 24 * 60) % (24 * 60)
        let hour = normalized / 60
        let minute = normalized % 60
        let hour12 = hour % 12 == 0 ? 12 : hour % 12
        return String(format: "%d:%02d %@", hour12, minute, hour < 12 ? "AM" : "PM")
    }

    var weekdaySummary: String {
        if weekdays.count == 7 { return "Every day" }
        if weekdays == [2, 3, 4, 5, 6] { return "Weekdays" }
        if weekdays == [1, 7] { return "Weekends" }
        let symbols = Calendar.current.shortWeekdaySymbols
        return weekdays.sorted().compactMap { day in
            symbols.indices.contains(day - 1) ? symbols[day - 1] : nil
        }.joined(separator: ", ")
    }

    static func decodeList(from data: Data?) -> [CommuteAlert] {
        guard let data else { return [] }
        return (try? JSONDecoder().decode([CommuteAlert].self, from: data)) ?? []
    }

    static func encodeList(_ alerts: [CommuteAlert]) -> Data? {
        try? JSONEncoder().encode(alerts)
    }
}

/// Pure helpers so commute-alert decisions can be unit tested without the network or notification center.
enum CommuteAlertPlanner {
    /// A delayed train only triggers an alert once it is at least this late.
    static let delayThresholdMinutes = 3
    /// Maximum gap between the saved time and a posted train for it to count as the "usual" one.
    static let usualTrainToleranceSeconds: TimeInterval = 15 * 60
    /// How early before the usual train the live delay check starts.
    static let delayCheckLeadSeconds: TimeInterval = 30 * 60
    /// How long after the usual train time delay checks keep running.
    static let delayCheckTrailSeconds: TimeInterval = 5 * 60

    /// Picks the posted train whose scheduled time is closest to `target` (within tolerance).
    static func usualTrain(in arrivals: [Arrival], near target: Date) -> Arrival? {
        let targetMs = target.timeIntervalSince1970 * 1_000
        let toleranceMs = usualTrainToleranceSeconds * 1_000
        return arrivals
            .map { (arrival: $0, gap: abs(Double($0.scheduledArrivalTimeMs) - targetMs)) }
            .filter { $0.gap <= toleranceMs }
            .min { $0.gap < $1.gap }?
            .arrival
    }

    /// Whole minutes the train is behind its schedule (0 when on time, early, or schedule-only).
    static func delayMinutes(for arrival: Arrival) -> Int {
        guard arrival.isPredicted else { return 0 }
        let deltaMs = arrival.effectiveArrivalTimeMs - arrival.scheduledArrivalTimeMs
        return max(0, Int((Double(deltaMs) / 60_000).rounded()))
    }

    /// Date the usual train leaves the origin for the commute whose saved (anchor) time falls on `day`.
    /// For destination-anchored alerts this is the anchor time minus `rideMinutes`.
    static func trainDate(
        for alert: CommuteAlert,
        on day: Date,
        rideMinutes: Int = 0,
        calendar: Calendar = .current
    ) -> Date? {
        guard let anchorDate = calendar.date(
            bySettingHour: alert.hour,
            minute: alert.minute,
            second: 0,
            of: day
        ) else { return nil }
        let offsetMinutes = alert.minutesAfterMidnight - alert.boardingMinutesAfterMidnight(rideMinutes: rideMinutes)
        return anchorDate.addingTimeInterval(-Double(offsetMinutes) * 60)
    }

    /// True when `now` is inside the live delay-check window of a commute on one of the alert's weekdays.
    /// Weekdays refer to the day of the saved (anchor) time.
    static func isInDelayCheckWindow(
        alert: CommuteAlert,
        now: Date,
        rideMinutes: Int = 0,
        calendar: Calendar = .current
    ) -> Bool {
        boardingDateInDelayCheckWindow(alert: alert, now: now, rideMinutes: rideMinutes, calendar: calendar) != nil
    }

    /// Boarding date of the commute whose delay-check window contains `now`, if any.
    static func boardingDateInDelayCheckWindow(
        alert: CommuteAlert,
        now: Date,
        rideMinutes: Int = 0,
        calendar: Calendar = .current
    ) -> Date? {
        guard alert.isEnabled, alert.notifyDelays else { return nil }
        // Boarding is never after the anchor time, so the anchor day is today or tomorrow.
        for offset in 0...1 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: now),
                  alert.weekdays.contains(calendar.component(.weekday, from: day)),
                  let trainDate = trainDate(for: alert, on: day, rideMinutes: rideMinutes, calendar: calendar) else {
                continue
            }
            if now >= trainDate.addingTimeInterval(-delayCheckLeadSeconds)
                && now <= trainDate.addingTimeInterval(delayCheckTrailSeconds) {
                return trainDate
            }
        }
        return nil
    }

    /// Weekday (1...7) and minute-of-day when the weekly "leave now" reminder should fire.
    static func leaveNowSlot(
        for alert: CommuteAlert,
        weekday: Int,
        leadMinutes: Int,
        rideMinutes: Int = 0
    ) -> (weekday: Int, minuteOfDay: Int) {
        var minuteOfDay = alert.boardingMinutesAfterMidnight(rideMinutes: rideMinutes) - max(0, leadMinutes)
        var day = weekday
        while minuteOfDay < 0 {
            minuteOfDay += 24 * 60
            day = day == 1 ? 7 : day - 1
        }
        return (day, minuteOfDay)
    }

    /// Title and body for a "leave now" reminder sent `minutesBefore` boarding.
    static func leaveNowContent(
        for alert: CommuteAlert,
        minutesBefore: Int,
        originName: String,
        destinationName: String,
        routeTitle: String,
        rideMinutes: Int
    ) -> (title: String, body: String) {
        let boarding = alert.boardingClockText(rideMinutes: rideMinutes)
        let title = "Be at \(originName) by \(boarding)"
        let arrival = rideMinutes > 0 || alert.timeAnchor == .destination
            ? " to arrive at \(destinationName) by \(alert.destinationClockText(rideMinutes: rideMinutes))"
            : ""
        let body = "Your train leaves in \(CommuteAlert.shortDuration(minutes: minutesBefore))\(arrival). · \(routeTitle)"
        return (title, body)
    }

    /// Earliest future moment a background delay check is worth running.
    static func nextDelayCheckDate(
        for alerts: [CommuteAlert],
        after now: Date,
        rideMinutes: (CommuteAlert) -> Int = { _ in 0 },
        calendar: Calendar = .current
    ) -> Date? {
        var best: Date?
        for alert in alerts where alert.isEnabled && alert.notifyDelays {
            let ride = rideMinutes(alert)
            for offset in 0...8 {
                guard let day = calendar.date(byAdding: .day, value: offset, to: now),
                      alert.weekdays.contains(calendar.component(.weekday, from: day)),
                      let trainDate = trainDate(for: alert, on: day, rideMinutes: ride, calendar: calendar) else {
                    continue
                }
                let checkStart = trainDate.addingTimeInterval(-delayCheckLeadSeconds + 5 * 60)
                // Still inside today's window: ask for a run as soon as the system allows.
                let candidate = max(checkStart, now.addingTimeInterval(60))
                guard candidate <= trainDate.addingTimeInterval(delayCheckTrailSeconds) else { continue }
                if best == nil || candidate < best! { best = candidate }
                break
            }
        }
        return best
    }
}

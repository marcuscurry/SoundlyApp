import XCTest
@testable import Soundly

@MainActor
final class CommuteAlertPlannerTests: XCTestCase {
    private func arrival(scheduled: Date, predicted: Date?) -> Arrival {
        Arrival(
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            scheduledArrivalTimeMs: Int64(scheduled.timeIntervalSince1970 * 1_000),
            predictedArrivalTimeMs: predicted.map { Int64($0.timeIntervalSince1970 * 1_000) },
            status: "default"
        )
    }

    func testUsualTrainPicksClosestScheduledTimeWithinTolerance() {
        let target = Date(timeIntervalSince1970: 1_800_000_000)
        let near = arrival(scheduled: target.addingTimeInterval(120), predicted: nil)
        let far = arrival(scheduled: target.addingTimeInterval(600), predicted: nil)
        XCTAssertEqual(CommuteAlertPlanner.usualTrain(in: [far, near], near: target), near)

        let tooFar = arrival(scheduled: target.addingTimeInterval(30 * 60), predicted: nil)
        XCTAssertNil(CommuteAlertPlanner.usualTrain(in: [tooFar], near: target))
    }

    func testDelayMinutes() {
        let scheduled = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(
            CommuteAlertPlanner.delayMinutes(for: arrival(scheduled: scheduled, predicted: scheduled.addingTimeInterval(6 * 60))),
            6
        )
        XCTAssertEqual(
            CommuteAlertPlanner.delayMinutes(for: arrival(scheduled: scheduled, predicted: scheduled.addingTimeInterval(-60))),
            0
        )
        XCTAssertEqual(CommuteAlertPlanner.delayMinutes(for: arrival(scheduled: scheduled, predicted: nil)), 0)
    }

    func testLeaveNowSlotWrapsToPreviousDayAcrossMidnight() {
        let alert = CommuteAlert(routeID: "r", minutesAfterMidnight: 3)
        let slot = CommuteAlertPlanner.leaveNowSlot(for: alert, weekday: 1, leadMinutes: 5)
        XCTAssertEqual(slot.weekday, 7)
        XCTAssertEqual(slot.minuteOfDay, 24 * 60 - 2)
    }

    func testDelayWindowRespectsWeekdaysAndTime() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        // 2026-12-07 is a Monday.
        let monday = calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 7, minute: 50))!
        let alert = CommuteAlert(routeID: "r", weekdays: [2], minutesAfterMidnight: 8 * 60 + 12)
        XCTAssertTrue(CommuteAlertPlanner.isInDelayCheckWindow(alert: alert, now: monday, calendar: calendar))

        let tooEarly = calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 6, minute: 0))!
        XCTAssertFalse(CommuteAlertPlanner.isInDelayCheckWindow(alert: alert, now: tooEarly, calendar: calendar))

        let tuesday = calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 7, minute: 50))!
        XCTAssertFalse(CommuteAlertPlanner.isInDelayCheckWindow(alert: alert, now: tuesday, calendar: calendar))
    }

    func testNewAlertsDefaultToDestinationAnchor() {
        XCTAssertEqual(CommuteAlert(routeID: "r").timeAnchor, .destination)
    }

    func testLegacyAlertsWithoutAnchorDecodeAsOrigin() throws {
        let json = #"[{"id":"a","routeID":"r","weekdays":[2],"minutesAfterMidnight":480,"isEnabled":true,"notifyLeaveNow":true,"notifyDelays":true}]"#
        let decoded = CommuteAlert.decodeList(from: Data(json.utf8))
        XCTAssertEqual(decoded.first?.timeAnchor, .origin)

        let roundTripped = CommuteAlert.decodeList(from: CommuteAlert.encodeList([CommuteAlert(routeID: "r")]))
        XCTAssertEqual(roundTripped.first?.timeAnchor, .destination)
    }

    func testDestinationAnchorSubtractsRideTime() {
        let alert = CommuteAlert(routeID: "r", minutesAfterMidnight: 9 * 60, timeAnchor: .destination)
        XCTAssertEqual(alert.boardingMinutesAfterMidnight(rideMinutes: 25), 8 * 60 + 35)
        XCTAssertEqual(alert.boardingClockText(rideMinutes: 25), "8:35 AM")

        let slot = CommuteAlertPlanner.leaveNowSlot(for: alert, weekday: 2, leadMinutes: 10, rideMinutes: 25)
        XCTAssertEqual(slot.weekday, 2)
        XCTAssertEqual(slot.minuteOfDay, 8 * 60 + 25)

        let originAlert = CommuteAlert(routeID: "r", minutesAfterMidnight: 9 * 60, timeAnchor: .origin)
        XCTAssertEqual(originAlert.boardingMinutesAfterMidnight(rideMinutes: 25), 9 * 60)
    }

    func testDestinationAnchorAfterMidnightChecksPreviousEvening() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        // Arrive Tuesday 12:10 AM after a 30 min ride => board Monday 11:40 PM.
        let alert = CommuteAlert(routeID: "r", weekdays: [3], minutesAfterMidnight: 10, timeAnchor: .destination)
        let mondayNight = calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 23, minute: 30))!
        XCTAssertTrue(CommuteAlertPlanner.isInDelayCheckWindow(alert: alert, now: mondayNight, rideMinutes: 30, calendar: calendar))

        let slot = CommuteAlertPlanner.leaveNowSlot(for: alert, weekday: 3, leadMinutes: 5, rideMinutes: 30)
        XCTAssertEqual(slot.weekday, 2)
        XCTAssertEqual(slot.minuteOfDay, 23 * 60 + 35)
    }

    func testRemindersAreNormalizedAndCapped() {
        XCTAssertEqual(CommuteAlert(routeID: "r").reminderMinutesBefore, [15])
        XCTAssertEqual(CommuteAlert.normalizedReminders([15, 60, 15, 0, 30, 120]), [120, 60, 30])

        let json = #"[{"id":"a","routeID":"r","weekdays":[2],"minutesAfterMidnight":480,"isEnabled":true,"notifyLeaveNow":true,"notifyDelays":true}]"#
        XCTAssertEqual(CommuteAlert.decodeList(from: Data(json.utf8)).first?.reminderMinutesBefore, [15])

        let custom = CommuteAlert(routeID: "r", reminderMinutesBefore: [30, 60])
        XCTAssertEqual(CommuteAlert.decodeList(from: CommuteAlert.encodeList([custom])).first?.reminderMinutesBefore, [60, 30])
    }

    func testOneHourReminderSlotAndMessage() {
        // Arrive at Westlake 9:00 AM after a 25 min ride => board 8:35 AM; 1 hour reminder at 7:35 AM.
        let alert = CommuteAlert(routeID: "r", minutesAfterMidnight: 9 * 60, reminderMinutesBefore: [60])
        let slot = CommuteAlertPlanner.leaveNowSlot(for: alert, weekday: 2, leadMinutes: 60, rideMinutes: 25)
        XCTAssertEqual(slot.minuteOfDay, 7 * 60 + 35)

        let message = CommuteAlertPlanner.leaveNowContent(
            for: alert,
            minutesBefore: 60,
            originName: "Capitol Hill",
            destinationName: "Westlake",
            routeTitle: "Work",
            rideMinutes: 25
        )
        XCTAssertEqual(message.title, "Be at Capitol Hill by 8:35 AM")
        XCTAssertEqual(message.body, "Your train leaves in 1 hr to arrive at Westlake by 9:00 AM. · Work")
    }

    func testPinnedDirectionPreservedWhenSavedRouteIsSwapped() {
        let morningRoute = SavedRoute(
            id: "route-1",
            name: "Commute",
            transitMethod: .line1,
            originStationID: "Capitol Hill Station",
            destinationStationID: "Westlake Station"
        )
        let alert = CommuteAlert(
            routeID: morningRoute.id,
            originStationID: morningRoute.originStationID,
            destinationStationID: morningRoute.destinationStationID,
            transitMethod: morningRoute.transitMethod
        )

        // Rider taps `↔` on Saved Routes tab for the evening ride home.
        let swappedEveningRoute = morningRoute.reversedDirection()
        let resolved = alert.resolvedRoute(matching: swappedEveningRoute)
        XCTAssertEqual(resolved.originStationID, "Capitol Hill Station")
        XCTAssertEqual(resolved.destinationStationID, "Westlake Station")
    }

    func testCommuteAlertsScopedPerUserAndMigratedFromGuest() throws {
        let suiteName = "net.rozar.soundly.tests.commute.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        SharedStore.activateGuestSession(in: defaults)
        let guestAlert = CommuteAlert(
            id: "guest-alert",
            routeID: "r1",
            originStationID: "Northgate Station",
            destinationStationID: "Westlake Station"
        )
        CommuteAlertService.saveAlerts([guestAlert], defaults: defaults)
        XCTAssertEqual(CommuteAlertService.loadAlerts(defaults: defaults).map(\.id), ["guest-alert"])

        // Upgrading Guest -> brand-new account A migrates the guest commute alert.
        SharedStore.migrateGuestScopeToSignedInUserIfUninitialized(targetUID: "uid-A", in: defaults)
        SharedStore.deactivateGuestSession(preserveGuestCache: false, in: defaults)
        SharedStore.activateUserSession(uid: "uid-A", in: defaults)
        XCTAssertEqual(CommuteAlertService.loadAlerts(defaults: defaults).map(\.id), ["guest-alert"])

        // Switching to account B isolates alerts so account A's alerts do not leak.
        SharedStore.activateUserSession(uid: "uid-B", in: defaults)
        XCTAssertTrue(CommuteAlertService.loadAlerts(defaults: defaults).isEmpty)

        // Switching back to account A restores account A's commute alert.
        SharedStore.activateUserSession(uid: "uid-A", in: defaults)
        XCTAssertEqual(CommuteAlertService.loadAlerts(defaults: defaults).map(\.id), ["guest-alert"])
    }
}

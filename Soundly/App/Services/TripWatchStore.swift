import Foundation
import Observation
import UIKit
@preconcurrency import UserNotifications

/// Ensures scheduled departure alerts render as visible banners & sounds even if Soundly is open in the foreground.
private final class ForegroundNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }
}

/// Single source of truth for the currently watched/notified train across both Home and Saved Routes.
///
/// Enforces strict state invariants:
/// 1. At most one active watched train exists globally (matching ActivityKit's single-train Live Activity rule).
/// 2. Watching a train on any card/tab automatically cancels any prior pending notification & Live Activity.
/// 3. Swapping direction, editing stations/line, deleting a route, switching Home line filters, signing out,
///    resetting preferences, or losing Pro access immediately invalidates any stale watch.
/// 4. Uses `Arrival.stableWatchKey` and `Arrival.effectiveArrivalDate` so 1-2 minute real-time prediction shifts
///    never orphan the watched state.
@MainActor
@Observable
final class TripWatchStore {
    struct ActiveWatch: Equatable {
        enum Source: Equatable {
            case home(stationName: String, transitMethod: TransitMethod?)
            case savedRoute(routeID: String, routeSignature: String)
        }

        let source: Source
        let stableTrainKey: String
        let notificationRequestID: String?
        let headerTitle: String
        let boardingStationName: String
        let lineLabel: String
        var arrivalDate: Date
        var watchedArrival: Arrival
    }

    struct DepartureNotificationPlan: Equatable {
        let fireDate: Date
        let title: String
        let body: String
    }

    static let shared = TripWatchStore()

    private(set) var activeWatch: ActiveWatch?
    private(set) var notificationPermissionWarning: String?
    @ObservationIgnored private let performSystemSideEffects: Bool
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let notificationDelegate = ForegroundNotificationDelegate()

    init(
        performSystemSideEffects: Bool = true,
        defaults: UserDefaults = SharedStore.defaults
    ) {
        self.performSystemSideEffects = performSystemSideEffects
        self.defaults = defaults

        if performSystemSideEffects {
            UNUserNotificationCenter.current().delegate = notificationDelegate
            LiveActivityManager.shared.onActivityEndedNaturally = { [weak self] in
                self?.handleNaturalLiveActivityEnd()
            }
        }
    }

    nonisolated deinit {}

    // MARK: - Queries

    func isWatchingHomeArrival(_ arrival: Arrival, stationName: String) -> Bool {
        guard let activeWatch else { return false }
        guard case .home(let watchedStation, _) = activeWatch.source else { return false }
        return watchedStation == stationName && activeWatch.stableTrainKey == arrival.stableWatchKey
    }

    func isWatchingSavedRouteArrival(_ arrival: Arrival, route: SavedRoute) -> Bool {
        guard let activeWatch else { return false }
        guard case .savedRoute(_, let signature) = activeWatch.source else { return false }
        return signature == route.stateSignature && activeWatch.stableTrainKey == arrival.stableWatchKey
    }

    /// Returns the currently watched `Arrival` for `route` (including future Plan Ahead trains beyond the top 3 chips).
    func watchedSavedRouteArrival(for route: SavedRoute) -> Arrival? {
        guard let activeWatch else { return nil }
        guard case .savedRoute(_, let signature) = activeWatch.source,
              signature == route.stateSignature else {
            return nil
        }
        return activeWatch.watchedArrival
    }

    // MARK: - Mutations

    func toggleHomeWatch(arrival: Arrival, stationName: String, isPro: Bool) {
        guard isPro else { return }
        notificationPermissionWarning = nil

        if isWatchingHomeArrival(arrival, stationName: stationName) {
            cancelActiveWatch()
            return
        }

        cancelActiveWatch()

        let requestID = "soundly-home-watch-\(stationName)-\(arrival.stableWatchKey)"
        let lineLabel = arrival.transitMethod?.rawValue ?? arrival.routeLabel
        let headsignShort = TransitActivityAttributes.compactStationTitle(arrival.tripHeadsign)
        activeWatch = ActiveWatch(
            source: .home(stationName: stationName, transitMethod: arrival.transitMethod),
            stableTrainKey: arrival.stableWatchKey,
            notificationRequestID: requestID,
            headerTitle: "\(lineLabel) to \(headsignShort)",
            boardingStationName: stationName,
            lineLabel: lineLabel,
            arrivalDate: arrival.clampedArrivalDate(),
            watchedArrival: arrival
        )

        guard performSystemSideEffects else { return }

        RideStatsStore.shared.attachWatchedTrainHint(
            boardingStationID: stationName,
            method: arrival.transitMethod,
            destinationStationID: nil
        )

        LiveActivityManager.shared.startActivity(
            for: arrival,
            stationName: stationName
        )

        Task { [weak self] in
            await self?.scheduleHomeDepartureNotification(
                requestID: requestID,
                arrival: arrival,
                stationName: stationName
            )
        }
    }

    func toggleSavedRouteWatch(
        arrival: Arrival,
        route: SavedRoute,
        rideMinutes: Int,
        isPro: Bool
    ) {
        notificationPermissionWarning = nil

        if isWatchingSavedRouteArrival(arrival, route: route) {
            if performSystemSideEffects {
                HapticFeedback.playImpact(style: .light)
            }
            cancelActiveWatch()
            return
        }

        cancelActiveWatch()

        let requestID = "soundly-watch-\(route.id)-\(arrival.stableWatchKey)"
        activeWatch = ActiveWatch(
            source: .savedRoute(routeID: route.id, routeSignature: route.stateSignature),
            stableTrainKey: arrival.stableWatchKey,
            notificationRequestID: requestID,
            headerTitle: route.title,
            boardingStationName: route.originStationID,
            lineLabel: route.transitMethod.rawValue,
            arrivalDate: arrival.clampedArrivalDate(),
            watchedArrival: arrival
        )

        guard performSystemSideEffects else { return }

        RideStatsStore.shared.attachWatchedTrainHint(
            boardingStationID: route.originStationID,
            method: route.transitMethod,
            destinationStationID: route.destinationStationID
        )

        if isPro {
            LiveActivityManager.shared.startActivity(
                for: arrival,
                stationName: route.originStationID,
                destinationOverride: route.destinationStationID,
                rideMinutes: rideMinutes
            )
            HapticFeedback.playNotification(type: .success)
        } else {
            HapticFeedback.playImpact(style: .medium)
        }

        Task { [weak self] in
            await self?.scheduleDepartureNotification(
                requestID: requestID,
                arrival: arrival,
                route: route,
                isPro: isPro
            )
        }
    }

    func cancelActiveWatch() {
        if let existing = activeWatch {
            if performSystemSideEffects {
                if let notificationID = existing.notificationRequestID {
                    UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [notificationID])
                }
                LiveActivityManager.shared.stopAllActivities()
            }
            activeWatch = nil
        }
    }

    /// Reconciles a Home-originated watch against fresh Home arrivals, active station, and line filter.
    func reconcileHome(
        arrivals: [Arrival],
        stationName: String,
        selectedMethod: TransitMethod,
        isPro: Bool,
        now: Date = .now
    ) {
        guard let current = activeWatch else { return }
        guard case .home(let watchedStation, let watchedTrainMethod) = current.source else { return }

        let graceSeconds = SharedStore.effectiveLiveActivityDismissDelaySeconds(in: defaults)
        if !isPro || watchedStation != stationName || now.timeIntervalSince(current.arrivalDate) >= max(graceSeconds, 1) {
            cancelActiveWatch()
            return
        }

        // If user switched Home filter from All/2 Line -> 1 Line (or vice versa), don't leave an invisible orphan watch
        if selectedMethod != .allRail,
           let watchedTrainMethod,
           watchedTrainMethod != selectedMethod {
            cancelActiveWatch()
            return
        }

        if let updated = arrivals.first(where: { $0.stableWatchKey == current.stableTrainKey }) {
            let stabilized = LiveActivityManager.stabilizedWatchTiming(
                for: updated,
                previousArrivalDate: current.arrivalDate,
                now: now
            )
            let deltaSeconds = abs(stabilized.arrivalDate.timeIntervalSince(current.arrivalDate))
            activeWatch?.watchedArrival = updated
            if deltaSeconds >= 15 {
                activeWatch?.arrivalDate = stabilized.arrivalDate
            }
            if performSystemSideEffects && isPro {
                LiveActivityManager.shared.syncActiveActivity(
                    with: updated,
                    stationName: watchedStation
                )
            }
            if deltaSeconds >= 30,
               performSystemSideEffects,
               let reqID = current.notificationRequestID {
                Task { [weak self] in
                    await self?.scheduleHomeDepartureNotification(
                        requestID: reqID,
                        arrival: updated,
                        stationName: watchedStation
                    )
                }
            }
        }
    }

    /// Strictly reconciles `activeWatch` whenever saved routes, route directions, Pro entitlement,
    /// app foregrounding, or live estimates change so orphaned watches can never survive.
    func reconcile(
        activeRoutes: [SavedRoute],
        estimates: [String: SavedRouteEstimate],
        isPro: Bool,
        now: Date = .now
    ) {
        guard let current = activeWatch else { return }

        let graceSeconds = SharedStore.effectiveLiveActivityDismissDelaySeconds(in: defaults)
        if now.timeIntervalSince(current.arrivalDate) >= max(graceSeconds, 1) {
            cancelActiveWatch()
            return
        }

        switch current.source {
        case .home:
            if !isPro {
                cancelActiveWatch()
            }

        case .savedRoute(let routeID, let watchedSignature):
            guard let liveRoute = activeRoutes.first(where: { $0.id == routeID }),
                  liveRoute.stateSignature == watchedSignature else {
                cancelActiveWatch()
                return
            }

            if let est = estimates[routeID],
               est.matches(liveRoute),
               let updatedTrain = est.upcomingArrivals.first(where: { $0.stableWatchKey == current.stableTrainKey }) {
                let stabilized = LiveActivityManager.stabilizedWatchTiming(
                    for: updatedTrain,
                    previousArrivalDate: current.arrivalDate,
                    now: now
                )
                activeWatch?.watchedArrival = updatedTrain
                if performSystemSideEffects && isPro {
                    LiveActivityManager.shared.syncActiveActivity(
                        with: updatedTrain,
                        stationName: liveRoute.originStationID
                    )
                }
                if abs(stabilized.arrivalDate.timeIntervalSince(current.arrivalDate)) >= 30 {
                    activeWatch?.arrivalDate = stabilized.arrivalDate
                    if performSystemSideEffects, let reqID = current.notificationRequestID {
                        Task { [weak self] in
                            await self?.scheduleDepartureNotification(
                                requestID: reqID,
                                arrival: updatedTrain,
                                route: liveRoute,
                                isPro: isPro
                            )
                        }
                    }
                }
            }

            if !isPro && performSystemSideEffects {
                LiveActivityManager.shared.stopAllActivities()
            }
        }
    }

    /// Checks expiration immediately when returning to foreground even before network refreshes finish.
    func expireIfPastArrival(now: Date = .now) {
        guard let current = activeWatch else { return }
        let graceSeconds = SharedStore.effectiveLiveActivityDismissDelaySeconds(in: defaults)
        if now.timeIntervalSince(current.arrivalDate) >= max(graceSeconds, 1) {
            cancelActiveWatch()
        }
    }

    private func handleNaturalLiveActivityEnd() {
        guard activeWatch != nil else { return }
        // Both Home and Saved Route watches carry a local departure notification; clear once past arrival + grace.
        expireIfPastArrival()
    }

    /// Re-evaluates and updates any pending local departure notification immediately when the user
    /// changes their preferred Departure Lead Time in Settings.
    func refreshScheduledNotification() {
        guard performSystemSideEffects,
              let current = activeWatch,
              let requestID = current.notificationRequestID else {
            return
        }

        Task { [weak self] in
            guard let self else { return }
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            guard settings.authorizationStatus == .authorized
                || settings.authorizationStatus == .provisional
                || settings.authorizationStatus == .ephemeral,
                  self.activeWatch?.notificationRequestID == requestID else {
                return
            }

            center.removePendingNotificationRequests(withIdentifiers: [requestID])
            let leadMinutes = SharedStore.effectiveDepartureAlertLeadMinutes(in: self.defaults)
            guard let plan = Self.makeDepartureNotificationPlan(
                headerTitle: current.headerTitle,
                boardingStationName: current.boardingStationName,
                lineLabel: current.lineLabel,
                arrival: current.watchedArrival,
                leadMinutes: leadMinutes
            ) else {
                return
            }

            let content = UNMutableNotificationContent()
            content.title = plan.title
            content.body = plan.body
            content.sound = .default

            let interval = max(1, plan.fireDate.timeIntervalSinceNow)
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
            let request = UNNotificationRequest(identifier: requestID, content: content, trigger: trigger)
            try? await center.add(request)
        }
    }

    static func makeDepartureNotificationPlan(
        headerTitle: String,
        boardingStationName: String,
        lineLabel: String,
        arrival: Arrival,
        leadMinutes: Int = SharedStore.defaultDepartureLeadMinutes,
        now: Date = .now
    ) -> DepartureNotificationPlan? {
        let boardDate = arrival.clampedArrivalDate(now: now)
        let secondsUntilBoard = boardDate.timeIntervalSince(now)

        // Skip scheduling a redundant delayed alert if the train is already boarding (< 60s away)
        guard secondsUntilBoard > 60 else { return nil }

        let clampedLeadMinutes = max(1, leadMinutes)
        let leadSeconds = TimeInterval(clampedLeadMinutes * 60)
        let originShort = TransitActivityAttributes.compactStationTitle(boardingStationName)
        let clockText = arrival.clockTimeText

        if secondsUntilBoard >= leadSeconds {
            let fireDate = boardDate.addingTimeInterval(-leadSeconds)
            return DepartureNotificationPlan(
                fireDate: fireDate,
                title: "\(headerTitle) · Leave Soon",
                body: "Board the \(clockText) \(lineLabel) train at \(originShort) in \(clampedLeadMinutes) min."
            )
        } else {
            // Train is inside the lead-time window (> 1m away): alert 60s before arrival (or in 4s if < 70s away)
            let fireDate = max(now.addingTimeInterval(4), boardDate.addingTimeInterval(-60))
            let minsAtFire = max(1, Int((boardDate.timeIntervalSince(fireDate) / 60).rounded()))
            return DepartureNotificationPlan(
                fireDate: fireDate,
                title: "\(headerTitle) · Boarding Soon",
                body: "Your \(clockText) \(lineLabel) train arrives at \(originShort) in ~\(minsAtFire)m."
            )
        }
    }

    private func scheduleHomeDepartureNotification(
        requestID: String,
        arrival: Arrival,
        stationName: String
    ) async {
        let center = UNUserNotificationCenter.current()
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false

        guard activeWatch?.notificationRequestID == requestID, granted else { return }

        center.removePendingNotificationRequests(withIdentifiers: [requestID])

        let lineLabel = arrival.transitMethod?.rawValue ?? arrival.routeLabel
        let headsignShort = TransitActivityAttributes.compactStationTitle(arrival.tripHeadsign)
        let leadMinutes = SharedStore.effectiveDepartureAlertLeadMinutes(in: defaults)
        guard let plan = Self.makeDepartureNotificationPlan(
            headerTitle: "\(lineLabel) to \(headsignShort)",
            boardingStationName: stationName,
            lineLabel: lineLabel,
            arrival: arrival,
            leadMinutes: leadMinutes
        ) else {
            return
        }

        let content = UNMutableNotificationContent()
        content.title = plan.title
        content.body = plan.body
        content.sound = .default

        let interval = max(1, plan.fireDate.timeIntervalSinceNow)
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
        let request = UNNotificationRequest(identifier: requestID, content: content, trigger: trigger)
        try? await center.add(request)
    }

    private func scheduleDepartureNotification(
        requestID: String,
        arrival: Arrival,
        route: SavedRoute,
        isPro: Bool
    ) async {
        let center = UNUserNotificationCenter.current()
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false

        // Verify this exact watch is still active after the async authorization hop
        guard activeWatch?.notificationRequestID == requestID else { return }

        guard granted else {
            notificationPermissionWarning = "Enable Notifications in iOS Settings to receive departure alerts."
            if !isPro {
                activeWatch = nil
            }
            return
        }

        center.removePendingNotificationRequests(withIdentifiers: [requestID])

        let leadMinutes = SharedStore.effectiveDepartureAlertLeadMinutes(in: defaults)
        guard let plan = Self.makeDepartureNotificationPlan(
            headerTitle: route.title,
            boardingStationName: route.originStationID,
            lineLabel: route.transitMethod.rawValue,
            arrival: arrival,
            leadMinutes: leadMinutes
        ) else {
            return
        }

        let content = UNMutableNotificationContent()
        content.title = plan.title
        content.body = plan.body
        content.sound = .default

        let interval = max(1, plan.fireDate.timeIntervalSinceNow)
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
        let request = UNNotificationRequest(identifier: requestID, content: content, trigger: trigger)
        try? await center.add(request)
    }
}

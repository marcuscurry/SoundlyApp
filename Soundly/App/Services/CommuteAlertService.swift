import BackgroundTasks
import Foundation
@preconcurrency import UserNotifications

/// Smart commute alerts for a rider's usual train.
///
/// - **Leave now** reminders are weekly repeating local notifications, so they fire even if the app never runs.
/// - **Delay** alerts run a live check shortly before the usual train (via `BGAppRefreshTask` and whenever the app
///   becomes active). iOS decides when background refreshes actually run, so delay alerts are best-effort.
enum CommuteAlertService {
    static let backgroundTaskIdentifier = "net.rozar.soundly.commute-check"
    private static let requestPrefix = "soundly-commute-"
    private static let notifiedDelayKeyPrefix = "commuteDelayNotified."

    // MARK: - Storage

    static func loadAlerts(defaults: UserDefaults = SharedStore.defaults) -> [CommuteAlert] {
        CommuteAlert.decodeList(from: defaults.data(forKey: SharedStore.commuteAlertsKey))
    }

    static func saveAlerts(_ alerts: [CommuteAlert], defaults: UserDefaults = SharedStore.defaults) {
        if let data = CommuteAlert.encodeList(alerts) {
            defaults.set(data, forKey: SharedStore.commuteAlertsKey)
            if let activeUID = SharedStore.activeSignedInUID(in: defaults) {
                defaults.set(data, forKey: SharedStore.scopedKey(SharedStore.commuteAlertsKey, forUID: activeUID))
            }
        }
    }

    private static func savedRoute(id: String, defaults: UserDefaults) -> SavedRoute? {
        let raw = defaults.string(forKey: SharedStore.savedRoutesKey) ?? "[]"
        let allRoutes = SavedRoute.decodeList(from: raw)
        let activeRoutes = ProAccessRules.partitionedRoutes(
            allRoutes,
            isPro: ProAccessRules.isProEnabled(in: defaults)
        ).active
        return activeRoutes.first { $0.id == id }
    }

    private static func resolvedRoute(for alert: CommuteAlert, defaults: UserDefaults) -> SavedRoute? {
        guard let base = savedRoute(id: alert.routeID, defaults: defaults) else { return nil }
        return alert.resolvedRoute(matching: base)
    }

    /// Scheduled ride time between the alert's saved-route origin and destination (0 if unknown).
    static func rideMinutes(for alert: CommuteAlert, defaults: UserDefaults = SharedStore.defaults) -> Int {
        resolvedRoute(for: alert, defaults: defaults)?.plan?.rideMinutes ?? 0
    }

    /// Removes all saved alerts tied to a deleted `SavedRoute` and refreshes scheduled notifications.
    static func removeAlerts(forRouteID routeID: String, defaults: UserDefaults = SharedStore.defaults) async {
        let existing = loadAlerts(defaults: defaults)
        let remaining = existing.filter { $0.routeID != routeID }
        guard remaining.count != existing.count else { return }
        saveAlerts(remaining, defaults: defaults)
        await rescheduleAll(defaults: defaults)
    }

    /// Cancels all pending weekly commute reminders and background delay-check tasks (used on sign-out / delete).
    static func cancelAllScheduledNotificationsAndTasks() async {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: backgroundTaskIdentifier)
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        let matching = pending.map(\.identifier).filter { $0.hasPrefix(requestPrefix) }
        if !matching.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: matching)
        }
        let delivered = await center.deliveredNotifications()
        let deliveredMatching = delivered.map { $0.request.identifier }.filter { $0.hasPrefix(requestPrefix) }
        if !deliveredMatching.isEmpty {
            center.removeDeliveredNotifications(withIdentifiers: deliveredMatching)
        }
    }

    // MARK: - Background Task

    /// Must be called before the app finishes launching.
    static func registerBackgroundTask() {
        // Run the launch handler on the main queue because this module defaults to MainActor isolation.
        BGTaskScheduler.shared.register(forTaskWithIdentifier: backgroundTaskIdentifier, using: .main) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            handleBackgroundRefresh(refreshTask)
        }
    }

    private static func handleBackgroundRefresh(_ task: BGAppRefreshTask) {
        scheduleNextBackgroundCheck()
        let work = Task {
            await runDelayCheck()
            task.setTaskCompleted(success: true)
        }
        task.expirationHandler = {
            work.cancel()
            task.setTaskCompleted(success: false)
        }
    }

    static func scheduleNextBackgroundCheck(now: Date = .now) {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: backgroundTaskIdentifier)
        guard let next = CommuteAlertPlanner.nextDelayCheckDate(
            for: loadAlerts(),
            after: now,
            rideMinutes: { rideMinutes(for: $0, defaults: SharedStore.defaults) }
        ) else { return }
        let request = BGAppRefreshTaskRequest(identifier: backgroundTaskIdentifier)
        request.earliestBeginDate = next
        try? BGTaskScheduler.shared.submit(request)
    }

    // MARK: - Scheduling

    /// Requests notification permission if needed. Returns whether alerts can be delivered.
    @discardableResult
    static func ensureNotificationPermission() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            return true
        case .notDetermined:
            return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        default:
            return false
        }
    }

    /// Rebuilds every weekly "leave now" reminder and the next background delay check from saved alerts.
    static func rescheduleAll(defaults: UserDefaults = SharedStore.defaults) async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        let stale = pending.map(\.identifier).filter { $0.hasPrefix(requestPrefix) }
        center.removePendingNotificationRequests(withIdentifiers: stale)

        let alerts = loadAlerts(defaults: defaults)

        for alert in alerts where alert.isEnabled && alert.notifyLeaveNow {
            guard let route = resolvedRoute(for: alert, defaults: defaults) else { continue }
            let ride = route.plan?.rideMinutes ?? 0
            let originName = TransitActivityAttributes.compactStationTitle(route.originStationID)
            let destinationName = TransitActivityAttributes.compactStationTitle(route.destinationStationID)
            for minutesBefore in alert.reminderMinutesBefore {
                let message = CommuteAlertPlanner.leaveNowContent(
                    for: alert,
                    minutesBefore: minutesBefore,
                    originName: originName,
                    destinationName: destinationName,
                    routeTitle: route.title,
                    rideMinutes: ride
                )
                for weekday in alert.weekdays {
                    let slot = CommuteAlertPlanner.leaveNowSlot(
                        for: alert,
                        weekday: weekday,
                        leadMinutes: minutesBefore,
                        rideMinutes: ride
                    )
                    var components = DateComponents()
                    components.weekday = slot.weekday
                    components.hour = slot.minuteOfDay / 60
                    components.minute = slot.minuteOfDay % 60

                    let content = UNMutableNotificationContent()
                    content.title = message.title
                    content.body = message.body
                    content.sound = .default

                    let request = UNNotificationRequest(
                        identifier: "\(requestPrefix)leave-\(alert.id)-\(weekday)-\(minutesBefore)",
                        content: content,
                        trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: true)
                    )
                    try? await center.add(request)
                }
            }
        }

        scheduleNextBackgroundCheck()
    }

    // MARK: - Delay Check

    /// Checks live arrivals for every alert currently inside its delay window and posts a delay notification.
    static func runDelayCheck(now: Date = .now, defaults: UserDefaults = SharedStore.defaults) async {
        let api = TransitAPI()
        for alert in loadAlerts(defaults: defaults) {
            if Task.isCancelled { return }
            guard let route = resolvedRoute(for: alert, defaults: defaults),
                  let plan = route.plan,
                  let trainDate = CommuteAlertPlanner.boardingDateInDelayCheckWindow(
                      alert: alert,
                      now: now,
                      rideMinutes: plan.rideMinutes
                  ),
                  let arrivals = try? await api.fetchArrivals(stopID: plan.originStopID, method: .allRail) else {
                continue
            }

            let matching = plan.matchingArrivals(from: arrivals)
            guard let usual = CommuteAlertPlanner.usualTrain(in: matching, near: trainDate) else { continue }

            let delay = CommuteAlertPlanner.delayMinutes(for: usual)
            guard delay >= CommuteAlertPlanner.delayThresholdMinutes else { continue }

            let dayKey = notifiedDelayKey(alertID: alert.id, now: now)
            let lastNotified = defaults.integer(forKey: dayKey)
            // Only re-notify when the delay has grown meaningfully since the last alert.
            guard lastNotified == 0 || delay >= lastNotified + CommuteAlertPlanner.delayThresholdMinutes else { continue }
            defaults.set(delay, forKey: dayKey)

            let content = UNMutableNotificationContent()
            content.title = "Your \(alert.boardingClockText(rideMinutes: plan.rideMinutes)) train is \(delay) min late"
            content.body = "\(route.title): now expected at \(usual.clockTimeText). You have a little extra time."
            content.sound = .default
            let request = UNNotificationRequest(
                identifier: "\(requestPrefix)delay-\(alert.id)-\(delay)",
                content: content,
                trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
            )
            try? await UNUserNotificationCenter.current().add(request)
        }
    }

    private static func notifiedDelayKey(alertID: String, now: Date) -> String {
        let components = Calendar.current.dateComponents([.year, .month, .day], from: now)
        return "\(notifiedDelayKeyPrefix)\(alertID).\(components.year ?? 0)-\(components.month ?? 0)-\(components.day ?? 0)"
    }
}

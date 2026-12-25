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
        /// Non-nil only once the watched train has actually displayed `'Boarding'` at `boardingStationName`.
        var boardingObservedAt: Date? = nil
    }

    struct DepartureNotificationPlan: Equatable {
        let fireDate: Date
        let title: String
        let body: String
    }

    static let shared = TripWatchStore()
    /// Maximum window after a watched train showed `'Boarding'` during which we still ask about timing accuracy.
    static let arrivalFeedbackMaxPromptAgeSeconds: TimeInterval = 45 * 60
    /// Platform dwell duration after `'Boarding'` first appears before prompting if the train is still holding at the platform.
    static let postBoardingPromptDwellSeconds: TimeInterval = 25
    private static let maxStoredPromptedTrainIDs = 30

    private struct PersistedWatchSnapshot: Codable, Equatable {
        let context: WatchedTrainFeedbackContext
        let boardingObservedAtTimeMs: Int64?
    }

    private(set) var activeWatch: ActiveWatch?
    private(set) var notificationPermissionWarning: String?
    /// Populated once a watched/notified train reaches its station arrival time so the UI can ask about accuracy.
    private(set) var pendingArrivalFeedback: WatchedTrainFeedbackContext?
    /// Holds the 1-tap rating briefly so the card can offer an optional "Add Note" action before dismissing.
    private(set) var submittedArrivalFeedbackRating: ArrivalAccuracyRating?

    @ObservationIgnored private let performSystemSideEffects: Bool
    @ObservationIgnored private let persistArrivalFeedbackState: Bool
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let notificationDelegate = ForegroundNotificationDelegate()
    @ObservationIgnored private var promptedTrainIDs: Set<String> = []
    @ObservationIgnored private var feedbackConfirmationDismissTask: Task<Void, Never>?

    init(
        performSystemSideEffects: Bool = true,
        defaults: UserDefaults = SharedStore.defaults,
        persistArrivalFeedbackState: Bool? = nil
    ) {
        self.performSystemSideEffects = performSystemSideEffects
        self.defaults = defaults
        let shouldPersist = persistArrivalFeedbackState ?? performSystemSideEffects
        self.persistArrivalFeedbackState = shouldPersist

        if shouldPersist {
            let savedIDs = defaults.stringArray(forKey: SharedStore.promptedWatchedTrainIDsKey) ?? []
            self.promptedTrainIDs = Set(savedIDs)
        }

        if performSystemSideEffects {
            UNUserNotificationCenter.current().delegate = notificationDelegate
            LiveActivityManager.shared.onActivityEndedNaturally = { [weak self] in
                self?.handleNaturalLiveActivityEnd()
            }
            LiveActivityManager.shared.onTrackedTrainTelemetryUpdated = { [weak self] arrival, stationName, now in
                self?.ingestLiveTelemetry(arrival: arrival, stationName: stationName, now: now)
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
        notificationPermissionWarning = nil

        if isWatchingHomeArrival(arrival, stationName: stationName) {
            cancelActiveWatch()
            return
        }

        cancelActiveWatch()

        let requestID = "soundly-home-watch-\(stationName)-\(arrival.stableWatchKey)"
        let lineLabel = arrival.transitMethod?.rawValue ?? arrival.routeLabel
        let headsignShort = TransitActivityAttributes.compactStationTitle(arrival.tripHeadsign)
        let now = Date.now
        activeWatch = ActiveWatch(
            source: .home(stationName: stationName, transitMethod: arrival.transitMethod),
            stableTrainKey: arrival.stableWatchKey,
            notificationRequestID: requestID,
            headerTitle: "\(lineLabel) to \(headsignShort)",
            boardingStationName: stationName,
            lineLabel: lineLabel,
            arrivalDate: arrival.clampedArrivalDate(now: now),
            watchedArrival: arrival,
            boardingObservedAt: arrival.isShowingBoarding(atStationNamed: stationName, now: now) ? now : nil
        )
        persistActiveWatchSnapshot()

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
        HapticFeedback.playNotification(type: .success)

        Task { [weak self] in
            await self?.scheduleHomeDepartureNotification(
                requestID: requestID,
                arrival: arrival,
                stationName: stationName,
                isPro: isPro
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
        let resolvedMethod = arrival.transitMethod ?? route.transitMethod
        let resolvedLineLabel = resolvedMethod.rawValue
        let now = Date.now
        activeWatch = ActiveWatch(
            source: .savedRoute(routeID: route.id, routeSignature: route.stateSignature),
            stableTrainKey: arrival.stableWatchKey,
            notificationRequestID: requestID,
            headerTitle: route.title,
            boardingStationName: route.originStationID,
            lineLabel: resolvedLineLabel,
            arrivalDate: arrival.clampedArrivalDate(now: now),
            watchedArrival: arrival,
            boardingObservedAt: arrival.isShowingBoarding(atStationNamed: route.originStationID, now: now) ? now : nil
        )
        persistActiveWatchSnapshot()

        guard performSystemSideEffects else { return }

        RideStatsStore.shared.attachWatchedTrainHint(
            boardingStationID: route.originStationID,
            method: resolvedMethod,
            destinationStationID: route.destinationStationID
        )

        LiveActivityManager.shared.startActivity(
            for: arrival,
            stationName: route.originStationID,
            destinationOverride: route.destinationStationID,
            rideMinutes: rideMinutes
        )
        HapticFeedback.playNotification(type: .success)

        Task { [weak self] in
            await self?.scheduleDepartureNotification(
                requestID: requestID,
                arrival: arrival,
                route: route,
                isPro: isPro
            )
        }
    }

    func cancelActiveWatch(clearPendingFeedback: Bool = false) {
        let existingNotificationID = activeWatch?.notificationRequestID
        activeWatch = nil

        if performSystemSideEffects {
            if let notificationID = existingNotificationID {
                UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [notificationID])
            }
            Task {
                let center = UNUserNotificationCenter.current()
                let pending = await center.pendingNotificationRequests()
                let watchIDs = pending.map(\.identifier).filter {
                    $0.hasPrefix("soundly-watch-") || $0.hasPrefix("soundly-home-watch-")
                }
                if !watchIDs.isEmpty {
                    center.removePendingNotificationRequests(withIdentifiers: watchIDs)
                }
            }
            LiveActivityManager.shared.stopAllActivities()
        }
        clearPersistedWatchSnapshot()
        if clearPendingFeedback {
            dismissArrivalFeedbackPrompt()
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

        if watchedStation != stationName {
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

        let graceSeconds = SharedStore.effectiveLiveActivityDismissDelaySeconds(in: defaults)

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

            updateBoardingObservationAndPromptIfReady(latestArrival: updated, now: now)
            persistActiveWatchSnapshot()

            if performSystemSideEffects {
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
                        stationName: watchedStation,
                        isPro: isPro
                    )
                }
            }

            if let latestWatch = activeWatch,
               latestWatch.boardingObservedAt != nil,
               !updated.isShowingBoarding(atStationNamed: watchedStation, now: now),
               now.timeIntervalSince(latestWatch.arrivalDate) >= max(graceSeconds, 1) {
                cancelActiveWatch()
            } else if let latestWatch = activeWatch,
                      now.timeIntervalSince(latestWatch.arrivalDate) >= Self.arrivalFeedbackMaxPromptAgeSeconds {
                cancelActiveWatch()
            }
        } else {
            // The watched train is no longer on the upcoming/boarding board (e.g., finished boarding and departed).
            updateBoardingObservationAndPromptIfReady(latestArrival: nil, now: now)

            if current.boardingObservedAt != nil {
                if graceSeconds <= 0 || now.timeIntervalSince(current.arrivalDate) >= graceSeconds {
                    cancelActiveWatch()
                }
            } else if now.timeIntervalSince(current.arrivalDate) >= max(graceSeconds, 1) {
                cancelActiveWatch()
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

        switch current.source {
        case .home:
            evaluateArrivalPromptIfArrived(now: now)
            if current.boardingObservedAt != nil,
               now.timeIntervalSince(current.arrivalDate) >= max(graceSeconds, 1) {
                cancelActiveWatch()
            } else if now.timeIntervalSince(current.arrivalDate) >= Self.arrivalFeedbackMaxPromptAgeSeconds {
                cancelActiveWatch()
            }

        case .savedRoute(let routeID, let watchedSignature):
            guard let liveRoute = activeRoutes.first(where: { $0.id == routeID }),
                  liveRoute.stateSignature == watchedSignature else {
                cancelActiveWatch()
                return
            }

            if let est = estimates[routeID], est.matches(liveRoute) {
                if let updatedTrain = est.upcomingArrivals.first(where: { $0.stableWatchKey == current.stableTrainKey }) {
                    let stabilized = LiveActivityManager.stabilizedWatchTiming(
                        for: updatedTrain,
                        previousArrivalDate: current.arrivalDate,
                        now: now
                    )
                    activeWatch?.watchedArrival = updatedTrain
                    if performSystemSideEffects {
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
                    updateBoardingObservationAndPromptIfReady(latestArrival: updatedTrain, now: now)
                    persistActiveWatchSnapshot()

                    if let latestWatch = activeWatch,
                       latestWatch.boardingObservedAt != nil,
                       !updatedTrain.isShowingBoarding(atStationNamed: liveRoute.originStationID, now: now),
                       now.timeIntervalSince(latestWatch.arrivalDate) >= max(graceSeconds, 1) {
                        cancelActiveWatch()
                        return
                    } else if let latestWatch = activeWatch,
                              now.timeIntervalSince(latestWatch.arrivalDate) >= Self.arrivalFeedbackMaxPromptAgeSeconds {
                        cancelActiveWatch()
                        return
                    }
                } else {
                    // Estimate refreshed for this route and the watched train is no longer upcoming/boarding (departed).
                    updateBoardingObservationAndPromptIfReady(latestArrival: nil, now: now)
                    if current.boardingObservedAt != nil {
                        if graceSeconds <= 0 || now.timeIntervalSince(current.arrivalDate) >= graceSeconds {
                            cancelActiveWatch()
                            return
                        }
                    } else if now.timeIntervalSince(current.arrivalDate) >= max(graceSeconds, 1) {
                        cancelActiveWatch()
                        return
                    }
                }
            } else {
                evaluateArrivalPromptIfArrived(now: now)
                if now.timeIntervalSince(current.arrivalDate) >= max(graceSeconds, 120) {
                    cancelActiveWatch()
                    return
                }
            }
        }
    }

    /// Ingests live 12-second telemetry from `LiveActivityManager` so `'Boarding'` at the selected station
    /// is recorded even when the user is viewing another tab or Lock Screen Live Activity.
    func ingestLiveTelemetry(arrival: Arrival, stationName: String, now: Date = .now) {
        guard let current = activeWatch else { return }
        let targetCompact = TransitActivityAttributes.compactStationTitle(current.boardingStationName)
        let incomingCompact = TransitActivityAttributes.compactStationTitle(stationName)
        guard targetCompact == incomingCompact,
              arrival.stableWatchKey == current.stableTrainKey else {
            return
        }

        let stabilized = LiveActivityManager.stabilizedWatchTiming(
            for: arrival,
            previousArrivalDate: current.arrivalDate,
            now: now
        )
        activeWatch?.watchedArrival = arrival
        if abs(stabilized.arrivalDate.timeIntervalSince(current.arrivalDate)) >= 15 {
            activeWatch?.arrivalDate = stabilized.arrivalDate
        }
        updateBoardingObservationAndPromptIfReady(latestArrival: arrival, now: now)
        persistActiveWatchSnapshot()
    }

    /// Checks post-boarding prompt eligibility and expiration when returning to foreground.
    func expireIfPastArrival(now: Date = .now) {
        evaluateArrivalPromptIfArrived(now: now)
        guard let current = activeWatch else { return }
        let graceSeconds = SharedStore.effectiveLiveActivityDismissDelaySeconds(in: defaults)
        if current.boardingObservedAt != nil {
            if now.timeIntervalSince(current.arrivalDate) >= max(graceSeconds, 1) {
                cancelActiveWatch()
            }
        } else if now.timeIntervalSince(current.arrivalDate) >= max(graceSeconds, 180) {
            // Do not nuke an active watch 1s past ETA before the foreground poll can observe `'Boarding'`;
            // only clean up un-boarded watches after a 3-minute offline window.
            cancelActiveWatch()
        }
    }

    // MARK: - Watched Train Arrival Accuracy Prompt (Strictly Post-Boarding)

    /// Evaluates whether the active (or persisted background) watched train has already shown `'Boarding'`
    /// at the selected station and subsequently completed its boarding phase.
    func evaluateArrivalPromptIfArrived(now: Date = .now) {
        if let current = activeWatch {
            guard let boardingStart = current.boardingObservedAt else {
                return
            }
            let stillBoarding = current.watchedArrival.isShowingBoarding(
                atStationNamed: current.boardingStationName,
                now: now
            )
            let dwellElapsed = now.timeIntervalSince(boardingStart)
            guard !stillBoarding || dwellElapsed >= Self.postBoardingPromptDwellSeconds else {
                return
            }
            queueArrivalPromptIfEligible(from: current, boardingStart: boardingStart, now: now)
            return
        }

        guard persistArrivalFeedbackState,
              let data = defaults.data(forKey: SharedStore.persistedWatchedTrainSnapshotKey),
              let snapshot = try? JSONDecoder().decode(PersistedWatchSnapshot.self, from: data) else {
            return
        }

        // Strict rule: never prompt from a persisted snapshot unless `'Boarding'` at the selected station was observed.
        guard let boardingMs = snapshot.boardingObservedAtTimeMs else {
            if now.timeIntervalSince(snapshot.context.expectedArrivalDate) > Self.arrivalFeedbackMaxPromptAgeSeconds {
                clearPersistedWatchSnapshot()
            }
            return
        }

        let boardingDate = Date(timeIntervalSince1970: TimeInterval(boardingMs) / 1_000)
        let elapsedSinceBoarding = now.timeIntervalSince(boardingDate)
        guard elapsedSinceBoarding >= Self.postBoardingPromptDwellSeconds else {
            return
        }

        clearPersistedWatchSnapshot()
        guard elapsedSinceBoarding <= Self.arrivalFeedbackMaxPromptAgeSeconds,
              !promptedTrainIDs.contains(snapshot.context.id) else {
            return
        }

        let refreshedContext = WatchedTrainFeedbackContext(
            id: snapshot.context.id,
            boardingStationName: snapshot.context.boardingStationName,
            lineLabel: snapshot.context.lineLabel,
            headsign: snapshot.context.headsign,
            tripID: snapshot.context.tripID,
            vehicleID: snapshot.context.vehicleID,
            scheduledArrivalTimeMs: snapshot.context.scheduledArrivalTimeMs,
            predictedArrivalTimeMs: snapshot.context.predictedArrivalTimeMs,
            expectedArrivalTimeMs: snapshot.context.expectedArrivalTimeMs,
            promptedAtTimeMs: Int64(now.timeIntervalSince1970 * 1_000),
            isRealtimePredicted: snapshot.context.isRealtimePredicted
        )
        recordPromptedTrainID(refreshedContext.id)
        OnboardingTipStore.shared.unlockMilestone(.firstWatchedTrainCompleted)
        feedbackConfirmationDismissTask?.cancel()
        submittedArrivalFeedbackRating = nil
        pendingArrivalFeedback = refreshedContext
    }

    private func updateBoardingObservationAndPromptIfReady(
        latestArrival: Arrival?,
        now: Date
    ) {
        guard var current = activeWatch else { return }

        if let latestArrival {
            let currentlyBoarding = latestArrival.isShowingBoarding(
                atStationNamed: current.boardingStationName,
                now: now
            )
            if currentlyBoarding {
                if current.boardingObservedAt == nil {
                    current.boardingObservedAt = now
                    activeWatch?.boardingObservedAt = now
                }
                if let boardingStart = current.boardingObservedAt,
                   now.timeIntervalSince(boardingStart) >= Self.postBoardingPromptDwellSeconds {
                    queueArrivalPromptIfEligible(from: current, boardingStart: boardingStart, now: now)
                }
            } else if let boardingStart = current.boardingObservedAt {
                // Train previously showed `'Boarding'` at the selected station and has now moved past `'Boarding'`.
                queueArrivalPromptIfEligible(from: current, boardingStart: boardingStart, now: now)
            }
        } else if let boardingStart = current.boardingObservedAt {
            // Train previously showed `'Boarding'` at the selected station and has now departed the arrival board.
            queueArrivalPromptIfEligible(from: current, boardingStart: boardingStart, now: now)
        }
    }

    private func queueArrivalPromptIfEligible(
        from watch: ActiveWatch,
        boardingStart: Date,
        now: Date
    ) {
        let elapsedSinceBoarding = now.timeIntervalSince(boardingStart)
        guard elapsedSinceBoarding >= 0 else { return }
        let context = Self.makeFeedbackContext(from: watch, promptedAt: now)
        clearPersistedWatchSnapshot()
        guard elapsedSinceBoarding <= Self.arrivalFeedbackMaxPromptAgeSeconds,
              !promptedTrainIDs.contains(context.id) else {
            return
        }
        recordPromptedTrainID(context.id)
        OnboardingTipStore.shared.unlockMilestone(.firstWatchedTrainCompleted)
        feedbackConfirmationDismissTask?.cancel()
        submittedArrivalFeedbackRating = nil
        pendingArrivalFeedback = context
        if performSystemSideEffects {
            HapticFeedback.playImpact(style: .light)
        }
    }

    func markArrivalFeedbackSubmitted(
        rating: ArrivalAccuracyRating,
        autoDismissAfterSeconds: TimeInterval? = 4.5
    ) {
        guard pendingArrivalFeedback != nil else { return }
        submittedArrivalFeedbackRating = rating
        feedbackConfirmationDismissTask?.cancel()
        if let delay = autoDismissAfterSeconds, delay > 0 {
            feedbackConfirmationDismissTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self?.dismissArrivalFeedbackPrompt()
            }
        }
    }

    func dismissArrivalFeedbackPrompt() {
        feedbackConfirmationDismissTask?.cancel()
        feedbackConfirmationDismissTask = nil
        pendingArrivalFeedback = nil
        submittedArrivalFeedbackRating = nil
    }

    #if DEBUG
    func previewArrivalFeedbackPrompt(now: Date = .now) {
        let nowMs = Int64(now.timeIntervalSince1970 * 1_000)
        feedbackConfirmationDismissTask?.cancel()
        submittedArrivalFeedbackRating = nil
        pendingArrivalFeedback = WatchedTrainFeedbackContext(
            id: "debug-preview-\(nowMs)",
            boardingStationName: "Capitol Hill",
            lineLabel: "1 Line",
            headsign: "Lynnwood City Center",
            tripID: "dbg-trip-100",
            vehicleID: "182",
            scheduledArrivalTimeMs: nowMs - 60_000,
            predictedArrivalTimeMs: nowMs,
            expectedArrivalTimeMs: nowMs,
            promptedAtTimeMs: nowMs,
            isRealtimePredicted: true
        )
    }
    #endif

    private static func makeFeedbackContext(
        from watch: ActiveWatch,
        promptedAt: Date
    ) -> WatchedTrainFeedbackContext {
        let watchID = "\(watch.boardingStationName)|\(watch.stableTrainKey)"
        let arrival = watch.watchedArrival
        return WatchedTrainFeedbackContext(
            id: watchID,
            boardingStationName: watch.boardingStationName,
            lineLabel: watch.lineLabel,
            headsign: TransitActivityAttributes.compactStationTitle(arrival.tripHeadsign),
            tripID: arrival.tripID ?? "",
            vehicleID: arrival.vehicleID ?? "",
            scheduledArrivalTimeMs: arrival.scheduledArrivalTimeMs,
            predictedArrivalTimeMs: arrival.validObaBaselineArrivalTimeMs ?? arrival.predictedArrivalTimeMs ?? 0,
            expectedArrivalTimeMs: Int64(watch.arrivalDate.timeIntervalSince1970 * 1_000),
            promptedAtTimeMs: Int64(promptedAt.timeIntervalSince1970 * 1_000),
            isRealtimePredicted: arrival.isPredicted
        )
    }

    private func persistActiveWatchSnapshot() {
        guard persistArrivalFeedbackState, let current = activeWatch else { return }
        let boardingMs = current.boardingObservedAt.map { Int64($0.timeIntervalSince1970 * 1_000) }
        let snapshot = PersistedWatchSnapshot(
            context: Self.makeFeedbackContext(from: current, promptedAt: .now),
            boardingObservedAtTimeMs: boardingMs
        )
        if let encoded = try? JSONEncoder().encode(snapshot) {
            defaults.set(encoded, forKey: SharedStore.persistedWatchedTrainSnapshotKey)
        }
    }

    private func clearPersistedWatchSnapshot() {
        guard persistArrivalFeedbackState else { return }
        defaults.removeObject(forKey: SharedStore.persistedWatchedTrainSnapshotKey)
    }

    private func recordPromptedTrainID(_ id: String) {
        promptedTrainIDs.insert(id)
        guard persistArrivalFeedbackState else { return }
        var stored = defaults.stringArray(forKey: SharedStore.promptedWatchedTrainIDsKey) ?? []
        stored.removeAll { $0 == id }
        stored.append(id)
        if stored.count > Self.maxStoredPromptedTrainIDs {
            stored.removeFirst(stored.count - Self.maxStoredPromptedTrainIDs)
        }
        defaults.set(stored, forKey: SharedStore.promptedWatchedTrainIDsKey)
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
        stationName: String,
        isPro: Bool
    ) async {
        let center = UNUserNotificationCenter.current()
        let priorStatus = await center.notificationSettings().authorizationStatus
        if priorStatus == .notDetermined {
            OnboardingTipStore.shared.unlockMilestone(.firstWatchNotificationRequested)
        }
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false

        guard activeWatch?.notificationRequestID == requestID else { return }

        guard granted else {
            notificationPermissionWarning = "Enable Notifications in iOS Settings to receive departure alerts."
            return
        }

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
        let priorStatus = await center.notificationSettings().authorizationStatus
        if priorStatus == .notDetermined {
            OnboardingTipStore.shared.unlockMilestone(.firstWatchNotificationRequested)
        }
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false

        // Verify this exact watch is still active after the async authorization hop
        guard activeWatch?.notificationRequestID == requestID else { return }

        guard granted else {
            notificationPermissionWarning = "Enable Notifications in iOS Settings to receive departure alerts."
            return
        }

        center.removePendingNotificationRequests(withIdentifiers: [requestID])

        let leadMinutes = SharedStore.effectiveDepartureAlertLeadMinutes(in: defaults)
        let resolvedLineLabel = (arrival.transitMethod ?? route.transitMethod).rawValue
        guard let plan = Self.makeDepartureNotificationPlan(
            headerTitle: route.title,
            boardingStationName: route.originStationID,
            lineLabel: resolvedLineLabel,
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

import ActivityKit
import Foundation

@MainActor
final class LiveActivityManager {
    static let shared = LiveActivityManager()

    /// Invoked on MainActor when the tracked Live Activity auto-ends after arrival or is swiped away on the Lock Screen.
    var onActivityEndedNaturally: (() -> Void)?
    /// Invoked on MainActor whenever the 12-second Live Activity telemetry poller receives a fresh matched `Arrival`.
    var onTrackedTrainTelemetryUpdated: ((_ arrival: Arrival, _ stationName: String, _ now: Date) -> Void)?

    private var activePollingTask: Task<Void, Never>?

    private init() {}

    nonisolated deinit {}

    var isLiveActivitiesEnabled: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    func startActivity(
        for arrival: Arrival,
        stationName: String,
        destinationOverride: String? = nil,
        rideMinutes: Int? = nil
    ) {
        guard isLiveActivitiesEnabled else { return }

        cleanUpLingeringActivities()
        stopAllActivities()

        let resolvedLineName = arrival.transitMethod?.rawValue ?? arrival.routeLabel
        let resolvedMethod: TransitMethod = arrival.transitMethod ?? (resolvedLineName.contains("2") ? .line2 : .line1)
        let compactStation = TransitActivityAttributes.compactStationTitle(stationName)
        let compactDest = TransitActivityAttributes.compactStationTitle(destinationOverride ?? arrival.tripHeadsign)
        let startDate = Date.now

        let attributes = TransitActivityAttributes(
            stationName: compactStation,
            shortStationName: TransitActivityAttributes.microStationBadge(stationName),
            destinationName: compactDest,
            lineName: resolvedLineName,
            rideMinutes: rideMinutes
        )

        let milestones = Self.buildApproachMilestones(
            for: arrival,
            boardingStationName: stationName,
            method: resolvedMethod
        )

        let initialTiming = Self.stabilizedWatchTiming(
            for: arrival,
            previousArrivalDate: nil,
            now: startDate
        )

        let initialState = TransitActivityAttributes.ContentState(
            trackingStartDate: startDate,
            arrivalDate: initialTiming.arrivalDate,
            status: Self.cleanStatusLabel(for: arrival),
            realtimeApproachText: arrival.liveApproachStatusText(boardingStationName: stationName),
            realtimeUpdatedAt: .now,
            milestones: milestones,
            minimumRemainingSeconds: initialTiming.minimumRemainingSeconds
        )

        let staleDate = initialTiming.arrivalDate.addingTimeInterval(300)
        let content = ActivityContent(state: initialState, staleDate: staleDate)

        do {
            let activity = try Activity<TransitActivityAttributes>.request(
                attributes: attributes,
                content: content
            )

            let pollStopID = Self.resolvePollingStopID(
                for: arrival,
                stationName: stationName,
                method: resolvedMethod
            )

            activePollingTask = Task { [weak self] in
                await self?.maintainLiveUpdatesAndDismiss(
                    activity: activity,
                    initialArrival: arrival,
                    stationName: stationName,
                    stopID: pollStopID,
                    method: resolvedMethod,
                    trackingStartDate: startDate
                )
            }
        } catch {
            #if DEBUG
            print("Failed to start Live Activity: \(error.localizedDescription)")
            #endif
        }
    }

    func cleanUpLingeringActivities() {
        let now = Date()
        let delaySeconds = SharedStore.effectiveLiveActivityDismissDelaySeconds()
        for activity in Activity<TransitActivityAttributes>.activities {
            if activity.activityState == .active {
                let arrivalDate = activity.content.state.arrivalDate
                if now.timeIntervalSince(arrivalDate) >= delaySeconds {
                    let activeActivity = activity
                    Task {
                        await activeActivity.end(nil, dismissalPolicy: .immediate)
                    }
                }
            }
        }
    }

    func stopAllActivities() {
        activePollingTask?.cancel()
        activePollingTask = nil

        guard isLiveActivitiesEnabled else { return }
        for activity in Activity<TransitActivityAttributes>.activities {
            let activeActivity = activity
            Task {
                await activeActivity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    /// Synchronizes an active Live Activity immediately whenever Home or Saved Routes receives a fresh
    /// foreground arrival snapshot, keeping Dynamic Island and Home rows 100% aligned.
    func syncActiveActivity(
        with arrival: Arrival,
        stationName: String
    ) {
        guard isLiveActivitiesEnabled else { return }
        let resolvedLineName = arrival.transitMethod?.rawValue ?? arrival.routeLabel
        let resolvedMethod: TransitMethod = arrival.transitMethod ?? (resolvedLineName.contains("2") ? .line2 : .line1)
        let compactStation = TransitActivityAttributes.compactStationTitle(stationName)

        for activity in Activity<TransitActivityAttributes>.activities where activity.activityState == .active {
            guard activity.attributes.stationName == compactStation else { continue }
            let previousState = activity.content.state
            let now = Date.now
            let nextApproachText = arrival.liveApproachStatusText(boardingStationName: stationName, now: now)
            let nextStatus = Self.cleanStatusLabel(for: arrival)
            let stabilized = Self.stabilizedWatchTiming(
                for: arrival,
                previousArrivalDate: previousState.arrivalDate,
                now: now
            )
            let arrivalDelta = abs(stabilized.arrivalDate.timeIntervalSince(previousState.arrivalDate))
            let floorChanged = stabilized.minimumRemainingSeconds != (previousState.minimumRemainingSeconds ?? 0)

            // Push an ActivityKit update whenever the approach text, status, stage floor, or stabilized arrival
            // timestamp changed meaningfully, or when refreshing the telemetry freshness window (>= 20s).
            guard nextApproachText != previousState.realtimeApproachText
                || nextStatus != previousState.status
                || floorChanged
                || arrivalDelta >= 5
                || now.timeIntervalSince(previousState.realtimeUpdatedAt) >= 20 else {
                continue
            }

            let updatedMilestones = Self.buildApproachMilestones(
                for: arrival,
                boardingStationName: stationName,
                method: resolvedMethod
            )
            let nextState = TransitActivityAttributes.ContentState(
                trackingStartDate: previousState.trackingStartDate,
                arrivalDate: stabilized.arrivalDate,
                status: nextStatus,
                realtimeApproachText: nextApproachText,
                realtimeUpdatedAt: now,
                milestones: updatedMilestones,
                minimumRemainingSeconds: stabilized.minimumRemainingSeconds
            )
            let targetActivity = activity
            Task {
                await targetActivity.update(
                    ActivityContent(
                        state: nextState,
                        staleDate: stabilized.arrivalDate.addingTimeInterval(300)
                    )
                )
            }
        }
    }

    // MARK: - Live Telemetry Polling & Auto-Dismiss Loop

    private func maintainLiveUpdatesAndDismiss(
        activity: Activity<TransitActivityAttributes>,
        initialArrival: Arrival,
        stationName: String,
        stopID: String?,
        method: TransitMethod,
        trackingStartDate: Date
    ) async {
        let api = TransitAPI()
        var latestArrivalDate = initialArrival.clampedArrivalDate()
        let targetWatchKey = initialArrival.stableWatchKey
        let targetScheduledMs = initialArrival.scheduledArrivalTimeMs
        let targetDirection = initialArrival.routeDirection

        while !Task.isCancelled && activity.activityState == .active {
            let dismissBuffer = SharedStore.effectiveLiveActivityDismissDelaySeconds()

            if Date.now.timeIntervalSince(latestArrivalDate) >= dismissBuffer {
                await activity.end(nil, dismissalPolicy: .immediate)
                onActivityEndedNaturally?()
                return
            }

            try? await Task.sleep(nanoseconds: 12 * 1_000_000_000)
            guard !Task.isCancelled else { return }
            if activity.activityState != .active {
                onActivityEndedNaturally?()
                return
            }

            let pollMinutesAfter = min(240, max(60, Int(ceil(latestArrivalDate.timeIntervalSinceNow / 60)) + 20))

            if let stopID, !stopID.isEmpty,
               let fetched = try? await api.fetchArrivals(
                   stopID: stopID,
                   method: method,
                   minutesAfter: pollMinutesAfter
               ),
               let matched = Self.matchTrackedTrain(
                   in: fetched,
                   targetWatchKey: targetWatchKey,
                   scheduledArrivalTimeMs: targetScheduledMs,
                   direction: targetDirection
               ) {
                let now = Date.now
                onTrackedTrainTelemetryUpdated?(matched, stationName, now)
                let stabilized = Self.stabilizedWatchTiming(
                    for: matched,
                    previousArrivalDate: activity.content.state.arrivalDate,
                    now: now
                )
                latestArrivalDate = stabilized.arrivalDate
                let updatedMilestones = Self.buildApproachMilestones(
                    for: matched,
                    boardingStationName: stationName,
                    method: method
                )
                let nextState = TransitActivityAttributes.ContentState(
                    trackingStartDate: trackingStartDate,
                    arrivalDate: stabilized.arrivalDate,
                    status: Self.cleanStatusLabel(for: matched),
                    realtimeApproachText: matched.liveApproachStatusText(boardingStationName: stationName, now: now),
                    realtimeUpdatedAt: now,
                    milestones: updatedMilestones,
                    minimumRemainingSeconds: stabilized.minimumRemainingSeconds
                )
                await activity.update(
                    ActivityContent(
                        state: nextState,
                        staleDate: stabilized.arrivalDate.addingTimeInterval(300)
                    )
                )
            }
        }
    }

    /// Enforces hard corridor stage floors AND suppresses minor upward OneBusAway `scheduleDeviation` oscillations
    /// (< 25s) so the Watch timer counts down smoothly instead of repeatedly jumping backward/upward between polls.
    static func stabilizedWatchTiming(
        for arrival: Arrival,
        previousArrivalDate: Date?,
        now: Date = .now
    ) -> (arrivalDate: Date, minimumRemainingSeconds: Int) {
        let floorSeconds = arrival.minimumStageRemainingSeconds(now: now)
        let minAllowedDate = now.addingTimeInterval(TimeInterval(floorSeconds))
        let candidateDate = max(arrival.clampedArrivalDate(now: now), minAllowedDate)

        guard let previousArrivalDate else {
            return (candidateDate, floorSeconds)
        }

        let delta = candidateDate.timeIntervalSince(previousArrivalDate)

        if delta > 0 {
            // Candidate wants to push the arrival timestamp later (upward jump on the countdown):
            // 1. Always enforce the hard corridor stage floor (`minAllowedDate`).
            // 2. Otherwise, absorb small < 25s OneBusAway braking/dwell oscillations without jumping the timer upward;
            //    only recalibrate upward when there is a genuine operational delay (>= 25s).
            if previousArrivalDate < minAllowedDate {
                return (minAllowedDate, floorSeconds)
            }
            if delta < 25 {
                return (previousArrivalDate, floorSeconds)
            }
            return (candidateDate, floorSeconds)
        } else {
            // Candidate wants to pull the arrival timestamp earlier (faster arrival):
            // Ignore sub-8s telemetry jitter; otherwise apply smoothly while respecting `minAllowedDate`.
            if abs(delta) < 8 {
                return (max(previousArrivalDate, minAllowedDate), floorSeconds)
            }
            return (candidateDate, floorSeconds)
        }
    }

    private static func matchTrackedTrain(
        in arrivals: [Arrival],
        targetWatchKey: String,
        scheduledArrivalTimeMs: Int64,
        direction: RouteDirection
    ) -> Arrival? {
        if let exactMatch = arrivals.first(where: { $0.stableWatchKey == targetWatchKey }) {
            return exactMatch
        }

        return arrivals.first {
            $0.routeDirection == direction &&
            abs($0.scheduledArrivalTimeMs - scheduledArrivalTimeMs) < 90 * 1_000
        }
    }

    private static func resolvePollingStopID(
        for arrival: Arrival,
        stationName: String,
        method: TransitMethod
    ) -> String? {
        if let direct = arrival.stopID, !direct.isEmpty {
            return direct
        }
        guard let pair = TransitStation.stationPairs(for: method).first(where: {
            $0.id == stationName || $0.name == stationName
        }) ?? TransitStation.stationPair(id: stationName) else {
            return nil
        }
        switch arrival.routeDirection {
        case .primary:
            return pair.northboundStop.stopID
        case .secondary, .unknown:
            return pair.southboundStop.stopID
        }
    }

    static func cleanStatusLabel(for arrival: Arrival) -> String {
        if let raw = arrival.statusText {
            let normalized = raw
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "_", with: " ")
            let lower = normalized.lowercased()

            switch lower {
            case "", "default":
                return arrival.isPredicted ? "On time" : "Scheduled"
            case "scheduled":
                return arrival.isPredicted ? "On time" : "Scheduled"
            case "ontime", "on time":
                return "On time"
            case "early":
                return "Early"
            case "late", "delayed":
                return "Delayed"
            case "canceled", "cancelled":
                return "Canceled"
            default:
                if normalized == normalized.uppercased() || normalized == normalized.lowercased() {
                    return normalized.localizedCapitalized
                }
                return normalized
            }
        }
        return arrival.isPredicted ? "On time" : "Scheduled"
    }

    /// Builds up to 5 upstream station milestones preceding the user's boarding station
    /// using Sound Transit's station-to-station travel offsets.
    static func buildApproachMilestones(
        for arrival: Arrival,
        boardingStationName: String,
        method: TransitMethod
    ) -> [TransitApproachMilestone] {
        let stations = TransitStation.stationPairs(for: method)
        let cumulative = SavedRoutePlan.cumulativeMinutes(for: method)
        guard stations.count == cumulative.count,
              let targetIndex = stations.firstIndex(where: {
                  $0.id == boardingStationName || $0.name == boardingStationName ||
                  (arrival.stopID != nil && $0.contains(stopID: arrival.stopID!))
              }) else {
            return []
        }

        // Primary (Northbound toward Lynnwood, index 0): train approaches from higher indices (targetIndex + k)
        // Secondary (South/Eastbound, higher indices): train approaches from lower indices (targetIndex - k)
        let step = (arrival.routeDirection == .primary) ? 1 : -1
        let arrivalDate = arrival.effectiveArrivalDate
        let targetCum = cumulative[targetIndex]

        var upstream: [TransitApproachMilestone] = []
        for k in stride(from: 4, through: 1, by: -1) {
            let idx = targetIndex + (k * step)
            guard idx >= 0, idx < stations.count else { continue }
            let minutesBeforeBoarding = abs(targetCum - cumulative[idx])
            let expectedAtStation = arrivalDate.addingTimeInterval(-Double(minutesBeforeBoarding * 60))
            upstream.append(
                TransitApproachMilestone(
                    stationName: TransitActivityAttributes.compactStationTitle(stations[idx].name),
                    expectedDate: expectedAtStation
                )
            )
        }

        upstream.append(
            TransitApproachMilestone(
                stationName: TransitActivityAttributes.compactStationTitle(stations[targetIndex].name),
                expectedDate: arrivalDate
            )
        )
        return upstream
    }
}

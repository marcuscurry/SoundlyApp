//
//  Arrival.swift
//  Soundly
//
//  Created by Marcus Curry on 3/18/26.
//

import CoreLocation
import Foundation

struct Arrival: Identifiable, Codable, Hashable {
    let tripID: String?
    let routeShortName: String
    let tripHeadsign: String
    let stopID: String?
    let vehicleID: String?
    let numberOfStopsAway: Int?
    let distanceFromStopMeters: Double?
    let scheduledArrivalTimeMs: Int64
    let predictedArrivalTimeMs: Int64?
    let scheduledDepartureTimeMs: Int64?
    let predictedDepartureTimeMs: Int64?
    let status: String
    let tripStatus: TripStatus?
    let situationIDs: [String]?
    let obaPredictedArrivalTimeMs: Int64?
    let empiricalResidualSeconds: Double?
    let empiricalModelVersion: String?

    init(
        tripID: String? = nil,
        routeShortName: String,
        tripHeadsign: String,
        stopID: String? = nil,
        vehicleID: String? = nil,
        numberOfStopsAway: Int? = nil,
        distanceFromStopMeters: Double? = nil,
        scheduledArrivalTimeMs: Int64,
        predictedArrivalTimeMs: Int64?,
        scheduledDepartureTimeMs: Int64? = nil,
        predictedDepartureTimeMs: Int64? = nil,
        status: String,
        tripStatus: TripStatus? = nil,
        situationIDs: [String]? = nil,
        obaPredictedArrivalTimeMs: Int64? = nil,
        empiricalResidualSeconds: Double? = nil,
        empiricalModelVersion: String? = nil
    ) {
        self.tripID = tripID
        self.routeShortName = routeShortName
        self.tripHeadsign = tripHeadsign
        self.stopID = stopID
        self.vehicleID = vehicleID
        self.numberOfStopsAway = numberOfStopsAway
        self.distanceFromStopMeters = distanceFromStopMeters
        self.scheduledArrivalTimeMs = scheduledArrivalTimeMs
        self.predictedArrivalTimeMs = predictedArrivalTimeMs
        self.scheduledDepartureTimeMs = scheduledDepartureTimeMs
        self.predictedDepartureTimeMs = predictedDepartureTimeMs
        self.status = status
        self.tripStatus = tripStatus
        self.situationIDs = situationIDs
        self.obaPredictedArrivalTimeMs = obaPredictedArrivalTimeMs
        self.empiricalResidualSeconds = empiricalResidualSeconds
        self.empiricalModelVersion = empiricalModelVersion
    }

    enum CodingKeys: String, CodingKey {
        case tripID = "tripId"
        case routeShortName
        case tripHeadsign
        case stopID = "stopId"
        case vehicleID = "vehicleId"
        case numberOfStopsAway
        case distanceFromStopMeters = "distanceFromStop"
        case scheduledArrivalTimeMs = "scheduledArrivalTime"
        case predictedArrivalTimeMs = "predictedArrivalTime"
        case scheduledDepartureTimeMs = "scheduledDepartureTime"
        case predictedDepartureTimeMs = "predictedDepartureTime"
        case status
        case tripStatus
        case situationIDs = "situationIds"
        case obaPredictedArrivalTimeMs = "obaPredictedArrivalTime"
        case empiricalResidualSeconds
        case empiricalModelVersion
    }

    var id: String {
        "\(routeLabel)-\(tripHeadsign)-\(effectiveArrivalTimeMs)"
    }

    /// Stable identity for a specific scheduled train run at this stop.
    /// Anchors to `tripID` + `scheduledArrivalTimeMs` (never `tripStatus.activeTripID`, which belongs to
    /// whatever leg the physical trainset is currently running and changes at terminal turnarounds).
    nonisolated var stableWatchKey: String {
        if let tripID, !tripID.isEmpty {
            return "trip:\(tripID):\(scheduledArrivalTimeMs)"
        }
        return "sched:\(routeLabel):\(routeDirection):\(scheduledArrivalTimeMs)"
    }

    nonisolated var routeLabel: String {
        routeShortName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Link" : routeShortName
    }

    var effectiveArrivalDate: Date {
        Date(timeIntervalSince1970: TimeInterval(effectiveArrivalTimeMs) / 1_000)
    }

    var isPredicted: Bool {
        validPredictedArrivalTimeMs != nil
    }

    private var rawEffectiveArrivalTimeMs: Int64 {
        validPredictedArrivalTimeMs ?? scheduledArrivalTimeMs
    }

    /// Physics-corrected arrival timestamp (ms). In closely spaced downtown tunnels (e.g., Pioneer Square -> Symphony),
    /// OneBusAway's timetable-deviation projection can predict arrival at Symphony in 7-15s while `lastKnownLocation`
    /// and `distanceFromStop` still place the train 658m away at Pioneer Square. Anchoring a physical travel + dwell
    /// floor to `lastLocationUpdateTime` keeps the ETA accurate and prevents premature expiration before arrival.
    var effectiveArrivalTimeMs: Int64 {
        if let floorMs = physicsMinimumArrivalTimeMs {
            return max(rawEffectiveArrivalTimeMs, floorMs)
        }
        return rawEffectiveArrivalTimeMs
    }

    var effectiveDepartureTimeMs: Int64 {
        let rawDepartureMs: Int64
        if let predictedDepartureTimeMs, predictedDepartureTimeMs > 0 {
            rawDepartureMs = predictedDepartureTimeMs
        } else if !isPredicted, let scheduledDepartureTimeMs, scheduledDepartureTimeMs > 0 {
            rawDepartureMs = scheduledDepartureTimeMs
        } else {
            rawDepartureMs = rawEffectiveArrivalTimeMs + 25_000
        }

        if effectiveArrivalTimeMs > rawEffectiveArrivalTimeMs {
            return max(rawDepartureMs, effectiveArrivalTimeMs + 25_000)
        }
        return max(rawDepartureMs, rawEffectiveArrivalTimeMs)
    }

    private var physicsMinimumArrivalTimeMs: Int64? {
        guard let tripStatus,
              let distFromStop = distanceFromStopMeters,
              distFromStop > 50 else {
            return nil
        }

        let intermediateStops = max(0, numberOfStopsAway ?? 0)

        if let lk = tripStatus.lastKnownLocation,
           (lk.lat != 0 || lk.lon != 0),
           let locTimeMs = (tripStatus.lastLocationUpdateTimeMs ?? tripStatus.lastUpdateTimeMs),
           locTimeMs > 0,
           let stopID,
           let targetLocation = TransitStation.station(for: stopID)?.location ?? TransitStation.stationPair(containing: stopID)?.location {
            let straightLineMeters = targetLocation.distance(from: CLLocation(latitude: lk.lat, longitude: lk.lon))
            if straightLineMeters > 190 {
                // Realistic Link average start-to-stop speed: ~14.5 m/s (~45s for the 658m Pioneer Sq -> Symphony hop)
                // on short tunnel/urban segments, ~18.5 m/s on long aerial/highway segments, plus ~22s per stop dwell.
                let avgSpeedMps: Double = straightLineMeters <= 1_600 ? 14.5 : 18.5
                let minTravelSeconds = (straightLineMeters / avgSpeedMps) + Double(intermediateStops * 22)
                return locTimeMs + Int64((minTravelSeconds * 1_000).rounded())
            }
        }

        if let updateMs = tripStatus.lastUpdateTimeMs,
           updateMs > 0,
           distFromStop > 190 {
            let avgSpeedMps: Double = distFromStop <= 1_600 ? 14.5 : 18.5
            let minTravelSeconds = (distFromStop / avgSpeedMps) + Double(intermediateStops * 22)
            return updateMs + Int64((minTravelSeconds * 1_000).rounded())
        }

        return nil
    }

    private var validPredictedArrivalTimeMs: Int64? {
        guard let predictedArrivalTimeMs, predictedArrivalTimeMs > 0 else {
            return nil
        }

        return predictedArrivalTimeMs
    }

    /// Raw OneBusAway predicted arrival timestamp (ms) preserved before Soundly's empirical GBDT adjustment.
    nonisolated var validObaBaselineArrivalTimeMs: Int64? {
        guard let obaPredictedArrivalTimeMs, obaPredictedArrivalTimeMs > 0 else {
            return nil
        }

        return obaPredictedArrivalTimeMs
    }

    /// Keeps a train visible on the arrival board while it is still approaching, held upstream, or actively
    /// boarding at the queried platform — removing it only once it finishes boarding and departs.
    func shouldDisplayOnArrivalBoard(at now: Date = .now) -> Bool {
        let nowMs = Int64(now.timeIntervalSince1970 * 1_000)

        if effectiveArrivalTimeMs >= nowMs {
            return true
        }

        if isPhysicallyBoardingAtQueriedStop(now: now) {
            return true
        }

        // Safety net: never drop an active train while fresh telemetry still places it upstream of the queried stop.
        if isConfirmedUpstreamOfQueriedStop(now: now) {
            return true
        }

        return false
    }

    /// Estimated pure wheels-moving transit time (seconds) between the immediately preceding station and
    /// this arrival's queried station (e.g., ~45s for the 658m Pioneer Square -> Symphony tunnel run).
    func finalLegTransitSeconds() -> Int? {
        guard let stopID,
              let method = transitMethod else {
            return nil
        }

        let pairs = TransitStation.stationPairs(for: method)
        guard let targetIndex = pairs.firstIndex(where: { $0.contains(stopID: stopID) }) else {
            return nil
        }

        let priorIndex: Int
        switch routeDirection {
        case .primary:
            priorIndex = targetIndex + 1
        case .secondary:
            priorIndex = targetIndex - 1
        case .unknown:
            return nil
        }

        guard priorIndex >= 0, priorIndex < pairs.count else {
            return nil
        }

        let targetPair = pairs[targetIndex]
        let priorPair = pairs[priorIndex]
        let targetLoc = TransitStation.station(for: stopID)?.location ?? targetPair.location
        let priorLoc: CLLocation? = {
            switch routeDirection {
            case .primary:
                return priorPair.northboundStop.location ?? priorPair.location
            case .secondary:
                return priorPair.southboundStop.location ?? priorPair.location
            case .unknown:
                return priorPair.location
            }
        }()

        if let targetLoc, let priorLoc {
            let meters = targetLoc.distance(from: priorLoc)
            let avgSpeedMps: Double = meters <= 1_600 ? 14.5 : 18.5
            return max(40, Int((meters / avgSpeedMps).rounded()))
        }

        let cumulative = SavedRoutePlan.cumulativeMinutes(for: method)
        if targetIndex < cumulative.count, priorIndex < cumulative.count {
            let diffMinutes = max(1, abs(cumulative[targetIndex] - cumulative[priorIndex]))
            return max(40, diffMinutes * 45)
        }

        return 45
    }

    /// Hard physical remaining-time floor (seconds) gated by where the train is along the corridor:
    /// 1. Before reaching the station immediately PRIOR to the selected station: strictly >= 60s
    ///    (`max(60, 22s prior dwell + finalLegTransitSeconds)` — e.g. 67s at Symphony).
    /// 2. At the prior station before crossing the departure threshold into the final tunnel:
    ///    `finalLegTransitSeconds` (e.g. 45s for Pioneer Square -> Symphony).
    /// 3. Once estimated/observed to have departed the prior station onto the final leg: `0s`.
    func minimumStageRemainingSeconds(now: Date = .now) -> Int {
        guard let tripStatus,
              let stopID,
              let method = transitMethod else {
            return 0
        }

        if isPhysicallyBoardingAtQueriedStop(now: now) {
            return 0
        }

        let pairs = TransitStation.stationPairs(for: method)
        guard let targetIndex = pairs.firstIndex(where: { $0.contains(stopID: stopID) }) else {
            return 0
        }

        let priorIndex: Int
        switch routeDirection {
        case .primary:
            priorIndex = targetIndex + 1
        case .secondary:
            priorIndex = targetIndex - 1
        case .unknown:
            return 0
        }

        guard priorIndex >= 0, priorIndex < pairs.count else {
            return 0
        }

        let targetPair = pairs[targetIndex]
        let priorPair = pairs[priorIndex]
        let finalLegSec = finalLegTransitSeconds() ?? 45
        let beforePriorFloorSec = max(60, 22 + finalLegSec)
        let nowMs = Int64(now.timeIntervalSince1970 * 1_000)

        // Helper: is `index` strictly upstream of `referenceIndex` along `routeDirection`?
        func isStrictlyUpstream(_ index: Int, of referenceIndex: Int) -> Bool {
            switch routeDirection {
            case .primary:
                return index > referenceIndex
            case .secondary:
                return index < referenceIndex
            case .unknown:
                return false
            }
        }

        // Check real track-circuit `lastKnownLocation` first when available:
        if let lk = tripStatus.lastKnownLocation, (lk.lat != 0 || lk.lon != 0) {
            let vehicleLoc = CLLocation(latitude: lk.lat, longitude: lk.lon)
            if let nearestIdx = pairs.indices.min(by: {
                Self.minimumDistance(from: vehicleLoc, to: pairs[$0]) < Self.minimumDistance(from: vehicleLoc, to: pairs[$1])
            }) {
                let locTimeMs = (tripStatus.lastLocationUpdateTimeMs ?? tripStatus.lastUpdateTimeMs) ?? nowMs
                let elapsedSinceLocSec = max(0, Double(nowMs - locTimeMs) / 1_000.0)

                // If `lastKnownLocation` is still at an earlier station upstream of `priorPair` (e.g. Intl District),
                // estimate whether enough time has elapsed to even reach `priorPair` yet.
                if isStrictlyUpstream(nearestIdx, of: priorIndex) {
                    let priorLoc = (routeDirection == .primary ? priorPair.northboundStop.location : priorPair.southboundStop.location) ?? priorPair.location
                    if let priorLoc {
                        let distToPrior = vehicleLoc.distance(from: priorLoc)
                        let estSecToReachPrior = distToPrior / 15.0
                        if elapsedSinceLocSec < estSecToReachPrior {
                            return beforePriorFloorSec
                        }
                    } else {
                        return beforePriorFloorSec
                    }
                }

                // If `lastKnownLocation` is at `priorPair` (within 175m of Pioneer Square), keep the `finalLegSec`
                // (45s) floor until the ~22s platform dwell threshold has elapsed or `nextStop` advances after dwell.
                let distToPrior = Self.minimumDistance(from: vehicleLoc, to: priorPair)
                if nearestIdx == priorIndex && distToPrior <= 175 {
                    if elapsedSinceLocSec < 22.0 {
                        return finalLegSec
                    }
                    // Once >= 22s have elapsed since hitting `priorPair`, if OBA has already flipped `nextStop`
                    // to `targetPair` (or offset < -20), the train has crossed into the final tunnel!
                    if Self.stationDisplayName(for: tripStatus.nextStopID) == targetPair.name {
                        return 0
                    }
                }
            }
        }

        // Evaluate `numberOfStopsAway` and `closestStop` / `nextStop` stage:
        if (numberOfStopsAway ?? 0) >= 2 {
            return beforePriorFloorSec
        }

        if let nextIdx = tripStatus.nextStopID.flatMap({ Self.stationIndex(for: $0, method: method) }) {
            if isStrictlyUpstream(nextIdx, of: priorIndex) {
                return beforePriorFloorSec
            }

            if nextIdx == priorIndex {
                let closestName = Self.stationDisplayName(for: tripStatus.closestStopID)
                // `closestStop` hasn't even snapped to `priorPair` yet (e.g., `Intl District -> Pioneer Square`)
                if closestName != priorPair.name {
                    return beforePriorFloorSec
                }

                // `closestStop == nextStop == priorPair`: check whether it is still approaching `priorPair` (> 12s out),
                // dwelling at `priorPair` (-20...12s), or has already departed `priorPair` (< -20s).
                let updateMs = tripStatus.lastUpdateTimeMs ?? nowMs
                let elapsedSec = max(0, Int(((Double(nowMs - updateMs)) / 1_000.0).rounded()))
                if let rawOffset = tripStatus.nextStopTimeOffset {
                    let effectiveOffset = rawOffset - elapsedSec
                    if effectiveOffset > 12 {
                        return beforePriorFloorSec
                    }
                    if effectiveOffset >= -20 {
                        return finalLegSec
                    }
                    // `effectiveOffset < -20`: estimated to have departed `priorPair` onto the final leg!
                    return 0
                }

                return finalLegSec
            }
        }

        return 0
    }

    /// Arrival timestamp clamped against the hard corridor stage floor (`>= 1m` before reaching the prior station,
    /// and `>= finalLegTransitSeconds` before departing the prior station).
    func clampedArrivalDate(now: Date = .now) -> Date {
        let floorSeconds = minimumStageRemainingSeconds(now: now)
        guard floorSeconds > 0 else {
            return effectiveArrivalDate
        }
        return max(effectiveArrivalDate, now.addingTimeInterval(TimeInterval(floorSeconds)))
    }

    var minutesUntilArrival: Int {
        minutesUntilArrival(now: .now)
    }

    func minutesUntilArrival(now: Date) -> Int {
        let stageFloorSeconds = minimumStageRemainingSeconds(now: now)
        let secondsRemaining = max(
            effectiveArrivalDate.timeIntervalSince(now),
            TimeInterval(stageFloorSeconds)
        )
        let rawRoundedMinutes = max(0, Int((secondsRemaining / 60).rounded()))
        let queriedStationName = Self.stationDisplayName(for: stopID)
        let position = resolvedTrainPosition(now: now)

        // 1. If live telemetry confirms the train is physically boarding at the queried station right now,
        // report 0m ("Arriving" / "Now") even if predictedArrivalTimeMs is still 20-35s in the future.
        if let queriedStationName,
           case .boarding(let boardingStation) = position,
           boardingStation == queriedStationName {
            return 0
        }

        // 2. Hard stage floor: never drop below 1m before reaching or departing the prior station.
        if stageFloorSeconds > 0 {
            return max(1, rawRoundedMinutes)
        }

        // 2. If live telemetry confirms the train is still targeting or dwelling at an upstream station
        // (e.g., at or heading to Pioneer Square while viewing Symphony), never allow local wall-clock
        // rounding (< 30s) to display "Arriving" / "Now" prematurely — clamp to at least 1m.
        if (numberOfStopsAway ?? 0) > 1 {
            return max(1, rawRoundedMinutes)
        }

        if let position {
            switch position {
            case .boarding(let stationName),
                 .inTransitTo(let stationName),
                 .near(let stationName):
                if let queriedStationName, stationName != queriedStationName {
                    return max(1, rawRoundedMinutes)
                }
            case .inTransitBetween(_, let toStationName):
                if let queriedStationName, toStationName != queriedStationName {
                    return max(1, rawRoundedMinutes)
                }
            }

            // Even on the final approach leg to the queried station, wait until the final 15 seconds
            // (rather than 29.9s half-minute rounding) before switching "1m" -> "Arriving" while still in transit.
            if case .boarding = position {
                return rawRoundedMinutes
            }
            if secondsRemaining > 15 {
                return max(1, rawRoundedMinutes)
            }
        }

        return rawRoundedMinutes
    }

    var relativeMinutesText: String {
        relativeMinutesText(now: .now)
    }

    func relativeMinutesText(now: Date) -> String {
        let minutes = minutesUntilArrival(now: now)
        switch minutes {
        case ..<1:
            return "Arriving"
        case 1:
            return "1m"
        default:
            return "\(minutes)m"
        }
    }

    var clockTimeText: String {
        effectiveArrivalDate.formatted(date: .omitted, time: .shortened)
    }

    /// Minimum empirical shift (seconds) required before displaying crossed-out raw OneBusAway clock time.
    static let empiricalDisplayThresholdSeconds: Double = 45.0
    /// Upper sanity cap (seconds) so rescued multi-hour OneBusAway clock-skew glitches don't display wild strikethroughs.
    private static let maxPlausibleStrikethroughDeltaSeconds: Double = 3_600.0

    /// Compact crossed-out OneBusAway baseline clock string (e.g. `"9:59"` beside `"10:00 PM"`), or `nil`
    /// when the empirical shift is `< 45s`, falls within the same formatted wall-clock minute, or rescued a multi-hour OBA skew glitch.
    var strikethroughObaClockText: String? {
        guard isPredicted,
              let obaMs = validObaBaselineArrivalTimeMs else {
            return nil
        }

        let deltaSeconds = Double(effectiveArrivalTimeMs - obaMs) / 1_000.0
        guard abs(deltaSeconds) >= Self.empiricalDisplayThresholdSeconds,
              abs(deltaSeconds) <= Self.maxPlausibleStrikethroughDeltaSeconds else {
            return nil
        }

        let obaDate = Date(timeIntervalSince1970: TimeInterval(obaMs) / 1_000)
        let fullObaClock = obaDate.formatted(date: .omitted, time: .shortened)
        let empClock = clockTimeText
        guard fullObaClock != empClock else {
            return nil
        }

        return Self.stripSharedTrailingMeridiem(from: fullObaClock, matching: empClock)
    }

    private static func stripSharedTrailingMeridiem(from candidate: String, matching reference: String) -> String {
        for period in ["AM", "PM", "am", "pm"] {
            for separator in [" ", "\u{202F}", "\u{00A0}"] {
                let suffix = "\(separator)\(period)"
                if candidate.hasSuffix(suffix) && reference.hasSuffix(suffix) {
                    return String(candidate.dropLast(suffix.count))
                }
            }
        }
        return candidate
    }

    var statusText: String? {
        let trimmed = status.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    var transitMethod: TransitMethod? {
        if TransitMethod.line1.matches(routeShortName: routeLabel) {
            return .line1
        }

        if TransitMethod.line2.matches(routeShortName: routeLabel) {
            return .line2
        }

        return nil
    }

    /// Shared representation of a train's real-time position along the corridor so Home, Saved Routes,
    /// Lock Screen, and Dynamic Island always agree on whether a train is Boarding vs. In Transit.
    enum ResolvedTrainPosition: Equatable, Sendable {
        case boarding(stationName: String)
        case inTransitBetween(fromStationName: String, toStationName: String)
        case inTransitTo(stationName: String)
        case near(stationName: String)
    }

    func resolvedTrainPosition(now: Date = .now) -> ResolvedTrainPosition? {
        guard let tripStatus else {
            return nil
        }

        // Ground-truth check first: when `lastKnownLocation` and `predictedDepartureTime` confirm the train
        // is physically at the queried station platform right now, report `.boarding(queriedStation)` even if
        // OneBusAway's schedule-deviation interpolator has prematurely advanced `nextStop` to the next station!
        if let queriedStationName = Self.stationDisplayName(for: stopID),
           isPhysicallyBoardingAtQueriedStop(now: now) {
            return .boarding(stationName: queriedStationName)
        }

        let closestStopName = Self.stationDisplayName(for: tripStatus.closestStopID)
        let nextStopName = Self.stationDisplayName(for: tripStatus.nextStopID)

        guard isPlausibleLocationStop(tripStatus.nextStopID) else {
            return nil
        }

        if let nextStopName, isDwellingOrBoardingAtNextStop(tripStatus: tripStatus, nextStopName: nextStopName, now: now) {
            return .boarding(stationName: nextStopName)
        }

        // When OneBusAway still has `closestStop == nextStop` at an upstream station after its dwell window
        // (`nextStopTimeOffset < -20`), the train has departed that station toward the next downstream stop
        // along its route direction — advance to `In transit <Upstream> -> <Next>` instead of reverting
        // backward to `In transit to <Upstream>`.
        if let closestStopName,
           let nextStopName,
           closestStopName == nextStopName,
           let offset = tripStatus.nextStopTimeOffset,
           offset < -20,
           let downstreamStationName = downstreamStationAfter(locationStopID: tripStatus.nextStopID) {
            return .inTransitBetween(fromStationName: nextStopName, toStationName: downstreamStationName)
        }

        if let closestStopName, let nextStopName, closestStopName != nextStopName {
            return .inTransitBetween(fromStationName: closestStopName, toStationName: nextStopName)
        }

        if let nextStopName {
            return .inTransitTo(stationName: nextStopName)
        }

        if let closestStopName {
            return .near(stationName: closestStopName)
        }

        return nil
    }

    var estimatedLocationText: String? {
        estimatedLocationText(now: .now)
    }

    func estimatedLocationText(now: Date) -> String? {
        switch resolvedTrainPosition(now: now) {
        case .boarding(let stationName):
            return "Boarding at \(stationName)"
        case .inTransitBetween(let fromStationName, let toStationName):
            return "In transit \(fromStationName) -> \(toStationName)"
        case .inTransitTo(let stationName):
            return "In transit to \(stationName)"
        case .near(let stationName):
            return "Near \(stationName)"
        case nil:
            return nil
        }
    }

    /// Formats real-time OneBusAway `tripStatus` into compact Dynamic Island / Lock Screen phrasing
    /// derived from the exact same `resolvedTrainPosition` rules as Home's `estimatedLocationText`,
    /// eliminating "In transit to X" vs. "Boarding X" contradictions.
    func liveApproachStatusText(boardingStationName: String, now: Date = .now) -> String? {
        let compactBoarding = TransitActivityAttributes.compactStationTitle(boardingStationName)

        if let position = resolvedTrainPosition(now: now) {
            switch position {
            case .boarding(let stationName):
                return "Boarding at \(TransitActivityAttributes.compactStationTitle(stationName))"
            case .inTransitBetween(let fromStationName, let toStationName):
                let fromCompact = TransitActivityAttributes.compactStationTitle(fromStationName)
                let toCompact = TransitActivityAttributes.compactStationTitle(toStationName)
                return "In transit \(fromCompact) → \(toCompact)"
            case .inTransitTo(let stationName):
                return "In transit to \(TransitActivityAttributes.compactStationTitle(stationName))"
            case .near(let stationName):
                return "Near \(TransitActivityAttributes.compactStationTitle(stationName))"
            }
        }

        // Only when no live `tripStatus` is attached and the scheduled/predicted arrival is at the platform right now:
        if tripStatus == nil && effectiveArrivalDate.timeIntervalSince(now) <= 15 {
            return "Boarding at \(compactBoarding)"
        }

        return nil
    }

    /// Returns `true` strictly when live telemetry resolves this train's position to `'Boarding'` at `targetStationName`
    /// (matching the `"Boarding at <Station>"` status shown on Home and Lock Screen / Dynamic Island).
    func isShowingBoarding(atStationNamed targetStationName: String, now: Date = .now) -> Bool {
        let trimmedTarget = targetStationName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTarget.isEmpty else { return false }

        let canonicalTargetName = TransitStation.stationPair(id: trimmedTarget)?.name ?? trimmedTarget
        let compactTarget = TransitActivityAttributes.compactStationTitle(canonicalTargetName)

        guard case .boarding(let boardingStationName) = resolvedTrainPosition(now: now) else {
            return false
        }

        return boardingStationName == canonicalTargetName
            || TransitActivityAttributes.compactStationTitle(boardingStationName) == compactTarget
    }

    nonisolated var routeDirection: RouteDirection {
        let normalizedHeadsign = tripHeadsign.lowercased()

        if normalizedHeadsign.contains("lynnwood") || normalizedHeadsign.contains("northgate") {
            return .primary
        }

        if normalizedHeadsign.contains("federal way")
            || normalizedHeadsign.contains("angle lake")
            || normalizedHeadsign.contains("airport")
            || normalizedHeadsign.contains("redmond") {
            return .secondary
        }

        return .unknown
    }

    private func isPhysicallyBoardingAtQueriedStop(now: Date) -> Bool {
        guard let tripStatus,
              let stopID,
              let queriedPair = TransitStation.stationPair(containing: stopID) else {
            return false
        }

        let nowMs = Int64(now.timeIntervalSince1970 * 1_000)

        // 1. Coordinate-verified boarding using Sound Transit's track-circuit `lastKnownLocation`:
        if let lk = tripStatus.lastKnownLocation, (lk.lat != 0 || lk.lon != 0) {
            let vehicleLoc = CLLocation(latitude: lk.lat, longitude: lk.lon)
            let distToQueried = Self.minimumDistance(from: vehicleLoc, to: queriedPair)
            let hasEnteredPlatformWindow = (rawEffectiveArrivalTimeMs <= nowMs + 12_000) || ((distanceFromStopMeters ?? 999) <= 95)

            // When a train took longer in the preceding tunnel than GTFS scheduled (e.g. Pioneer Square -> Symphony),
            // OneBusAway can freeze `predictedDepartureTime` in the past once it marks the stop passed (`stopsAway = -1`),
            // even though `lastLocationUpdateTime` at the platform entry circuit just fired < 28s ago!
            let recentPlatformEntryDwell: Bool = {
                guard let locTimeMs = (tripStatus.lastLocationUpdateTimeMs ?? tripStatus.lastUpdateTimeMs),
                      locTimeMs > 0 else {
                    return false
                }
                let locAgeMs = nowMs - locTimeMs
                guard locAgeMs >= -5_000, locAgeMs <= 28_000 else {
                    return false
                }
                if let downstreamMeters = downstreamProjectionMeters(vehicleCoordinate: lk) {
                    return downstreamMeters <= 30
                }
                return true
            }()

            let stillWithinDepartureWindow = (nowMs <= effectiveDepartureTimeMs + 6_000) || recentPlatformEntryDwell

            if distToQueried <= 190 && hasEnteredPlatformWindow && stillWithinDepartureWindow {
                let candidatePairs = TransitStation.stationPairs(for: transitMethod ?? .allRail)
                let nearestPair = candidatePairs.min {
                    Self.minimumDistance(from: vehicleLoc, to: $0) < Self.minimumDistance(from: vehicleLoc, to: $1)
                }
                if nearestPair?.id == queriedPair.id {
                    return true
                }
            }

            // If real coordinates exist and place the train > 190m away (e.g., still 630m back at Pioneer Square,
            // or 280m past Symphony), it is NOT physically boarding at the queried stop even if `numberOfStopsAway == 0`.
            if distToQueried > 190 {
                return false
            }
        }

        // 2. Fallback when `lastKnownLocation` is unavailable: require BOTH `closestStop` and `nextStop` to match
        // the queried station (never `numberOfStopsAway == 0` alone, which OBA sets as soon as a train leaves the
        // preceding stop 550m away) and ensure an explicit departure timestamp hasn't already passed.
        let closestStopName = Self.stationDisplayName(for: tripStatus.closestStopID)
        let nextStopName = Self.stationDisplayName(for: tripStatus.nextStopID)
        guard closestStopName == queriedPair.name, nextStopName == queriedPair.name else {
            return false
        }

        if let predictedDepartureTimeMs, predictedDepartureTimeMs > 0, nowMs > effectiveDepartureTimeMs + 6_000 {
            return false
        }

        if (numberOfStopsAway ?? 1) == 0 {
            return true
        }

        let phaseUpper = (tripStatus.phase ?? "").uppercased()
        if phaseUpper.contains("STOPPED") || phaseUpper.contains("DWELL") {
            return true
        }

        if let offset = tripStatus.nextStopTimeOffset, offset >= -20, offset <= 12 {
            return true
        }

        return false
    }

    private func isConfirmedUpstreamOfQueriedStop(now: Date) -> Bool {
        guard let tripStatus else { return false }
        let nowMs = Int64(now.timeIntervalSince1970 * 1_000)

        if let lastUpdateMs = tripStatus.lastUpdateTimeMs, lastUpdateMs > 0 {
            // Ignore stale telemetry older than 3 minutes.
            guard abs(nowMs - lastUpdateMs) <= 180_000 else { return false }
        }

        guard nowMs <= effectiveDepartureTimeMs + 120_000 else { return false }

        if let stopsAway = numberOfStopsAway, stopsAway >= 1 {
            return true
        }

        if let dist = distanceFromStopMeters, dist > 120 {
            return true
        }

        return false
    }

    private static func minimumDistance(from location: CLLocation, to pair: TransitStationPair) -> CLLocationDistance {
        var best = pair.distance(from: location)
        if let nbLoc = pair.northboundStop.location {
            best = min(best, nbLoc.distance(from: location))
        }
        if let sbLoc = pair.southboundStop.location {
            best = min(best, sbLoc.distance(from: location))
        }
        return best
    }

    /// Signed distance (meters) along the vector from the queried platform to the next downstream station.
    /// Negative/near-zero values indicate the train is at the entry/platform circuit; positive values > 30m
    /// indicate the train has already tripped the exit circuit past the platform.
    private func downstreamProjectionMeters(vehicleCoordinate: TripStatus.Coordinate) -> Double? {
        guard let stopID,
              let platformLoc = TransitStation.station(for: stopID)?.location,
              let method = transitMethod else {
            return nil
        }

        let pairs = TransitStation.stationPairs(for: method)
        guard let currentIndex = pairs.firstIndex(where: { $0.contains(stopID: stopID) }) else {
            return nil
        }

        let downstreamPair: TransitStationPair
        let downstreamStopLoc: CLLocation?
        switch routeDirection {
        case .primary:
            let nextIdx = currentIndex - 1
            guard nextIdx >= 0 else { return nil }
            downstreamPair = pairs[nextIdx]
            downstreamStopLoc = downstreamPair.northboundStop.location ?? downstreamPair.location
        case .secondary:
            let nextIdx = currentIndex + 1
            guard nextIdx < pairs.count else { return nil }
            downstreamPair = pairs[nextIdx]
            downstreamStopLoc = downstreamPair.southboundStop.location ?? downstreamPair.location
        case .unknown:
            return nil
        }

        guard let targetLoc = downstreamStopLoc else { return nil }
        let pLat = platformLoc.coordinate.latitude
        let pLon = platformLoc.coordinate.longitude
        let latMeters = 111_132.0
        let lonMeters = 111_320.0 * cos(pLat * .pi / 180.0)

        let dx = (targetLoc.coordinate.longitude - pLon) * lonMeters
        let dy = (targetLoc.coordinate.latitude - pLat) * latMeters
        let norm = hypot(dx, dy)
        guard norm > 1 else { return nil }

        let vx = (vehicleCoordinate.lon - pLon) * lonMeters
        let vy = (vehicleCoordinate.lat - pLat) * latMeters
        return (vx * dx + vy * dy) / norm
    }

    private func isDwellingOrBoardingAtNextStop(
        tripStatus: TripStatus,
        nextStopName: String,
        now: Date
    ) -> Bool {
        if let queriedStationName = Self.stationDisplayName(for: stopID),
           queriedStationName == nextStopName {
            return isPhysicallyBoardingAtQueriedStop(now: now)
        }

        // For upstream stations: only report "Boarding at <Station>" when OneBusAway's closest station already
        // matches `nextStop` (never when `closestStop` is still the prior station!) AND either `phase` reports
        // stopped/dwell OR `nextStopTimeOffset` is within the -20...12s platform arrival/dwell window.
        let closestStopName = Self.stationDisplayName(for: tripStatus.closestStopID)
        let isPhysicallyAtSameStation = (closestStopName == nextStopName)
        guard isPhysicallyAtSameStation else {
            return false
        }

        let phaseUpper = (tripStatus.phase ?? "").uppercased()
        if phaseUpper.contains("STOPPED") || phaseUpper.contains("DWELL") {
            return true
        }

        if let offset = tripStatus.nextStopTimeOffset, offset >= -20, offset <= 12 {
            return true
        }

        return false
    }

    private func downstreamStationAfter(locationStopID: String?) -> String? {
        guard let locationStopID,
              let method = transitMethod else {
            return nil
        }

        let pairs = TransitStation.stationPairs(for: method)
        guard let locationIndex = pairs.firstIndex(where: { $0.contains(stopID: locationStopID) }) else {
            return nil
        }

        let currentIndex = stopID.flatMap { Self.stationIndex(for: $0, method: method) }
        let nextIndex: Int

        switch routeDirection {
        case .primary:
            nextIndex = locationIndex - 1
            guard nextIndex >= 0 else { return nil }
            if let currentIndex, nextIndex < currentIndex {
                return nil
            }
        case .secondary:
            nextIndex = locationIndex + 1
            guard nextIndex < pairs.count else { return nil }
            if let currentIndex, nextIndex > currentIndex {
                return nil
            }
        case .unknown:
            return nil
        }

        return pairs[nextIndex].name
    }

    private func isPlausibleLocationStop(_ locationStopID: String?) -> Bool {
        guard let stopID,
              let locationStopID,
              let method = transitMethod,
              let currentIndex = Self.stationIndex(for: stopID, method: method),
              let locationIndex = Self.stationIndex(for: locationStopID, method: method) else {
            return true
        }

        switch routeDirection {
        case .primary:
            return locationIndex >= currentIndex
        case .secondary:
            return locationIndex <= currentIndex
        case .unknown:
            return true
        }
    }

    private static func stationDisplayName(for stopID: String?) -> String? {
        guard let stopID, !stopID.isEmpty else {
            return nil
        }

        return TransitStation.station(for: stopID)?.name
    }

    private static func stationIndex(for stopID: String, method: TransitMethod) -> Int? {
        let stationPairs: [TransitStationPair]
        switch method {
        case .line1:
            stationPairs = TransitStation.line1StationPairs
        case .line2:
            stationPairs = TransitStation.line2StationPairs
        case .allRail:
            stationPairs = TransitStation.allStationPairs
        }

        return stationPairs.firstIndex { $0.contains(stopID: stopID) }
    }
}

struct TripStatus: Codable, Hashable {
    struct Coordinate: Codable, Hashable, Sendable {
        let lat: Double
        let lon: Double
    }

    let activeTripID: String?
    let vehicleID: String?
    let closestStopID: String?
    let closestStopTimeOffset: Int?
    let nextStopID: String?
    let nextStopTimeOffset: Int?
    let scheduleDeviation: Int?
    let lastUpdateTimeMs: Int64?
    let lastLocationUpdateTimeMs: Int64?
    let lastKnownLocation: Coordinate?
    let position: Coordinate?
    let phase: String?
    let status: String?

    init(
        activeTripID: String? = nil,
        vehicleID: String? = nil,
        closestStopID: String? = nil,
        closestStopTimeOffset: Int? = nil,
        nextStopID: String? = nil,
        nextStopTimeOffset: Int? = nil,
        scheduleDeviation: Int? = nil,
        lastUpdateTimeMs: Int64? = nil,
        lastLocationUpdateTimeMs: Int64? = nil,
        lastKnownLocation: Coordinate? = nil,
        position: Coordinate? = nil,
        phase: String? = nil,
        status: String? = nil
    ) {
        self.activeTripID = activeTripID
        self.vehicleID = vehicleID
        self.closestStopID = closestStopID
        self.closestStopTimeOffset = closestStopTimeOffset
        self.nextStopID = nextStopID
        self.nextStopTimeOffset = nextStopTimeOffset
        self.scheduleDeviation = scheduleDeviation
        self.lastUpdateTimeMs = lastUpdateTimeMs
        self.lastLocationUpdateTimeMs = lastLocationUpdateTimeMs
        self.lastKnownLocation = lastKnownLocation
        self.position = position
        self.phase = phase
        self.status = status
    }

    enum CodingKeys: String, CodingKey {
        case activeTripID = "activeTripId"
        case vehicleID = "vehicleId"
        case closestStopID = "closestStop"
        case closestStopTimeOffset
        case nextStopID = "nextStop"
        case nextStopTimeOffset
        case scheduleDeviation
        case lastUpdateTimeMs = "lastUpdateTime"
        case lastLocationUpdateTimeMs = "lastLocationUpdateTime"
        case lastKnownLocation
        case position
        case phase
        case status
    }
}

nonisolated enum RouteDirection: Equatable, Hashable, Sendable {
    case primary
    case secondary
    case unknown
}

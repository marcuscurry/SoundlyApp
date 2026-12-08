import CoreLocation
import Foundation

// MARK: - Trip Detection Source

enum TripDetectionSource: String, Codable, Hashable, Sendable {
    case locationAutomatic
    case watchedTrainAssisted
    case manualEntry

    nonisolated var displayLabel: String {
        switch self {
        case .locationAutomatic:
            return "Auto GPS"
        case .watchedTrainAssisted:
            return "Watched Train"
        case .manualEntry:
            return "Logged Manually"
        }
    }

    nonisolated var systemImage: String {
        switch self {
        case .locationAutomatic:
            return "location.fill"
        case .watchedTrainAssisted:
            return "bell.badge.fill"
        case .manualEntry:
            return "plus.circle.fill"
        }
    }
}

// MARK: - Recorded Transit Trip

struct RecordedTransitTrip: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let startedAt: Date
    let endedAt: Date
    let originStationID: String
    let destinationStationID: String
    let intermediateStationIDs: [String]
    let transitMethod: TransitMethod
    let distanceMeters: Double
    let stopsCount: Int
    let source: TripDetectionSource

    nonisolated init(
        id: UUID = UUID(),
        startedAt: Date,
        endedAt: Date,
        originStationID: String,
        destinationStationID: String,
        intermediateStationIDs: [String],
        transitMethod: TransitMethod,
        distanceMeters: Double,
        stopsCount: Int,
        source: TripDetectionSource
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = max(startedAt, endedAt)
        self.originStationID = originStationID
        self.destinationStationID = destinationStationID
        self.intermediateStationIDs = intermediateStationIDs
        self.transitMethod = transitMethod
        self.distanceMeters = max(0, distanceMeters)
        self.stopsCount = max(1, stopsCount)
        self.source = source
    }

    nonisolated var durationSeconds: TimeInterval {
        max(0, endedAt.timeIntervalSince(startedAt))
    }

    nonisolated var durationMinutes: Int {
        max(1, Int((durationSeconds / 60.0).rounded()))
    }

    nonisolated var originCompactName: String {
        RideDistanceFormatter.compactStationName(originStationID)
    }

    nonisolated var destinationCompactName: String {
        RideDistanceFormatter.compactStationName(destinationStationID)
    }

    nonisolated var routeSummaryTitle: String {
        "\(originCompactName) → \(destinationCompactName)"
    }
}

// MARK: - Per-Station Ridership Stats

struct StationRidershipStats: Identifiable, Codable, Hashable, Sendable {
    let stationID: String
    var visitCount: Int
    var boardCount: Int
    var deboardCount: Int
    var passThroughCount: Int
    var lastVisitedAt: Date?

    nonisolated var id: String { stationID }

    nonisolated init(
        stationID: String,
        visitCount: Int = 0,
        boardCount: Int = 0,
        deboardCount: Int = 0,
        passThroughCount: Int = 0,
        lastVisitedAt: Date? = nil
    ) {
        self.stationID = stationID
        self.visitCount = max(0, visitCount)
        self.boardCount = max(0, boardCount)
        self.deboardCount = max(0, deboardCount)
        self.passThroughCount = max(0, passThroughCount)
        self.lastVisitedAt = lastVisitedAt
    }

    nonisolated var totalActivityScore: Int {
        visitCount + boardCount + deboardCount + passThroughCount
    }

    nonisolated var hasDirectVisitOrStop: Bool {
        visitCount > 0 || boardCount > 0 || deboardCount > 0
    }

    nonisolated var stationPair: TransitStationPair? {
        TransitStation.stationPair(id: stationID)
    }

    nonisolated var displayName: String {
        stationPair?.name ?? stationID
    }

    nonisolated var compactName: String {
        RideDistanceFormatter.compactStationName(displayName)
    }
}

// MARK: - In-Progress Candidate Session (Persisted Across Background Launches)

struct ActiveRideCandidateSession: Codable, Equatable, Sendable {
    var originStationID: String
    var originEnteredAt: Date
    var lastOriginSeenAt: Date
    var lastReachedStationID: String?
    var lastReachedAt: Date?
    var observedStationIDs: [String]
    var watchedMethodHint: TransitMethod?
    var watchedDestinationHint: String?
}

// MARK: - Persisted Ride Stats Snapshot

struct RideStatsSnapshot: Codable, Equatable, Sendable {
    nonisolated static let currentSchemaVersion = 1
    nonisolated static let maxStoredRecentTrips = 1_000

    var schemaVersion: Int
    var lifetimeTotalTrips: Int
    var lifetimeTotalDistanceMeters: Double
    var lifetimeTotalDurationSeconds: TimeInterval
    var lifetimeTotalStopsRidden: Int
    var lifetimeLine1Trips: Int
    var lifetimeLine2Trips: Int
    var lifetimeSharedCorridorTrips: Int
    var stationStats: [String: StationRidershipStats]
    var lastVisitTimestampByStation: [String: Date]
    var trips: [RecordedTransitTrip]
    var activeSession: ActiveRideCandidateSession?

    nonisolated init(
        schemaVersion: Int = Self.currentSchemaVersion,
        lifetimeTotalTrips: Int = 0,
        lifetimeTotalDistanceMeters: Double = 0,
        lifetimeTotalDurationSeconds: TimeInterval = 0,
        lifetimeTotalStopsRidden: Int = 0,
        lifetimeLine1Trips: Int = 0,
        lifetimeLine2Trips: Int = 0,
        lifetimeSharedCorridorTrips: Int = 0,
        stationStats: [String: StationRidershipStats] = [:],
        lastVisitTimestampByStation: [String: Date] = [:],
        trips: [RecordedTransitTrip] = [],
        activeSession: ActiveRideCandidateSession? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.lifetimeTotalTrips = lifetimeTotalTrips
        self.lifetimeTotalDistanceMeters = lifetimeTotalDistanceMeters
        self.lifetimeTotalDurationSeconds = lifetimeTotalDurationSeconds
        self.lifetimeTotalStopsRidden = lifetimeTotalStopsRidden
        self.lifetimeLine1Trips = lifetimeLine1Trips
        self.lifetimeLine2Trips = lifetimeLine2Trips
        self.lifetimeSharedCorridorTrips = lifetimeSharedCorridorTrips
        self.stationStats = stationStats
        self.lastVisitTimestampByStation = lastVisitTimestampByStation
        self.trips = trips
        self.activeSession = activeSession
    }

    nonisolated static let empty = RideStatsSnapshot()
}

// MARK: - Distance & Duration Formatting

enum RideDistanceUnit: String, CaseIterable, Sendable {
    case miles = "miles"
    case kilometers = "kilometers"

    nonisolated static func from(rawValue: String) -> RideDistanceUnit {
        rawValue == RideDistanceUnit.kilometers.rawValue ? .kilometers : .miles
    }

    nonisolated var shortUnitLabel: String {
        switch self {
        case .miles:
            return "mi"
        case .kilometers:
            return "km"
        }
    }

    nonisolated var fullUnitLabel: String {
        switch self {
        case .miles:
            return "Miles"
        case .kilometers:
            return "Kilometers"
        }
    }

    nonisolated func convert(meters: Double) -> Double {
        switch self {
        case .miles:
            return max(0, meters) / 1_609.344
        case .kilometers:
            return max(0, meters) / 1_000.0
        }
    }
}

enum RideDistanceFormatter {
    nonisolated static func formattedValue(meters: Double, unit: RideDistanceUnit) -> String {
        let converted = unit.convert(meters: meters)
        if converted < 10 {
            return converted.formatted(.number.precision(.fractionLength(1)))
        } else if converted < 100 {
            return converted.formatted(.number.precision(.fractionLength(1)))
        } else {
            return converted.formatted(.number.precision(.fractionLength(0)))
        }
    }

    nonisolated static func formattedWithUnit(meters: Double, unit: RideDistanceUnit) -> String {
        "\(formattedValue(meters: meters, unit: unit)) \(unit.shortUnitLabel)"
    }

    nonisolated static func formattedSecondaryConversion(meters: Double, primaryUnit: RideDistanceUnit) -> String {
        let secondary: RideDistanceUnit = primaryUnit == .miles ? .kilometers : .miles
        return formattedWithUnit(meters: meters, unit: secondary)
    }

    nonisolated static func formattedDuration(seconds: TimeInterval) -> String {
        let totalMinutes = max(0, Int((seconds / 60.0).rounded()))
        if totalMinutes < 60 {
            return "\(totalMinutes)m"
        }
        let hours = totalMinutes / 60
        let mins = totalMinutes % 60
        return mins == 0 ? "\(hours)h" : "\(hours)h \(mins)m"
    }

    nonisolated static func compactStationName(_ fullName: String) -> String {
        fullName
            .replacingOccurrences(of: " International Boulevard Station", with: " Intl Blvd")
            .replacingOccurrences(of: "International District/Chinatown Station", with: "ID/Chinatown")
            .replacingOccurrences(of: "University of Washington Station", with: "UW")
            .replacingOccurrences(of: "Federal Way Downtown Station", with: "Federal Way")
            .replacingOccurrences(of: " Station", with: "")
    }
}

// MARK: - Authentic Link Light Rail Corridor Geometry & Trip Resolver

struct ResolvedCorridorTrip: Equatable, Sendable {
    let originStationID: String
    let destinationStationID: String
    let intermediateStationIDs: [String]
    let transitMethod: TransitMethod
    let distanceMeters: Double
    let stopsCount: Int
    let estimatedRideMinutes: Int
}

enum LinkCorridorCalculator {
    nonisolated private static let transferHubStationID = "International District/Chinatown Station"

    /// Authentic Sound Transit guideway waypoints matching `SeattleTransitMapCanvas` so rail curves
    /// across Portage Bay, Downtown Tunnel, Rainier Valley/Tukwila, and the I-90 Floating Bridge
    /// yield accurate rail mileage rather than straight-line crow-flies cuts.
    nonisolated private static let segmentGuidewayWaypoints: [String: [CLLocationCoordinate2D]] = [
        "University of Washington Station->Capitol Hill Station": [
            CLLocationCoordinate2D(latitude: 47.6438, longitude: -122.3052),
            CLLocationCoordinate2D(latitude: 47.6320, longitude: -122.3158),
        ],
        "Capitol Hill Station->Westlake Station": [
            CLLocationCoordinate2D(latitude: 47.6145, longitude: -122.3238),
            CLLocationCoordinate2D(latitude: 47.6128, longitude: -122.3315),
        ],
        "Westlake Station->Symphony Station": [
            CLLocationCoordinate2D(latitude: 47.6098, longitude: -122.3368),
        ],
        "Pioneer Square Station->International District/Chinatown Station": [
            CLLocationCoordinate2D(latitude: 47.6002, longitude: -122.3302),
        ],
        "SODO Station->Beacon Hill Station": [
            CLLocationCoordinate2D(latitude: 47.5794, longitude: -122.3210),
        ],
        "Rainier Beach Station->Tukwila International Boulevard Station": [
            CLLocationCoordinate2D(latitude: 47.5045, longitude: -122.2718),
            CLLocationCoordinate2D(latitude: 47.4820, longitude: -122.2715),
            CLLocationCoordinate2D(latitude: 47.4652, longitude: -122.2740),
        ],
        "International District/Chinatown Station->Judkins Park": [
            CLLocationCoordinate2D(latitude: 47.5930, longitude: -122.3235),
            CLLocationCoordinate2D(latitude: 47.5906, longitude: -122.3130),
        ],
        "Judkins Park->Mercer Island": [
            CLLocationCoordinate2D(latitude: 47.5901, longitude: -122.2885),
            CLLocationCoordinate2D(latitude: 47.5897, longitude: -122.2640),
        ],
        "Mercer Island->South Bellevue": [
            CLLocationCoordinate2D(latitude: 47.5830, longitude: -122.2205),
            CLLocationCoordinate2D(latitude: 47.5804, longitude: -122.2035),
        ],
        "South Bellevue->Bellevue Downtown": [
            CLLocationCoordinate2D(latitude: 47.5985, longitude: -122.1892),
            CLLocationCoordinate2D(latitude: 47.6080, longitude: -122.1878),
        ],
        "Spring District->Overlake Village": [
            CLLocationCoordinate2D(latitude: 47.6262, longitude: -122.1542),
            CLLocationCoordinate2D(latitude: 47.6308, longitude: -122.1445),
        ],
        "Redmond Technology->Marymoor Village": [
            CLLocationCoordinate2D(latitude: 47.6555, longitude: -122.1215),
        ],
    ]

    /// Resolves the corridor route, distance in meters, intermediate stations, and line between any two Link stations.
    nonisolated static func resolveTrip(
        originStationID: String,
        destinationStationID: String,
        preferredMethod: TransitMethod? = nil
    ) -> ResolvedCorridorTrip? {
        guard originStationID != destinationStationID,
              let origin = TransitStation.stationPair(id: originStationID),
              let destination = TransitStation.stationPair(id: destinationStationID) else {
            return nil
        }

        let bothOnLine1 = origin.isOnLine1 && destination.isOnLine1
        let bothOnLine2 = origin.isOnLine2 && destination.isOnLine2

        // 1. Both stations lie on the shared Lynnwood <-> ID/Chinatown corridor
        if bothOnLine1 && bothOnLine2 {
            let method: TransitMethod
            if let preferredMethod, preferredMethod == .line1 || preferredMethod == .line2 {
                method = preferredMethod
            } else {
                method = .allRail
            }
            let calcLine: TransitMethod = (method == .line2) ? .line2 : .line1
            return buildSingleLineTrip(
                originID: originStationID,
                destinationID: destinationStationID,
                calculationLine: calcLine,
                reportedMethod: method
            )
        }

        // 2. Single-line 1 Line trip
        if bothOnLine1 {
            return buildSingleLineTrip(
                originID: originStationID,
                destinationID: destinationStationID,
                calculationLine: .line1,
                reportedMethod: .line1
            )
        }

        // 3. Single-line 2 Line trip
        if bothOnLine2 {
            return buildSingleLineTrip(
                originID: originStationID,
                destinationID: destinationStationID,
                calculationLine: .line2,
                reportedMethod: .line2
            )
        }

        // 4. Cross-line transfer via International District/Chinatown (e.g. South Seattle <-> Eastside)
        let leg1Line: TransitMethod = origin.isOnLine2 ? .line2 : .line1
        let leg2Line: TransitMethod = destination.isOnLine2 ? .line2 : .line1
        guard let leg1 = buildSingleLineTrip(
            originID: originStationID,
            destinationID: transferHubStationID,
            calculationLine: leg1Line,
            reportedMethod: leg1Line
        ),
        let leg2 = buildSingleLineTrip(
            originID: transferHubStationID,
            destinationID: destinationStationID,
            calculationLine: leg2Line,
            reportedMethod: leg2Line
        ) else {
            return nil
        }

        let combinedIntermediates = leg1.intermediateStationIDs + [transferHubStationID] + leg2.intermediateStationIDs
        return ResolvedCorridorTrip(
            originStationID: originStationID,
            destinationStationID: destinationStationID,
            intermediateStationIDs: combinedIntermediates,
            transitMethod: .allRail,
            distanceMeters: leg1.distanceMeters + leg2.distanceMeters,
            stopsCount: leg1.stopsCount + leg2.stopsCount,
            estimatedRideMinutes: leg1.estimatedRideMinutes + leg2.estimatedRideMinutes + 4
        )
    }

    nonisolated private static func buildSingleLineTrip(
        originID: String,
        destinationID: String,
        calculationLine: TransitMethod,
        reportedMethod: TransitMethod
    ) -> ResolvedCorridorTrip? {
        let stations = TransitStation.stationPairs(for: calculationLine)
        guard let originIndex = stations.firstIndex(where: { $0.id == originID }),
              let destIndex = stations.firstIndex(where: { $0.id == destinationID }),
              originIndex != destIndex else {
            return nil
        }

        let orderedIndices: [Int] = originIndex < destIndex
            ? Array(originIndex...destIndex)
            : Array((destIndex...originIndex).reversed())

        let orderedStations = orderedIndices.map { stations[$0] }
        let intermediates = orderedStations.count > 2
            ? Array(orderedStations.dropFirst().dropLast()).map(\.id)
            : []

        var totalMeters: Double = 0
        for i in 0..<(orderedStations.count - 1) {
            totalMeters += adjacentSegmentDistanceMeters(from: orderedStations[i], to: orderedStations[i + 1])
        }

        let cumulative = SavedRoutePlan.cumulativeMinutes(for: calculationLine)
        let estMinutes: Int
        if originIndex < cumulative.count && destIndex < cumulative.count {
            estMinutes = max(2, abs(cumulative[destIndex] - cumulative[originIndex]))
        } else {
            estMinutes = max(2, abs(destIndex - originIndex) * 3)
        }

        return ResolvedCorridorTrip(
            originStationID: originID,
            destinationStationID: destinationID,
            intermediateStationIDs: intermediates,
            transitMethod: reportedMethod,
            distanceMeters: totalMeters,
            stopsCount: abs(destIndex - originIndex),
            estimatedRideMinutes: estMinutes
        )
    }

    nonisolated private static func adjacentSegmentDistanceMeters(
        from stationA: TransitStationPair,
        to stationB: TransitStationPair
    ) -> Double {
        guard let startCoord = stationA.centerCoordinate,
              let endCoord = stationB.centerCoordinate else {
            return 0
        }

        var path: [CLLocationCoordinate2D] = [startCoord]
        if let forward = segmentGuidewayWaypoints["\(stationA.id)->\(stationB.id)"] {
            path.append(contentsOf: forward)
        } else if let reverse = segmentGuidewayWaypoints["\(stationB.id)->\(stationA.id)"] {
            path.append(contentsOf: reverse.reversed())
        }
        path.append(endCoord)

        var meters: Double = 0
        for idx in 0..<(path.count - 1) {
            let loc1 = CLLocation(latitude: path[idx].latitude, longitude: path[idx].longitude)
            let loc2 = CLLocation(latitude: path[idx + 1].latitude, longitude: path[idx + 1].longitude)
            meters += loc1.distance(from: loc2)
        }
        return meters
    }
}

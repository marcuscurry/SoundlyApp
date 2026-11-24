//
//  Arrival.swift
//  Soundly
//
//  Created by Marcus Curry on 3/18/26.
//

import Foundation

struct Arrival: Identifiable, Codable, Hashable {
    let routeShortName: String
    let tripHeadsign: String
    let stopID: String?
    let vehicleID: String?
    let numberOfStopsAway: Int?
    let scheduledArrivalTimeMs: Int64
    let predictedArrivalTimeMs: Int64?
    let status: String
    let tripStatus: TripStatus?

    init(
        routeShortName: String,
        tripHeadsign: String,
        stopID: String? = nil,
        vehicleID: String? = nil,
        numberOfStopsAway: Int? = nil,
        scheduledArrivalTimeMs: Int64,
        predictedArrivalTimeMs: Int64?,
        status: String,
        tripStatus: TripStatus? = nil
    ) {
        self.routeShortName = routeShortName
        self.tripHeadsign = tripHeadsign
        self.stopID = stopID
        self.vehicleID = vehicleID
        self.numberOfStopsAway = numberOfStopsAway
        self.scheduledArrivalTimeMs = scheduledArrivalTimeMs
        self.predictedArrivalTimeMs = predictedArrivalTimeMs
        self.status = status
        self.tripStatus = tripStatus
    }

    enum CodingKeys: String, CodingKey {
        case routeShortName
        case tripHeadsign
        case stopID = "stopId"
        case vehicleID = "vehicleId"
        case numberOfStopsAway
        case scheduledArrivalTimeMs = "scheduledArrivalTime"
        case predictedArrivalTimeMs = "predictedArrivalTime"
        case status
        case tripStatus
    }

    var id: String {
        "\(routeLabel)-\(tripHeadsign)-\(effectiveArrivalTimeMs)"
    }

    var routeLabel: String {
        routeShortName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Link" : routeShortName
    }

    var effectiveArrivalDate: Date {
        Date(timeIntervalSince1970: TimeInterval(effectiveArrivalTimeMs) / 1_000)
    }

    var isPredicted: Bool {
        validPredictedArrivalTimeMs != nil
    }

    var effectiveArrivalTimeMs: Int64 {
        validPredictedArrivalTimeMs ?? scheduledArrivalTimeMs
    }

    private var validPredictedArrivalTimeMs: Int64? {
        guard let predictedArrivalTimeMs, predictedArrivalTimeMs > 0 else {
            return nil
        }

        return predictedArrivalTimeMs
    }

    var minutesUntilArrival: Int {
        max(0, Int((effectiveArrivalDate.timeIntervalSinceNow / 60).rounded()))
    }

    var relativeMinutesText: String {
        switch minutesUntilArrival {
        case ..<1:
            return "Arriving"
        case 1:
            return "1m"
        default:
            return "\(minutesUntilArrival)m"
        }
    }

    var clockTimeText: String {
        effectiveArrivalDate.formatted(date: .omitted, time: .shortened)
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

    var estimatedLocationText: String? {
        guard let tripStatus else {
            return nil
        }

        let closestStopName = Self.stationDisplayName(for: tripStatus.closestStopID)
        let nextStopName = Self.stationDisplayName(for: tripStatus.nextStopID)

        guard isPlausibleLocationStop(tripStatus.nextStopID) else {
            return nil
        }

        if let nextStopName, shouldShowBoardingLocation(tripStatus: tripStatus) {
            return "Boarding at \(nextStopName)"
        }

        if let closestStopName, let nextStopName, closestStopName != nextStopName {
            return "In transit \(closestStopName) -> \(nextStopName)"
        }

        if let nextStopName {
            return "In transit to \(nextStopName)"
        }

        if let closestStopName {
            return "Near \(closestStopName)"
        }

        return nil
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

    private func shouldShowBoardingLocation(tripStatus: TripStatus) -> Bool {
        if let stopID, tripStatus.nextStopID == stopID, (numberOfStopsAway ?? 1) == 0 {
            return true
        }

        return false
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
    let activeTripID: String?
    let vehicleID: String?
    let closestStopID: String?
    let nextStopID: String?
    let nextStopTimeOffset: Int?
    let scheduleDeviation: Int?
    let phase: String?
    let status: String?

    init(
        activeTripID: String? = nil,
        vehicleID: String? = nil,
        closestStopID: String? = nil,
        nextStopID: String? = nil,
        nextStopTimeOffset: Int? = nil,
        scheduleDeviation: Int? = nil,
        phase: String? = nil,
        status: String? = nil
    ) {
        self.activeTripID = activeTripID
        self.vehicleID = vehicleID
        self.closestStopID = closestStopID
        self.nextStopID = nextStopID
        self.nextStopTimeOffset = nextStopTimeOffset
        self.scheduleDeviation = scheduleDeviation
        self.phase = phase
        self.status = status
    }

    enum CodingKeys: String, CodingKey {
        case activeTripID = "activeTripId"
        case vehicleID = "vehicleId"
        case closestStopID = "closestStop"
        case nextStopID = "nextStop"
        case nextStopTimeOffset
        case scheduleDeviation
        case phase
        case status
    }
}

nonisolated enum RouteDirection: Equatable, Hashable, Sendable {
    case primary
    case secondary
    case unknown
}

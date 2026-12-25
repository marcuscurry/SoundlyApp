import ActivityKit
import Foundation

nonisolated struct TransitApproachMilestone: Codable, Hashable, Sendable {
    var stationName: String
    var expectedDate: Date
}

nonisolated struct TransitActivityAttributes: ActivityAttributes {
    public nonisolated struct ContentState: Codable, Hashable {
        var trackingStartDate: Date
        var arrivalDate: Date
        var status: String
        var realtimeApproachText: String?
        var realtimeUpdatedAt: Date
        var milestones: [TransitApproachMilestone]
        /// Hard corridor stage floor (seconds) — e.g., >= 60s before reaching the prior station, or ~45s while
        /// at Pioneer Square before crossing the departure threshold to Symphony. Optional for Codable compatibility.
        var minimumRemainingSeconds: Int?

        init(
            trackingStartDate: Date = .now,
            arrivalDate: Date,
            status: String,
            realtimeApproachText: String? = nil,
            realtimeUpdatedAt: Date = .now,
            milestones: [TransitApproachMilestone] = [],
            minimumRemainingSeconds: Int? = nil
        ) {
            self.trackingStartDate = trackingStartDate
            self.arrivalDate = arrivalDate
            self.status = status
            self.realtimeApproachText = realtimeApproachText
            self.realtimeUpdatedAt = realtimeUpdatedAt
            self.milestones = milestones
            self.minimumRemainingSeconds = minimumRemainingSeconds
        }

        static func formattedFloorCountdown(seconds: Int) -> String {
            let clamped = max(0, seconds)
            let hours = clamped / 3600
            let mins = (clamped % 3600) / 60
            let secs = clamped % 60
            if hours > 0 {
                return String(format: "%d:%02d:%02d", hours, mins, secs)
            }
            return String(format: "%d:%02d", mins, secs)
        }

        /// Returns true when `approachText` refers to the user's target `boardingStation` (either boarding there
        /// or on the final track segment directly into `boardingStation`).
        private static func approachText(_ approachText: String, targets boardingStation: String) -> Bool {
            approachText == "Boarding at \(boardingStation)"
                || approachText == "In transit to \(boardingStation)"
                || approachText == "Near \(boardingStation)"
                || approachText.hasSuffix("→ \(boardingStation)")
                || approachText.hasSuffix("-> \(boardingStation)")
        }

        /// Returns true when fresh (< 15s) telemetry explicitly places the train at or heading toward an upstream
        /// station prior to `boardingStation`, preventing the countdown from prematurely displaying "Now".
        func isConfirmedUpstream(at date: Date, boardingStation: String) -> Bool {
            guard let realtimeApproachText,
                  !realtimeApproachText.isEmpty,
                  abs(date.timeIntervalSince(realtimeUpdatedAt)) < 15 else {
                return false
            }
            return !Self.approachText(realtimeApproachText, targets: boardingStation)
        }

        /// Enforces the corridor stage floor only while foreground telemetry is actively refreshing (`<= 25s`)
        /// and the arrival is still in the future, preventing Lock Screen countdowns from freezing at `1:07`
        /// after iOS suspends foreground polling when the phone is locked.
        func effectiveMinimumRemainingSeconds(at date: Date) -> Int {
            guard let floorSec = minimumRemainingSeconds,
                  floorSec > 0,
                  arrivalDate.timeIntervalSince(date) > 0,
                  abs(date.timeIntervalSince(realtimeUpdatedAt)) <= 25 else {
                return 0
            }
            return floorSec
        }

        /// Resolves the live train position label (e.g. "In transit to Pioneer Square", "Boarding at Pioneer Square")
        /// using fresh OneBusAway GPS telemetry first so it matches Home 1:1, seamlessly falling back to
        /// upstream milestone estimates only when live telemetry is unavailable or stale (> 75s).
        func liveApproachStatus(at date: Date, boardingStation: String) -> String {
            let secsToTarget = arrivalDate.timeIntervalSince(date)

            // 1. Prefer live OneBusAway vehicle telemetry first (valid for 75s across 12s/30s/60s poll intervals)
            // so Dynamic Island never contradicts Home's live `estimatedLocationText` while the train is still in transit!
            if let realtimeApproachText,
               !realtimeApproachText.isEmpty,
               abs(date.timeIntervalSince(realtimeUpdatedAt)) <= 75 {
                let alreadyBoardingTarget = (realtimeApproachText == "Boarding at \(boardingStation)")
                let isFinalLegToTarget = Self.approachText(realtimeApproachText, targets: boardingStation)
                let telemetryAge = abs(date.timeIntervalSince(realtimeUpdatedAt))

                // Override stale approach text once the arrival countdown has hit <= 8s — unless a brand-new
                // (< 15s) telemetry snapshot still explicitly places the train at an upstream station!
                if secsToTarget <= 8 && !alreadyBoardingTarget && (isFinalLegToTarget || telemetryAge >= 15) {
                    return "Boarding at \(boardingStation)"
                }
                return realtimeApproachText
            }

            if secsToTarget <= 15 {
                return "Boarding at \(boardingStation)"
            }

            // 2. Fallback when locked/offline without recent vehicle telemetry: use conservative schedule phrasing
            // ("In transit to <Station>") rather than claiming "Boarding" at intermediate stops without GPS proof.
            let sorted = milestones.sorted { $0.expectedDate < $1.expectedDate }
            for milestone in sorted {
                let delta = milestone.expectedDate.timeIntervalSince(date)
                if delta >= -15 {
                    return "In transit to \(milestone.stationName)"
                }
            }

            return "In transit to \(boardingStation)"
        }
    }

    // Static trip metadata
    var stationName: String
    var shortStationName: String
    var destinationName: String
    var lineName: String
    var rideMinutes: Int?

    static func compactStationTitle(_ fullName: String) -> String {
        let base = fullName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " Station", with: "")

        switch base {
        case "Tukwila International Boulevard":
            return "Tukwila Intl Blvd"
        case "International District/Chinatown":
            return "Intl District"
        case "University of Washington":
            return "UW"
        case "Federal Way Downtown":
            return "Federal Way"
        case "SeaTac/Airport":
            return "SeaTac"
        case "Bellevue Downtown":
            return "Bellevue"
        case "Redmond Technology":
            return "Redmond Tech"
        case "Downtown Redmond":
            return "Redmond"
        case "Lynnwood City Center":
            return "Lynnwood"
        case "Shoreline North/185th":
            return "Shoreline N"
        case "Shoreline South/148th":
            return "Shoreline S"
        default:
            return base
                .replacingOccurrences(of: " International Boulevard", with: " Intl Blvd")
        }
    }

    static func microStationBadge(_ fullName: String) -> String {
        let compact = compactStationTitle(fullName)
        switch compact {
        case "Mountlake Terrace":
            return "Mountlake"
        case "Shoreline N":
            return "Shore N"
        case "Shoreline S":
            return "Shore S"
        case "U District":
            return "U Dist"
        case "Capitol Hill":
            return "Cap Hill"
        case "Pioneer Square":
            return "Pioneer Sq"
        case "Intl District":
            return "Intl Dist"
        case "Beacon Hill":
            return "Beacon Hl"
        case "Mount Baker":
            return "Mt Baker"
        case "Columbia City":
            return "Columbia"
        case "Rainier Beach":
            return "Rainier"
        case "Tukwila Intl Blvd":
            return "Tukwila"
        case "Angle Lake":
            return "Angle Lk"
        case "Kent Des Moines":
            return "Kent DM"
        case "Federal Way":
            return "Fed Way"
        case "Judkins Park":
            return "Judkins"
        case "Mercer Island":
            return "Mercer Is"
        case "South Bellevue":
            return "S Bellevue"
        case "Spring District":
            return "Spring"
        case "Overlake Village":
            return "Overlake"
        case "Redmond Tech":
            return "Red Tech"
        case "Marymoor Village":
            return "Marymoor"
        default:
            if compact.count <= 10 {
                return compact
            }
            return String(compact.prefix(9)).trimmingCharacters(in: .whitespaces)
        }
    }
}

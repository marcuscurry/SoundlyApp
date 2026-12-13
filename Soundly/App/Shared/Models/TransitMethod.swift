import Foundation

nonisolated enum TransitMethod: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case allRail = "All Rail"
    case line1 = "1 Line"
    case line2 = "2 Line"

    var id: String { rawValue }

    static let productionMethods: [TransitMethod] = [.line1, .line2, .allRail]

    static let stationPickerMethods: [TransitMethod] = [.line1, .line2]

    var stationListTitle: String {
        switch self {
        case .line1:
            return "1 Line Stations"
        case .line2:
            return "2 Line Stations"
        case .allRail:
            return "Link Stations"
        }
    }

    var primaryDirectionTitle: String {
        switch self {
        case .line1, .line2, .allRail:
            return "Toward Lynnwood"
        }
    }

    var secondaryDirectionTitle: String {
        switch self {
        case .line1:
            return "Toward Federal Way"
        case .line2:
            return "Toward Downtown Redmond"
        case .allRail:
            return "Toward Federal Way / Redmond"
        }
    }

    var routeNames: Set<String> {
        switch self {
        case .allRail:
            return []
        case .line1:
            return ["1", "1 Line"]
        case .line2:
            return ["2", "2 Line"]
        }
    }

    func matches(routeShortName: String) -> Bool {
        if self == .allRail {
            return TransitMethod.supportedRouteNames.contains(routeShortName.normalizedRouteName)
        }

        return routeNames.contains(routeShortName.normalizedRouteName)
    }

    static let supportedRouteNames: Set<String> = ["1", "1 Line", "2", "2 Line"]

    nonisolated private static let seattleTimeZone = TimeZone(identifier: "America/Los_Angeles") ?? .current

    /// Returns true if the transit line is scheduled to be closed for the night at the current time in Seattle.
    nonisolated var isCurrentlyClosedForNight: Bool {
        isCurrentlyClosedForNight(at: Date())
    }

    /// Evaluates Sound Transit overnight closure hours in `America/Los_Angeles` regardless of the device's local timezone.
    nonisolated func isCurrentlyClosedForNight(at date: Date) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Self.seattleTimeZone
        let hour = calendar.component(.hour, from: date)
        let minute = calendar.component(.minute, from: date)
        let totalMinutes = hour * 60 + minute

        switch self {
        case .line1:
            // 1 Line closed roughly between 1:00 AM (60m) and 4:45 AM (285m) PT
            return totalMinutes >= 60 && totalMinutes < 285
        case .line2:
            // 2 Line closed roughly between 9:30 PM (1290m) and 5:30 AM (330m) PT
            return totalMinutes >= 1290 || totalMinutes < 330
        case .allRail:
            // Combine both - closed when both lines are closed (1:00 AM to 4:45 AM PT)
            return totalMinutes >= 60 && totalMinutes < 285
        }
    }
    
    var serviceResumeTimeText: String {
        switch self {
        case .line1, .allRail:
            return "5:00 AM"
        case .line2:
            return "5:30 AM"
        }
    }
}

private extension String {
    nonisolated var normalizedRouteName: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

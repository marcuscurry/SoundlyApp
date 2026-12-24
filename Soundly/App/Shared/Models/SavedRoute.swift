import Foundation

// A model is a type that represents app data.
// `Identifiable` lets SwiftUI use SavedRoute in ForEach lists.
// `Codable` lets us encode/decode routes as JSON for storage.
// `Hashable` lets routes be compared and used in sets/dictionaries if needed.
nonisolated struct SavedRoute: Identifiable, Codable, Hashable, Sendable {
    // Route names should stay compact enough to read in a list row.
    static let maximumNameLength = 40

    // `let` means the ID never changes after the route is created.
    // Stable IDs are important because estimates/errors are stored by route ID.
    let id: String

    // `String?` means the name is optional. nil means "use the default endpoint title."
    var name: String?

    // Symbols are optional for backward compatibility with routes saved before symbols existed.
    var symbol: SavedRouteSymbol?

    // The line this route belongs to, such as 1 Line or 2 Line.
    var transitMethod: TransitMethod

    // We store station-pair IDs, not platform stop IDs, because the app can derive
    // the correct platform after it knows the direction of travel.
    var originStationID: String
    var destinationStationID: String

    // Initializers create a valid SavedRoute from individual pieces of data.
    init(
        id: String = UUID().uuidString,
        name: String? = nil,
        symbol: SavedRouteSymbol? = .default,
        transitMethod: TransitMethod,
        originStationID: String,
        destinationStationID: String
    ) {
        self.id = id
        // Normalize once at creation so stored names are already trimmed and length-limited.
        self.name = Self.normalizedName(name)
        self.symbol = symbol
        self.transitMethod = transitMethod
        self.originStationID = originStationID
        self.destinationStationID = destinationStationID
    }

    var title: String {
        // Custom names are optional; unnamed routes describe themselves by endpoints.
        if let name = Self.normalizedName(name) {
            return name
        }

        return "\(originStationID) to \(destinationStationID)"
    }

    var defaultTitle: String {
        // This is always the route's literal endpoints, even when the user has a custom name.
        "\(originStationID) to \(destinationStationID)"
    }

    var displaySymbol: SavedRouteSymbol {
        // Older saved routes may not have symbols yet, so keep a stable fallback.
        symbol ?? .default
    }

    var originStation: TransitStationPair? {
        // Looks up the full station-pair model using the stored ID.
        // The result is optional because stored data could become stale.
        TransitStation.stationPair(id: originStationID)
    }

    var destinationStation: TransitStationPair? {
        // Same idea as originStation, but for the destination.
        TransitStation.stationPair(id: destinationStationID)
    }

    /// True when both origin and destination stations are served by both the 1 Line and 2 Line
    /// (the shared Lynnwood City Center ↔ International District/Chinatown corridor).
    var isSharedCorridor: Bool {
        guard let origin = originStation,
              let destination = destinationStation,
              origin.id != destination.id else {
            return false
        }
        return origin.isOnLine1 && origin.isOnLine2 && destination.isOnLine1 && destination.isOnLine2
    }

    /// Effective transit method for fetching and matching arrivals: `.allRail` (both 1 & 2 Line)
    /// when both stops are on the shared corridor, otherwise the route's single `transitMethod`.
    var effectiveArrivalMethod: TransitMethod {
        isSharedCorridor ? .allRail : transitMethod
    }

    /// Converts stored route choices into the concrete stop and direction needed for live arrivals.
    @MainActor
    var plan: SavedRoutePlan? {
        SavedRoutePlan(route: self)
    }

    /// Exact directional signature of this route. Any change to line, origin, or destination produces a new signature.
    nonisolated var stateSignature: String {
        "\(id)|\(transitMethod.rawValue)|\(originStationID)|\(destinationStationID)"
    }

    /// Returns a copy of this route with origin and destination stations swapped.
    func reversedDirection() -> SavedRoute {
        SavedRoute(
            id: id,
            name: name,
            symbol: symbol,
            transitMethod: transitMethod,
            originStationID: destinationStationID,
            destinationStationID: originStationID
        )
    }

    /// Turns the AppStorage string back into route models.
    static func decodeList(from rawValue: String) -> [SavedRoute] {
        // Stored routes live as JSON in UserDefaults because AppStorage works with strings.
        guard let data = rawValue.data(using: .utf8) else {
            // If the stored string cannot become Data, return an empty list instead of crashing.
            return []
        }

        // `try?` turns thrown errors into nil. The `?? []` fallback keeps the app usable
        // even if saved data gets corrupted or changes shape between app versions.
        return (try? JSONDecoder().decode([SavedRoute].self, from: data)) ?? []
    }

    /// Turns route models into a string that AppStorage can persist.
    static func encodeList(_ routes: [SavedRoute]) -> String {
        guard let data = try? JSONEncoder().encode(routes) else {
            // If encoding ever fails, store an empty JSON array as a safe fallback.
            return "[]"
        }

        // JSONEncoder gives Data; AppStorage wants a String, so convert it here.
        return String(data: data, encoding: .utf8) ?? "[]"
    }

    /// Trims whitespace and length-limits optional route names.
    static func normalizedName(_ name: String?) -> String? {
        guard let name else {
            return nil
        }

        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            // Blank or whitespace-only names behave the same as no custom name.
            return nil
        }

        // `prefix` safely takes at most maximumNameLength characters.
        return String(trimmed.prefix(maximumNameLength))
    }
}

// A route symbol can be either:
// 1. an SF Symbol name, rendered with Image(systemName:), or
// 2. an emoji string, rendered with Text.
nonisolated struct SavedRouteSymbol: Identifiable, Codable, Hashable, Sendable {
    // Nested enum keeps the allowed symbol types small and explicit.
    nonisolated enum Kind: String, Codable, Sendable {
        case systemImage
        case emoji
    }

    // `kind` says how to render `value`.
    let kind: Kind

    // For systemImage, value is something like "house.fill".
    // For emoji, value is something like "🏠".
    let value: String

    // Human-readable label for accessibility and picker text.
    let label: String

    nonisolated init(kind: Kind, value: String, label: String) {
        self.kind = kind
        self.value = value
        self.label = label
    }

    var id: String {
        // Identifiable needs a unique ID. Combining kind and value is enough for presets.
        "\(kind.rawValue)-\(value)"
    }

    nonisolated static let `default` = SavedRouteSymbol.systemImage("tram.fill", label: "Train")

    // Presets mix SF Symbols and emoji so users can choose either app-native or personal labels.
    static let presets: [SavedRouteSymbol] = [
        .default,
        .systemImage("house.fill", label: "Home"),
        .systemImage("car.fill", label: "Car"),
        .systemImage("airplane", label: "Plane"),
        .systemImage("briefcase.fill", label: "Work"),
        .systemImage("graduationcap.fill", label: "School"),
        .systemImage("figure.walk", label: "Walk"),
        .systemImage("bicycle", label: "Bike"),
        .emoji("🏠", label: "Home emoji"),
        .emoji("🚗", label: "Car emoji"),
        .emoji("✈️", label: "Plane emoji"),
    ]

    /// Creates a preset backed by an SF Symbol name.
    nonisolated static func systemImage(_ value: String, label: String) -> SavedRouteSymbol {
        // Static helper functions make preset declarations short and readable.
        SavedRouteSymbol(kind: .systemImage, value: value, label: label)
    }

    /// Creates a preset backed by a single emoji glyph.
    nonisolated static func emoji(_ value: String, label: String = "Emoji") -> SavedRouteSymbol {
        // Only keep the first character so row icons stay visually compact.
        SavedRouteSymbol(kind: .emoji, value: String(value.prefix(1)), label: label)
    }
}

// SavedRoutePlan is the "computed trip plan" version of a SavedRoute.
// SavedRoute stores user choices; SavedRoutePlan resolves those choices into:
// - actual station models
// - direction of travel
// - origin platform stop ID
// - estimated onboard ride time
struct SavedRoutePlan: Hashable {
    let route: SavedRoute
    let origin: TransitStationPair
    let destination: TransitStationPair
    let direction: RouteDirection
    let originStopID: String
    let rideMinutes: Int

    init?(route: SavedRoute) {
        // A valid plan needs two known stations on the same line (or on the shared 1 & 2 Line corridor).
        let planningMethod: TransitMethod = (route.transitMethod == .allRail && route.isSharedCorridor)
            ? .line1
            : route.transitMethod
        guard planningMethod != .allRail,
              let origin = route.originStation,
              let destination = route.destinationStation,
              origin.id != destination.id,
              let originIndex = TransitStation.stationPairs(for: planningMethod).firstIndex(where: { $0.id == origin.id }),
              let destinationIndex = TransitStation.stationPairs(for: planningMethod).firstIndex(where: { $0.id == destination.id }) else {
            // Returning nil from an initializer means "this route cannot form a plan."
            return nil
        }

        self.route = route
        self.origin = origin
        self.destination = destination

        // Station arrays are ordered along the line, so index direction chooses the platform.
        if originIndex > destinationIndex {
            // Moving toward a lower index means using the primary/northbound platform.
            direction = .primary
            originStopID = origin.northboundStop.stopID
        } else {
            // Moving toward a higher index means using the secondary/southbound platform.
            direction = .secondary
            originStopID = origin.southboundStop.stopID
        }

        rideMinutes = Self.estimatedRideMinutes(from: originIndex, to: destinationIndex, method: planningMethod)
    }

    var directionTitle: String {
        // Convert internal direction enum values into user-facing text.
        let displayMethod = route.effectiveArrivalMethod
        switch direction {
        case .primary:
            return displayMethod.primaryDirectionTitle
        case .secondary:
            return displayMethod.secondaryDirectionTitle
        case .unknown:
            return "Direction unavailable"
        }
    }

    /// Returns true when `arrival` serves this route's corridor (both 1 & 2 Line on shared segments,
    /// or the route's single selected line otherwise) in the required direction of travel.
    nonisolated func matchesArrival(_ arrival: Arrival) -> Bool {
        route.effectiveArrivalMethod.matches(routeShortName: arrival.routeLabel)
            && arrival.routeDirection == direction
    }

    /// Filters stop arrivals down to trains that serve this route's origin-to-destination trip.
    nonisolated func matchingArrivals(from arrivals: [Arrival]) -> [Arrival] {
        arrivals.filter { matchesArrival($0) }
    }

    /// Combines the selected next train with the route's ride-time estimate.
    nonisolated func estimate(using arrival: Arrival, upcomingArrivals: [Arrival] = []) -> SavedRouteEstimate {
        SavedRouteEstimate(
            arrival: arrival,
            upcomingArrivals: upcomingArrivals.isEmpty ? [arrival] : upcomingArrivals,
            rideMinutes: rideMinutes,
            generatedAt: .now,
            routeSignature: route.stateSignature
        )
    }

    /// Cumulative travel time (minutes) from Lynnwood City Center along each supported line.
    nonisolated static func cumulativeMinutes(for method: TransitMethod) -> [Int] {
        switch method {
        case .line1, .allRail:
            return line1CumulativeMinutes
        case .line2:
            return line2CumulativeMinutes
        }
    }

    // Cumulative travel time (minutes) from Lynnwood City Center
    nonisolated private static let line1CumulativeMinutes: [Int] = [
        0,   // Lynnwood City Center
        4,   // Mountlake Terrace
        7,   // Shoreline North/185th
        10,  // Shoreline South/148th
        14,  // Northgate
        17,  // Roosevelt
        19,  // U District
        21,  // UW
        25,  // Capitol Hill
        28,  // Westlake
        29,  // Symphony
        31,  // Pioneer Square
        32,  // ID/Chinatown
        34,  // Stadium
        36,  // SODO
        39,  // Beacon Hill
        42,  // Mount Baker
        45,  // Columbia City
        48,  // Othello
        52,  // Rainier Beach
        60,  // Tukwila Intl Blvd
        64,  // SeaTac/Airport
        68,  // Angle Lake
        72,  // Kent Des Moines
        75,  // Star Lake
        79   // Federal Way Downtown
    ]

    nonisolated private static let line2CumulativeMinutes: [Int] = [
        0,   // Lynnwood City Center
        4,   // Mountlake Terrace
        7,   // Shoreline North/185th
        10,  // Shoreline South/148th
        14,  // Northgate
        17,  // Roosevelt
        19,  // U District
        21,  // UW
        25,  // Capitol Hill
        28,  // Westlake
        29,  // Symphony
        31,  // Pioneer Square
        32,  // ID/Chinatown
        36,  // Judkins Park
        42,  // Mercer Island
        46,  // South Bellevue
        51,  // Bellevue Downtown
        53,  // Wilburton
        55,  // Spring District
        59,  // Overlake Village
        62,  // Redmond Technology
        66,  // Marymoor Village
        69   // Downtown Redmond
    ]

    /// Estimates ride time from station count until a schedule/trip-time API is available.
    private static func estimatedRideMinutes(from originIndex: Int, to destinationIndex: Int, method: TransitMethod) -> Int {
        let cumulative: [Int]
        switch method {
        case .line1:
            cumulative = line1CumulativeMinutes
        case .line2:
            cumulative = line2CumulativeMinutes
        case .allRail:
            cumulative = line1CumulativeMinutes
        }
        guard originIndex < cumulative.count, destinationIndex < cumulative.count else {
            return max(3, abs(destinationIndex - originIndex) * 3)
        }
        return max(3, abs(cumulative[destinationIndex] - cumulative[originIndex]))
    }
}

// SavedRouteEstimate combines live data with route-plan data.
// It answers the question: "If I leave on the next train, how long will this route take?"
struct SavedRouteEstimate: Hashable {
    // The next train selected from live arrivals.
    let arrival: Arrival

    // Upcoming trains in the same direction (including the next train).
    let upcomingArrivals: [Arrival]

    // The estimated onboard time between origin and destination.
    let rideMinutes: Int

    // Timestamp for when this estimate object was created.
    let generatedAt: Date

    // Exact route state signature (`id|method|origin|destination`) that produced this estimate.
    let routeSignature: String

    nonisolated init(
        arrival: Arrival,
        upcomingArrivals: [Arrival] = [],
        rideMinutes: Int,
        generatedAt: Date,
        routeSignature: String = ""
    ) {
        self.arrival = arrival
        self.upcomingArrivals = upcomingArrivals.isEmpty ? [arrival] : upcomingArrivals
        self.rideMinutes = rideMinutes
        self.generatedAt = generatedAt
        self.routeSignature = routeSignature
    }

    /// Returns true only if this estimate belongs to the route's exact current line, origin, and destination.
    nonisolated func matches(_ route: SavedRoute) -> Bool {
        routeSignature.isEmpty || routeSignature == route.stateSignature
    }

    /// Minutes until the train reaches the route's origin station.
    var waitMinutes: Int {
        arrival.minutesUntilArrival
    }

    /// Total user-facing estimate: wait time plus onboard ride time.
    var totalMinutes: Int {
        waitMinutes + rideMinutes
    }

    /// Compact text used in the saved-route row badge.
    var totalMinutesText: String {
        switch totalMinutes {
        case ..<1:
            return "Now"
        case 1:
            return "1 min"
        default:
            return "\(totalMinutes) min"
        }
    }

    /// Explains the total estimate in terms of wait and ride components.
    var detailText: String {
        "\(waitMinutes) min wait + \(rideMinutes) min ride"
    }
}

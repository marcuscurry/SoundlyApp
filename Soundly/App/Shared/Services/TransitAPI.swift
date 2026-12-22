//
//  TransitAPI.swift
//  Soundly
//
//  Created by Marcus Curry on 3/18/26.
//

import Foundation

struct TransitAPI {
    struct Configuration {
        let proxyBaseURL: String?
        let directAPIKey: String?

        static var live: Configuration {
            Configuration(
                proxyBaseURL: TransitAPI.configurationValue(named: "TRANSIT_PROXY_BASE_URL"),
                directAPIKey: TransitAPI.configurationValue(named: "TRANSIT_API_KEY")
                    ?? TransitAPI.configurationValue(named: "OBA_API_KEY")
                    ?? TransitAPI.configurationValue(named: "ONEBUSAWAY_API_KEY")
            )
        }
    }

    enum TransitAPIError: LocalizedError {
        case missingConfiguration
        case invalidResponse
        case serviceUnavailable

        var errorDescription: String? {
            switch self {
            case .missingConfiguration:
                #if DEBUG
                return "Live arrivals are not configured for this build. Add TRANSIT_PROXY_BASE_URL or OBA_API_KEY to your Xcode scheme, app target, or local .env file."
                #else
                return "Live arrivals are temporarily unavailable."
                #endif
            case .invalidResponse:
                return "The transit API returned an unexpected response."
            case .serviceUnavailable:
                return "Live arrivals are temporarily unavailable. Please try again soon."
            }
        }
    }

    private let session: URLSession
    private let configuration: Configuration
    private let maxAttempts: Int

    init(session: URLSession = .shared, configuration: Configuration = .live, maxAttempts: Int = 3) {
        self.session = session
        self.configuration = configuration
        self.maxAttempts = max(1, maxAttempts)
    }

    func fetchArrivals(
        stopID: String,
        method: TransitMethod,
        minutesBefore: Int = 2,
        minutesAfter: Int = 60,
        bypassCache: Bool = false
    ) async throws -> [Arrival] {
        let (arrivals, _) = try await fetchArrivalsAndAlerts(
            stopID: stopID,
            method: method,
            minutesBefore: minutesBefore,
            minutesAfter: minutesAfter,
            bypassCache: bypassCache
        )
        return arrivals
    }

    func fetchArrivalsAndAlerts(
        stopID: String,
        method: TransitMethod,
        minutesBefore: Int = 2,
        minutesAfter: Int = 60,
        bypassCache: Bool = false
    ) async throws -> (arrivals: [Arrival], alerts: [TransitAlert]) {
        let url = try requestURL(
            for: stopID,
            minutesBefore: minutesBefore,
            minutesAfter: minutesAfter
        )
        var request = URLRequest(url: url)
        if bypassCache {
            request.cachePolicy = .reloadIgnoringLocalCacheData
        }
        
        var lastError: Error?
        let retryDelayNs: UInt64 = 250_000_000 // 250ms
        
        for attempt in 1...maxAttempts {
            do {
                #if DEBUG
                NSLog("🔗 Requesting URL (Attempt \(attempt)/\(maxAttempts)): %@", url.absoluteString)
                #endif
                let (data, response) = try await session.data(for: request)
                guard let httpResponse = response as? HTTPURLResponse, (200..<300).contains(httpResponse.statusCode) else {
                    throw TransitAPIError.serviceUnavailable
                }
                #if DEBUG
                NSLog("ℹ️ Response headers for %@: %@", stopID, httpResponse.allHeaderFields)
                #endif

                // Handle "null" literal or empty data returned by the API (e.g. inactive stops)
                if data.isEmpty {
                    return ([], [])
                }
                if let jsonString = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   jsonString == "null" {
                    #if DEBUG
                    NSLog("ℹ️ Received 'null' response for stop %@", stopID)
                    #endif
                    return ([], [])
                }

                do {
                    let decodedResponse = try JSONDecoder().decode(OneBusAwayResponse.self, from: data)
                    let arrivals = Self.sanitizedArrivals(
                        decodedResponse.data.entry.arrivalsAndDepartures,
                        method: method
                    )
                    let alerts = Self.sanitizedAlerts(
                        decodedResponse.data.references?.situations ?? [],
                        routes: decodedResponse.data.references?.routes ?? [],
                        entrySituationIDs: decodedResponse.data.entry.situationIds ?? [],
                        rawArrivals: decodedResponse.data.entry.arrivalsAndDepartures,
                        queriedStopID: stopID,
                        method: method
                    )
                    return (arrivals, alerts)
                } catch {
                    #if DEBUG
                    if let jsonString = String(data: data, encoding: .utf8) {
                        NSLog("🚨 Failed to decode Transit API response: %@", "\(error)")
                        NSLog("Raw JSON response: %@", jsonString)
                    }
                    #endif
                    
                    // Layer 2: Parsing Protection
                    // If the payload contains HTML tags or error messages instead of standard JSON,
                    // return empty arrivals/alerts instead of failing the whole app UI.
                    if let rawString = String(data: data, encoding: .utf8),
                       (rawString.contains("html") || rawString.contains("error") || rawString.contains("code")) {
                        #if DEBUG
                        NSLog("ℹ️ Decoded error payload/HTML as empty arrivals for stop %@", stopID)
                        #endif
                        return ([], [])
                    }
                    
                    throw TransitAPIError.invalidResponse
                }
            } catch {
                if Self.isCancellationError(error) || Task.isCancelled {
                    throw CancellationError()
                }
                lastError = error
                if attempt < maxAttempts {
                    #if DEBUG
                    NSLog("⚠️ Fetch failed (Attempt \(attempt)), retrying in 250ms... Error: %@", error.localizedDescription)
                    #endif
                    try? await Task.sleep(nanoseconds: retryDelayNs)
                }
            }
        }
        
        throw lastError ?? TransitAPIError.serviceUnavailable
    }

    static func isCancellationError(_ error: Error) -> Bool {
        if error is CancellationError {
            return true
        }
        if let urlError = error as? URLError, urlError.code == .cancelled {
            return true
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return true
        }
        if nsError.domain == "Swift.CancellationError" {
            return true
        }
        return false
    }

    static func sanitizedArrivals(_ arrivals: [Arrival], method: TransitMethod, now: Date = .now) -> [Arrival] {
        var seenArrivalKeys: Set<String> = []

        return arrivals
            .filter { method.matches(routeShortName: $0.routeLabel) }
            .filter { $0.shouldDisplayOnArrivalBoard(at: now) }
            .sorted { $0.effectiveArrivalTimeMs < $1.effectiveArrivalTimeMs }
            .filter { arrival in
                // OneBusAway can return duplicate entries for the same route/headsign/time.
                // Keep the first sorted copy so SwiftUI and users see one row per train time.
                let key: String
                if let tripID = arrival.tripID, !tripID.isEmpty {
                    key = "\(arrival.routeLabel)|\(tripID)|\(arrival.scheduledArrivalTimeMs)"
                } else {
                    key = "\(arrival.routeLabel)|\(arrival.tripHeadsign)|\(arrival.effectiveArrivalTimeMs)"
                }
                return seenArrivalKeys.insert(key).inserted
            }
    }

    static func sanitizedAlerts(
        _ situations: [TransitAlert],
        routes: [OneBusAwayRouteReference] = [],
        entrySituationIDs: [String] = [],
        rawArrivals: [Arrival] = [],
        queriedStopID: String = "",
        method: TransitMethod = .allRail,
        now: Date = .now
    ) -> [TransitAlert] {
        guard !situations.isEmpty else { return [] }

        var routeShortNameByID: [String: String] = [:]
        for route in routes {
            let candidate = (route.shortName ?? route.longName ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !candidate.isEmpty {
                routeShortNameByID[route.id] = candidate
            }
        }

        // Map alert IDs referenced directly on Link rail arrivals to their Link route labels.
        var arrivalLinkedRouteNamesByAlertID: [String: [String]] = [:]
        for arrival in rawArrivals where TransitMethod.allRail.matches(routeShortName: arrival.routeLabel) {
            for situationID in arrival.situationIDs ?? [] {
                var list = arrivalLinkedRouteNamesByAlertID[situationID, default: []]
                if !list.contains(arrival.routeLabel) {
                    list.append(arrival.routeLabel)
                }
                arrivalLinkedRouteNamesByAlertID[situationID] = list
            }
        }

        let stopReferencedIDs = Set(entrySituationIDs)
        let linkArrivalReferencedIDs = Set(arrivalLinkedRouteNamesByAlertID.keys)

        var enriched: [TransitAlert] = []
        for situation in situations {
            let hasRawSummary = !(situation.summary?.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            let hasRawDesc = !(situation.description?.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            guard hasRawSummary || hasRawDesc else { continue }
            guard situation.isActive(at: now) else { continue }

            var mappedRouteNames: [String] = situation.affectedRouteShortNames ?? []
            var explicitlyTargetsNonLinkRoutesOnly = false

            if let affects = situation.allAffects, !affects.isEmpty {
                let affectedRouteIDs = affects.compactMap(\.routeID).filter { !$0.isEmpty }
                let targetsQueriedStop = !queriedStopID.isEmpty && affects.contains { $0.stopID == queriedStopID }

                var resolvedFromAffects: [String] = []
                for routeID in affectedRouteIDs {
                    if let shortName = routeShortNameByID[routeID] {
                        if !resolvedFromAffects.contains(shortName) {
                            resolvedFromAffects.append(shortName)
                        }
                    } else if routeID.uppercased().contains("100479") {
                        if !resolvedFromAffects.contains("1 Line") {
                            resolvedFromAffects.append("1 Line")
                        }
                    } else if routeID.uppercased().contains("2LINE") {
                        if !resolvedFromAffects.contains("2 Line") {
                            resolvedFromAffects.append("2 Line")
                        }
                    }
                }

                for name in resolvedFromAffects where !mappedRouteNames.contains(name) {
                    mappedRouteNames.append(name)
                }

                // If `allAffects` explicitly targets specific routes and every resolved route is a non-Link bus route
                // (not targeting this stop and not attached to a Link rail arrival), exclude it from Link alerts.
                if !resolvedFromAffects.isEmpty,
                   !resolvedFromAffects.contains(where: { TransitMethod.allRail.matches(routeShortName: $0) }),
                   !targetsQueriedStop,
                   !stopReferencedIDs.contains(situation.id),
                   !linkArrivalReferencedIDs.contains(situation.id) {
                    explicitlyTargetsNonLinkRoutesOnly = true
                }
            }

            guard !explicitlyTargetsNonLinkRoutesOnly else { continue }

            if let arrivalRoutes = arrivalLinkedRouteNamesByAlertID[situation.id] {
                for name in arrivalRoutes where !mappedRouteNames.contains(name) {
                    mappedRouteNames.append(name)
                }
            }

            let updatedAlert = situation.withAffectedRouteShortNames(mappedRouteNames)
            guard updatedAlert.isRelevant(for: method) else { continue }
            enriched.append(updatedAlert)
        }

        return deduplicatedAndSortedAlerts(enriched)
    }

    /// Deduplicates alerts across northbound/southbound platform queries by ID and identical normalized text,
    /// merging affected line badges and sorting active train disruptions ahead of schedule/facility notices.
    static func deduplicatedAndSortedAlerts(_ alerts: [TransitAlert]) -> [TransitAlert] {
        guard !alerts.isEmpty else { return [] }

        var mergedByContentKey: [String: TransitAlert] = [:]
        var seenIDs: Set<String> = []
        var insertionOrder: [String] = []

        for alert in alerts {
            guard seenIDs.insert(alert.id).inserted else { continue }

            let contentKey = "\(alert.cleanTitle.lowercased())||\(alert.descriptionText.lowercased())"
            if let existing = mergedByContentKey[contentKey] {
                var combinedNames = existing.affectedRouteShortNames ?? []
                for name in alert.affectedRouteShortNames ?? [] where !combinedNames.contains(name) {
                    combinedNames.append(name)
                }
                mergedByContentKey[contentKey] = existing.withAffectedRouteShortNames(combinedNames)
            } else {
                mergedByContentKey[contentKey] = alert
                insertionOrder.append(contentKey)
            }
        }

        var orderIndexByKey: [String: Int] = [:]
        for (idx, key) in insertionOrder.enumerated() {
            orderIndexByKey[key] = idx
        }

        return insertionOrder
            .compactMap { mergedByContentKey[$0] }
            .sorted { lhs, rhs in
                if lhs.category != rhs.category {
                    return lhs.category < rhs.category
                }
                if let lTime = lhs.creationTime, let rTime = rhs.creationTime, lTime != rTime {
                    return lTime > rTime
                }
                let lKey = "\(lhs.cleanTitle.lowercased())||\(lhs.descriptionText.lowercased())"
                let rKey = "\(rhs.cleanTitle.lowercased())||\(rhs.descriptionText.lowercased())"
                return (orderIndexByKey[lKey] ?? 0) < (orderIndexByKey[rKey] ?? 0)
            }
    }

    func requestURL(
        for stopID: String,
        minutesBefore: Int = 2,
        minutesAfter: Int = 60
    ) throws -> URL {
        let clampedBefore = max(0, minutesBefore)
        let clampedAfter = min(max(15, minutesAfter), 240)

        if let proxyURL = configuration.proxyBaseURL,
           var components = URLComponents(string: proxyURL) {
            components.queryItems = (components.queryItems ?? []) + [
                URLQueryItem(name: "stopId", value: stopID),
                URLQueryItem(name: "minutesBefore", value: "\(clampedBefore)"),
                URLQueryItem(name: "minutesAfter", value: "\(clampedAfter)"),
            ]

            if let url = components.url {
                return url
            }
        }

        #if DEBUG
        if let apiKey = configuration.directAPIKey {
            var components = URLComponents()
            components.scheme = "https"
            components.host = "api.pugetsound.onebusaway.org"
            components.path = "/api/where/arrivals-and-departures-for-stop/\(stopID).json"
            components.queryItems = [
                URLQueryItem(name: "key", value: apiKey),
                URLQueryItem(name: "minutesBefore", value: "\(clampedBefore)"),
                URLQueryItem(name: "minutesAfter", value: "\(clampedAfter)"),
            ]

            if let url = components.url {
                return url
            }
        }
        #endif

        throw TransitAPIError.missingConfiguration
    }

    private static func configurationValue(named key: String) -> String? {
        if let environmentValue = ProcessInfo.processInfo.environment[key], !environmentValue.isEmpty {
            return environmentValue
        }

        if let bundleValue = Bundle.main.object(forInfoDictionaryKey: key) as? String, !bundleValue.isEmpty {
            return bundleValue
        }

        if let debugValue = debugDotEnvValue(named: key) {
            return debugValue
        }

        return nil
    }

    private static func debugDotEnvValue(named key: String) -> String? {
        #if DEBUG && (targetEnvironment(simulator) || os(macOS))
        guard let envFileURL = debugDotEnvFileURL() else {
            return nil
        }

        do {
            let contents = try String(contentsOf: envFileURL, encoding: .utf8)
            return parseDotEnv(contents: contents)[key]
        } catch {
            return nil
        }
        #else
        return nil
        #endif
    }

    private static func debugDotEnvFileURL() -> URL? {
        #if DEBUG && (targetEnvironment(simulator) || os(macOS))
        let fileManager = FileManager.default
        var searchURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()

        for _ in 0..<8 {
            let candidateURL = searchURL.appendingPathComponent(".env")
            if fileManager.fileExists(atPath: candidateURL.path) {
                return candidateURL
            }

            searchURL.deleteLastPathComponent()
        }

        return nil
        #else
        return nil
        #endif
    }

    static func parseDotEnv(contents: String) -> [String: String] {
        var values: [String: String] = [:]

        for rawLine in contents.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#"), let separatorIndex = line.firstIndex(of: "=") else {
                continue
            }

            let key = String(line[..<separatorIndex]).trimmingCharacters(in: .whitespacesAndNewlines)
            let valueStartIndex = line.index(after: separatorIndex)
            let value = String(line[valueStartIndex...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))

            guard !key.isEmpty, !value.isEmpty else {
                continue
            }

            values[key] = value
        }

        return values
    }
}

private struct OneBusAwayResponse: Decodable {
    let data: OneBusAwayResponseData
}

private struct OneBusAwayResponseData: Decodable {
    let entry: OneBusAwayEntry
    let references: OneBusAwayReferences?
}

struct OneBusAwayRouteReference: Decodable, Sendable {
    let id: String
    let shortName: String?
    let longName: String?
}

private struct OneBusAwayReferences: Decodable {
    let situations: [TransitAlert]?
    let routes: [OneBusAwayRouteReference]?
}

private struct OneBusAwayEntry: Decodable {
    let arrivalsAndDepartures: [Arrival]
    let situationIds: [String]?
}

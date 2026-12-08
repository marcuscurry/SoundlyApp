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

    init(session: URLSession = .shared, configuration: Configuration = .live) {
        self.session = session
        self.configuration = configuration
    }

    func fetchArrivals(
        stopID: String,
        method: TransitMethod,
        minutesBefore: Int = 2,
        minutesAfter: Int = 60
    ) async throws -> [Arrival] {
        let (arrivals, _) = try await fetchArrivalsAndAlerts(
            stopID: stopID,
            method: method,
            minutesBefore: minutesBefore,
            minutesAfter: minutesAfter
        )
        return arrivals
    }

    func fetchArrivalsAndAlerts(
        stopID: String,
        method: TransitMethod,
        minutesBefore: Int = 2,
        minutesAfter: Int = 60
    ) async throws -> (arrivals: [Arrival], alerts: [TransitAlert]) {
        let url = try requestURL(
            for: stopID,
            minutesBefore: minutesBefore,
            minutesAfter: minutesAfter
        )
        
        var lastError: Error?
        let maxAttempts = 3
        let retryDelayNs: UInt64 = 250_000_000 // 250ms
        
        for attempt in 1...maxAttempts {
            do {
                #if DEBUG
                NSLog("🔗 Requesting URL (Attempt \(attempt)/\(maxAttempts)): %@", url.absoluteString)
                #endif
                let (data, response) = try await session.data(from: url)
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
                    let alerts = decodedResponse.data.references?.situations ?? []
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

private struct OneBusAwayReferences: Decodable {
    let situations: [TransitAlert]?
}

private struct OneBusAwayEntry: Decodable {
    let arrivalsAndDepartures: [Arrival]
}

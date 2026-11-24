//
//  SoundlyTests.swift
//  SoundlyTests
//
//  Created by Marcus Curry on 3/18/26.
//

import XCTest
@testable import Soundly
import CoreLocation

final class SoundlyTests: XCTestCase {
    func testArrivalUsesPredictedTimeWhenAvailable() throws {
        let scheduled = Int64(Date().addingTimeInterval(10 * 60).timeIntervalSince1970 * 1_000)
        let predicted = Int64(Date().addingTimeInterval(5 * 60).timeIntervalSince1970 * 1_000)
        let arrival = Arrival(
            routeShortName: "1 Line",
            tripHeadsign: "Angle Lake",
            scheduledArrivalTimeMs: scheduled,
            predictedArrivalTimeMs: predicted,
            status: "On time"
        )

        XCTAssertEqual(arrival.effectiveArrivalDate.timeIntervalSince1970, TimeInterval(predicted) / 1_000)
        XCTAssertTrue(arrival.isPredicted)
    }

    func testArrivalIgnoresZeroPredictedTime() throws {
        let scheduled = Int64(Date().addingTimeInterval(10 * 60).timeIntervalSince1970 * 1_000)
        let arrival = Arrival(
            routeShortName: "2 Line",
            tripHeadsign: "Lynnwood City Center",
            scheduledArrivalTimeMs: scheduled,
            predictedArrivalTimeMs: 0,
            status: "Scheduled"
        )

        XCTAssertEqual(arrival.effectiveArrivalTimeMs, scheduled)
        XCTAssertFalse(arrival.isPredicted)
    }

    func testArrivalRelativeMinutesTextUsesCompactMinuteSuffix() throws {
        let immediateArrival = Arrival(
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            scheduledArrivalTimeMs: Int64(Date().timeIntervalSince1970 * 1_000),
            predictedArrivalTimeMs: nil,
            status: "Scheduled"
        )
        let arrival = Arrival(
            routeShortName: "1 Line",
            tripHeadsign: "Federal Way Downtown",
            scheduledArrivalTimeMs: Int64(Date().addingTimeInterval(5 * 60).timeIntervalSince1970 * 1_000),
            predictedArrivalTimeMs: nil,
            status: "Scheduled"
        )

        XCTAssertEqual(immediateArrival.relativeMinutesText, "0m")
        XCTAssertEqual(arrival.relativeMinutesText, "5m")
    }

    func testTransitMethodFiltersExpectedRoutes() throws {
        XCTAssertTrue(TransitMethod.allRail.matches(routeShortName: "1 Line"))
        XCTAssertTrue(TransitMethod.allRail.matches(routeShortName: "2"))
        XCTAssertTrue(TransitMethod.line1.matches(routeShortName: "1"))
        XCTAssertFalse(TransitMethod.line1.matches(routeShortName: "2"))
        XCTAssertTrue(TransitMethod.line2.matches(routeShortName: "2 Line"))
        XCTAssertFalse(TransitMethod.line2.matches(routeShortName: "1 Line"))
    }

    func testTransitAPIParsesDotEnvValues() throws {
        let values = TransitAPI.parseDotEnv(contents: """
        # Local config
        OBA_API_KEY="test-key"
        TRANSIT_PROXY_BASE_URL=https://example.com/get_arrivals
        EMPTY_VALUE=
        """)

        XCTAssertEqual(values["OBA_API_KEY"], "test-key")
        XCTAssertEqual(values["TRANSIT_PROXY_BASE_URL"], "https://example.com/get_arrivals")
        XCTAssertNil(values["EMPTY_VALUE"])
    }

    func testNearestLine1StationPairUsesClosestCoordinates() throws {
        let location = CLLocation(latitude: 47.6766, longitude: -122.3160)

        let nearestStation = TransitStationPair.nearestLine1Pair(to: location)

        XCTAssertEqual(nearestStation?.name, "Roosevelt Station")
    }

    func testLine1StationPairsRepresentOneStationWithTwoDirections() throws {
        let rooseveltStation = try XCTUnwrap(TransitStation.stationPair(id: "Roosevelt Station"))

        XCTAssertEqual(rooseveltStation.name, "Roosevelt Station")
        XCTAssertEqual(rooseveltStation.northboundStop.stopID, "40_990004")
        XCTAssertEqual(rooseveltStation.southboundStop.stopID, "40_990003")
        XCTAssertEqual(TransitStation.stationPair(containing: "40_990004")?.id, rooseveltStation.id)
        XCTAssertEqual(TransitStation.stationPair(containing: "40_990003")?.id, rooseveltStation.id)
    }

    func testLine2StationPairsIncludeEastsideStops() throws {
        let bellevueStation = try XCTUnwrap(TransitStation.line2StationPairs.first { $0.name == "Bellevue Downtown" })
        let downtownRedmondStation = try XCTUnwrap(TransitStation.stationPair(containing: "40_E31-T2"))

        XCTAssertEqual(bellevueStation.northboundStop.stopID, "40_E15-T1")
        XCTAssertEqual(bellevueStation.southboundStop.stopID, "40_E15-T2")
        XCTAssertEqual(downtownRedmondStation.name, "Downtown Redmond")
    }

    func testRouteDirectionInfersCommonTerminals() throws {
        let northboundArrival = Arrival(
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            scheduledArrivalTimeMs: 1,
            predictedArrivalTimeMs: nil,
            status: ""
        )
        let southboundArrival = Arrival(
            routeShortName: "1 Line",
            tripHeadsign: "Federal Way Downtown",
            scheduledArrivalTimeMs: 1,
            predictedArrivalTimeMs: nil,
            status: ""
        )
        let redmondArrival = Arrival(
            routeShortName: "2 Line",
            tripHeadsign: "Downtown Redmond",
            scheduledArrivalTimeMs: 1,
            predictedArrivalTimeMs: nil,
            status: ""
        )

        XCTAssertEqual(northboundArrival.routeDirection, .primary)
        XCTAssertEqual(southboundArrival.routeDirection, .secondary)
        XCTAssertEqual(redmondArrival.routeDirection, .secondary)
    }

    func testArrivalEstimatedLocationShowsBoardingStation() throws {
        let arrival = Arrival(
            routeShortName: "1 Line",
            tripHeadsign: "Federal Way Downtown",
            stopID: "40_990003",
            numberOfStopsAway: 0,
            scheduledArrivalTimeMs: 1,
            predictedArrivalTimeMs: nil,
            status: "",
            tripStatus: TripStatus(
                closestStopID: "40_990003",
                nextStopID: "40_990003",
                nextStopTimeOffset: 3
            )
        )

        XCTAssertEqual(arrival.estimatedLocationText, "Boarding at Roosevelt Station")
    }

    func testArrivalEstimatedLocationShowsInTransitStations() throws {
        let arrival = Arrival(
            routeShortName: "2 Line",
            tripHeadsign: "Downtown Redmond",
            scheduledArrivalTimeMs: 1,
            predictedArrivalTimeMs: nil,
            status: "",
            tripStatus: TripStatus(
                closestStopID: "40_990004",
                nextStopID: "40_990006",
                nextStopTimeOffset: 90
            )
        )

        XCTAssertEqual(arrival.estimatedLocationText, "In transit Roosevelt Station -> Northgate Station")
    }

    func testArrivalEstimatedLocationHidesStationsPastSelectedStop() throws {
        let arrival = Arrival(
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            stopID: "40_532",
            numberOfStopsAway: 1,
            scheduledArrivalTimeMs: 1,
            predictedArrivalTimeMs: nil,
            status: "",
            tripStatus: TripStatus(
                closestStopID: "40_N17-T1",
                nextStopID: "40_N17-T1",
                nextStopTimeOffset: 30
            )
        )

        XCTAssertNil(arrival.estimatedLocationText)
    }

    func testSavedRouteStorageRoundTripsRoutes() throws {
        let route = SavedRoute(
            id: "route-1",
            name: "Home to Airport",
            symbol: .systemImage("airplane", label: "Plane"),
            transitMethod: .line1,
            originStationID: "Roosevelt Station",
            destinationStationID: "Capitol Hill Station"
        )

        let encoded = SavedRoute.encodeList([route])
        let decoded = SavedRoute.decodeList(from: encoded)

        XCTAssertEqual(decoded, [route])
    }

    func testSavedRouteUsesDefaultSymbolWhenNoneIsStored() throws {
        let route = SavedRoute(
            symbol: nil,
            transitMethod: .line1,
            originStationID: "Westlake Station",
            destinationStationID: "Lynnwood City Center"
        )

        XCTAssertNil(route.symbol)
        XCTAssertEqual(route.displaySymbol, .default)
    }

    func testSavedRouteEmojiSymbolUsesSingleCharacter() throws {
        let symbol = SavedRouteSymbol.emoji("🏠🚗", label: "Home")

        XCTAssertEqual(symbol.kind, .emoji)
        XCTAssertEqual(symbol.value, "🏠")
    }

    func testSavedRouteTitleUsesCustomNameWhenAvailable() throws {
        let route = SavedRoute(
            name: "Westlake to Lynnwood",
            transitMethod: .line1,
            originStationID: "Westlake Station",
            destinationStationID: "Lynnwood City Center"
        )

        XCTAssertEqual(route.title, "Westlake to Lynnwood")
        XCTAssertEqual(route.defaultTitle, "Westlake Station to Lynnwood City Center")
    }

    func testSavedRouteNameFallsBackWhenBlank() throws {
        let route = SavedRoute(
            name: "   ",
            transitMethod: .line1,
            originStationID: "Westlake Station",
            destinationStationID: "Lynnwood City Center"
        )

        XCTAssertNil(route.name)
        XCTAssertEqual(route.title, "Westlake Station to Lynnwood City Center")
    }

    func testSavedRouteNameIsLimitedToMaximumLength() throws {
        let route = SavedRoute(
            name: String(repeating: "A", count: SavedRoute.maximumNameLength + 10),
            transitMethod: .line1,
            originStationID: "Westlake Station",
            destinationStationID: "Lynnwood City Center"
        )

        XCTAssertEqual(route.name?.count, SavedRoute.maximumNameLength)
    }

    func testSavedRoutePlanChoosesSouthboundPlatformForLaterStation() throws {
        let route = SavedRoute(
            transitMethod: .line1,
            originStationID: "Roosevelt Station",
            destinationStationID: "Capitol Hill Station"
        )

        let plan = try XCTUnwrap(route.plan)

        XCTAssertEqual(plan.direction, .secondary)
        XCTAssertEqual(plan.originStopID, "40_990003")
        XCTAssertEqual(plan.rideMinutes, 6)
    }

    func testSavedRoutePlanChoosesNorthboundPlatformForEarlierStation() throws {
        let route = SavedRoute(
            transitMethod: .line1,
            originStationID: "Capitol Hill Station",
            destinationStationID: "Roosevelt Station"
        )

        let plan = try XCTUnwrap(route.plan)

        XCTAssertEqual(plan.direction, .primary)
        XCTAssertEqual(plan.originStopID, "40_99603")
        XCTAssertEqual(plan.rideMinutes, 6)
    }

    func testSavedRouteEstimateAddsWaitAndRideTime() throws {
        let arrival = Arrival(
            routeShortName: "1 Line",
            tripHeadsign: "Federal Way Downtown",
            scheduledArrivalTimeMs: Int64(Date().addingTimeInterval(5 * 60).timeIntervalSince1970 * 1_000),
            predictedArrivalTimeMs: nil,
            status: "Scheduled"
        )

        let estimate = SavedRouteEstimate(arrival: arrival, rideMinutes: 12, generatedAt: .now)

        XCTAssertEqual(estimate.totalMinutes, estimate.waitMinutes + 12)
        XCTAssertEqual(estimate.detailText, "\(estimate.waitMinutes) min wait + 12 min ride")
    }

    func testTransitAPIProxyURLIncludesProductionWindow() throws {
        let api = TransitAPI(
            configuration: TransitAPI.Configuration(
                proxyBaseURL: "https://example.com/get_arrivals?client=soundly-ios",
                directAPIKey: nil
            )
        )

        let url = try api.requestURL(for: "40_990003")
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let queryItems = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).compactMap { item in
            item.value.map { (item.name, $0) }
        })

        XCTAssertEqual(queryItems["client"], "soundly-ios")
        XCTAssertEqual(queryItems["stopId"], "40_990003")
        XCTAssertEqual(queryItems["minutesBefore"], "0")
        XCTAssertEqual(queryItems["minutesAfter"], "60")
    }

    func testTransitAPIFetchesFiltersAndSortsProxyResponse() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let now = Int64(Date().timeIntervalSince1970 * 1_000)

        MockURLProtocol.requestHandler = { _ in
            let response = HTTPURLResponse(
                url: URL(string: "https://example.com/get_arrivals")!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!
            let data = """
            {
              "data": {
                "entry": {
                  "arrivalsAndDepartures": [
                    {
                      "routeShortName": "2 Line",
                      "tripHeadsign": "Redmond Technology",
                      "scheduledArrivalTime": \(now + 120000),
                      "predictedArrivalTime": null,
                      "status": "Scheduled"
                    },
                    {
                      "routeShortName": "1 Line",
                      "tripHeadsign": "Federal Way Downtown",
                      "scheduledArrivalTime": \(now + 600000),
                      "predictedArrivalTime": null,
                      "status": "Scheduled"
                    },
                    {
                      "routeShortName": "1 Line",
                      "tripHeadsign": "Lynnwood City Center",
                      "scheduledArrivalTime": \(now + 180000),
                      "predictedArrivalTime": null,
                      "status": "Scheduled"
                    }
                  ]
                }
              }
            }
            """.data(using: .utf8)!

            return (response, data)
        }

        let api = TransitAPI(
            session: session,
            configuration: TransitAPI.Configuration(proxyBaseURL: "https://example.com/get_arrivals", directAPIKey: nil)
        )

        let arrivals = try await api.fetchArrivals(stopID: "40_990003", method: .line1)

        XCTAssertEqual(arrivals.map(\.tripHeadsign), ["Lynnwood City Center", "Federal Way Downtown"])
    }

    func testTransitAPISanitizesPastAndDuplicateArrivals() throws {
        let now = Date()
        let past = Int64(now.addingTimeInterval(-60).timeIntervalSince1970 * 1_000)
        let firstFuture = Int64(now.addingTimeInterval(5 * 60).timeIntervalSince1970 * 1_000)
        let secondFuture = Int64(now.addingTimeInterval(8 * 60).timeIntervalSince1970 * 1_000)
        let duplicateArrival = Arrival(
            routeShortName: "2 Line",
            tripHeadsign: "Lynnwood City Center",
            scheduledArrivalTimeMs: firstFuture,
            predictedArrivalTimeMs: 0,
            status: "Scheduled"
        )
        let arrivals = [
            Arrival(
                routeShortName: "2 Line",
                tripHeadsign: "Lynnwood City Center",
                scheduledArrivalTimeMs: past,
                predictedArrivalTimeMs: nil,
                status: "Departed"
            ),
            duplicateArrival,
            duplicateArrival,
            Arrival(
                routeShortName: "2 Line",
                tripHeadsign: "Redmond Technology",
                scheduledArrivalTimeMs: secondFuture,
                predictedArrivalTimeMs: nil,
                status: "Scheduled"
            ),
            Arrival(
                routeShortName: "1 Line",
                tripHeadsign: "Federal Way Downtown",
                scheduledArrivalTimeMs: firstFuture,
                predictedArrivalTimeMs: nil,
                status: "Scheduled"
            ),
        ]

        let sanitizedArrivals = TransitAPI.sanitizedArrivals(arrivals, method: .line2, now: now)

        XCTAssertEqual(sanitizedArrivals.map(\.tripHeadsign), ["Lynnwood City Center", "Redmond Technology"])
        XCTAssertEqual(sanitizedArrivals.map(\.effectiveArrivalTimeMs), [firstFuture, secondFuture])
    }

    func testTransitMethodClosedForNight() throws {
        let calendar = Calendar.current
        
        // Helper to construct a specific date
        let makeDate = { (hour: Int, minute: Int) -> Date in
            calendar.date(bySettingHour: hour, minute: minute, second: 0, of: Date())!
        }
        
        // Test Line 1 closed status: closed 1:00 AM to 4:45 AM
        XCTAssertFalse(TransitMethod.line1.isCurrentlyClosedForNight(at: makeDate(12, 00))) // Noon (open)
        XCTAssertFalse(TransitMethod.line1.isCurrentlyClosedForNight(at: makeDate(0, 30)))  // 12:30 AM (open)
        XCTAssertTrue(TransitMethod.line1.isCurrentlyClosedForNight(at: makeDate(1, 00)))   // 1:00 AM (closed)
        XCTAssertTrue(TransitMethod.line1.isCurrentlyClosedForNight(at: makeDate(3, 00)))   // 3:00 AM (closed)
        XCTAssertTrue(TransitMethod.line1.isCurrentlyClosedForNight(at: makeDate(4, 44)))   // 4:44 AM (closed)
        XCTAssertFalse(TransitMethod.line1.isCurrentlyClosedForNight(at: makeDate(4, 45)))  // 4:45 AM (open)
        XCTAssertFalse(TransitMethod.line1.isCurrentlyClosedForNight(at: makeDate(5, 00)))  // 5:00 AM (open)
        
        // Test Line 2 closed status: closed 9:30 PM to 5:30 AM
        XCTAssertFalse(TransitMethod.line2.isCurrentlyClosedForNight(at: makeDate(12, 00))) // Noon (open)
        XCTAssertFalse(TransitMethod.line2.isCurrentlyClosedForNight(at: makeDate(21, 29))) // 9:29 PM (open)
        XCTAssertTrue(TransitMethod.line2.isCurrentlyClosedForNight(at: makeDate(21, 30)))  // 9:30 PM (closed)
        XCTAssertTrue(TransitMethod.line2.isCurrentlyClosedForNight(at: makeDate(0, 00)))   // Midnight (closed)
        XCTAssertTrue(TransitMethod.line2.isCurrentlyClosedForNight(at: makeDate(5, 29)))   // 5:29 AM (closed)
        XCTAssertFalse(TransitMethod.line2.isCurrentlyClosedForNight(at: makeDate(5, 30)))  // 5:30 AM (open)
    }

    func testQuickStartShowsNearestStationWhenLocationAuthorized() throws {
        let bellevueLocation = CLLocation(latitude: 47.6152, longitude: -122.1920)
        let stations = TransitStation.quickStartStationPairs(
            isLocationAuthorized: true,
            userLocation: bellevueLocation
        )

        XCTAssertEqual(stations.map(\.name), ["Bellevue Downtown"])
        XCTAssertEqual(stations.first?.directionSummaryText, "Toward Lynnwood / Toward Downtown Redmond")
    }

    func testQuickStartDefaultsToMajorHubsWhenLocationDisabled() throws {
        let bellevueLocation = CLLocation(latitude: 47.6152, longitude: -122.1920)
        let stations = TransitStation.quickStartStationPairs(
            isLocationAuthorized: false,
            userLocation: bellevueLocation
        )

        XCTAssertEqual(
            stations.map(\.name),
            [
                "Westlake Station",
                "University of Washington Station",
                "SeaTac/Airport Station",
                "Bellevue Downtown",
            ]
        )
        XCTAssertFalse(stations.contains { $0.name == "Roosevelt Station" })
    }

    func testShowcaseStationPairsCoverBothLines() throws {
        let showcase = TransitStation.showcaseStationPairs

        XCTAssertEqual(showcase.count, 6)
        XCTAssertTrue(showcase.contains { $0.isOnLine1 && !$0.isOnLine2 })
        XCTAssertTrue(showcase.contains { $0.isOnLine2 && !$0.isOnLine1 })
    }
}

private final class MockURLProtocol: URLProtocol {
    static var requestHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let requestHandler = Self.requestHandler else {
            client?.urlProtocol(self, didFailWithError: TransitAPI.TransitAPIError.invalidResponse)
            return
        }

        do {
            let (response, data) = try requestHandler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

//
//  SoundlyTests.swift
//  SoundlyTests
//
//  Created by Marcus Curry on 3/18/26.
//

import XCTest
@testable import Soundly
import CoreLocation
import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor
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

        XCTAssertEqual(immediateArrival.relativeMinutesText, "Arriving")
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

    func testLine2IncludesSharedLine1CorridorStopsAndPlansRoutes() throws {
        let sharedNames = [
            "Lynnwood City Center",
            "Mountlake Terrace",
            "Shoreline North/185th",
            "Shoreline South/148th",
            "Northgate Station",
            "Roosevelt Station",
            "U District Station",
            "University of Washington Station",
            "Capitol Hill Station",
            "Westlake Station",
            "Symphony Station",
            "Pioneer Square Station",
            "International District/Chinatown Station",
        ]

        let line2Names = TransitStation.line2StationPairs.map(\.name)
        for name in sharedNames {
            XCTAssertTrue(line2Names.contains(name), "Expected 2 Line stations to contain shared station \(name)")
            let pair = try XCTUnwrap(TransitStation.stationPair(id: name))
            XCTAssertTrue(pair.isOnLine1 && pair.isOnLine2)
        }

        // Deduplicated allStationPairs
        let allIDs = TransitStation.allStationPairs.map(\.id)
        XCTAssertEqual(allIDs.count, Set(allIDs).count)

        // SavedRoutePlan works on 2 Line between a shared Seattle stop and an Eastside stop
        let crosslakeRoute = SavedRoute(
            transitMethod: .line2,
            originStationID: "Westlake Station",
            destinationStationID: "Bellevue Downtown"
        )
        let crosslakePlan = try XCTUnwrap(crosslakeRoute.plan)
        XCTAssertEqual(crosslakePlan.direction, .secondary)
        XCTAssertEqual(crosslakePlan.originStopID, "40_1108")
        XCTAssertEqual(crosslakePlan.rideMinutes, 23)

        // SavedRoutePlan works on 2 Line between two shared stops
        let sharedSegmentRoute = SavedRoute(
            transitMethod: .line2,
            originStationID: "Capitol Hill Station",
            destinationStationID: "Roosevelt Station"
        )
        let sharedPlan = try XCTUnwrap(sharedSegmentRoute.plan)
        XCTAssertEqual(sharedPlan.direction, .primary)
        XCTAssertEqual(sharedPlan.originStopID, "40_99603")
        XCTAssertEqual(sharedPlan.rideMinutes, 8)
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
        XCTAssertEqual(plan.rideMinutes, 8)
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
        XCTAssertEqual(plan.rideMinutes, 8)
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
        XCTAssertEqual(queryItems["minutesBefore"], "2")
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

    func testTransitMethodClosedForNightUsesSeattleTimezone() throws {
        var seattleCalendar = Calendar(identifier: .gregorian)
        seattleCalendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))

        let makeSeattleDate = { (hour: Int, minute: Int) -> Date in
            var comps = DateComponents()
            comps.year = 2026
            comps.month = 11
            comps.day = 27
            comps.hour = hour
            comps.minute = minute
            comps.second = 0
            return seattleCalendar.date(from: comps)!
        }

        // Line 1 closed 1:00 AM to 4:45 AM PT
        XCTAssertFalse(TransitMethod.line1.isCurrentlyClosedForNight(at: makeSeattleDate(12, 00)))
        XCTAssertFalse(TransitMethod.line1.isCurrentlyClosedForNight(at: makeSeattleDate(0, 30)))
        XCTAssertTrue(TransitMethod.line1.isCurrentlyClosedForNight(at: makeSeattleDate(1, 00)))
        XCTAssertTrue(TransitMethod.line1.isCurrentlyClosedForNight(at: makeSeattleDate(3, 00)))
        XCTAssertTrue(TransitMethod.line1.isCurrentlyClosedForNight(at: makeSeattleDate(4, 44)))
        XCTAssertFalse(TransitMethod.line1.isCurrentlyClosedForNight(at: makeSeattleDate(4, 45)))
        XCTAssertFalse(TransitMethod.line1.isCurrentlyClosedForNight(at: makeSeattleDate(5, 00)))

        // Line 2 closed 1:00 AM to 5:00 AM PT (full late-evening Link service)
        XCTAssertFalse(TransitMethod.line2.isCurrentlyClosedForNight(at: makeSeattleDate(12, 00)))
        XCTAssertFalse(TransitMethod.line2.isCurrentlyClosedForNight(at: makeSeattleDate(22, 30)))
        XCTAssertFalse(TransitMethod.line2.isCurrentlyClosedForNight(at: makeSeattleDate(0, 30)))
        XCTAssertTrue(TransitMethod.line2.isCurrentlyClosedForNight(at: makeSeattleDate(1, 00)))
        XCTAssertTrue(TransitMethod.line2.isCurrentlyClosedForNight(at: makeSeattleDate(4, 59)))
        XCTAssertFalse(TransitMethod.line2.isCurrentlyClosedForNight(at: makeSeattleDate(5, 00)))

        // Cross-timezone check: 3:30 AM Central Time is 1:30 AM in Seattle -> Line 2 must be CLOSED;
        // 9:45 PM Central Time is 7:45 PM in Seattle -> Line 2 must be OPEN.
        var centralCalendar = Calendar(identifier: .gregorian)
        centralCalendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Chicago"))
        let central330AM = try XCTUnwrap(centralCalendar.date(from: DateComponents(year: 2026, month: 11, day: 27, hour: 3, minute: 30)))
        XCTAssertTrue(TransitMethod.line2.isCurrentlyClosedForNight(at: central330AM))
        let central945PM = try XCTUnwrap(centralCalendar.date(from: DateComponents(year: 2026, month: 11, day: 27, hour: 21, minute: 45)))
        XCTAssertFalse(TransitMethod.line2.isCurrentlyClosedForNight(at: central945PM))
    }

    func testLiveActivityStageFloorReleasesWhenPhoneLockedOrTrainArrived() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let state = TransitActivityAttributes.ContentState(
            trackingStartDate: now.addingTimeInterval(-120),
            arrivalDate: now.addingTimeInterval(65),
            status: "On time",
            realtimeApproachText: "In transit to Pioneer Square",
            realtimeUpdatedAt: now,
            milestones: [],
            minimumRemainingSeconds: 67
        )

        // Fresh foreground poll (<= 25s) enforces the 67s floor.
        XCTAssertEqual(state.effectiveMinimumRemainingSeconds(at: now.addingTimeInterval(10)), 67)
        // Once locked (> 25s without foreground refresh), floor releases so Lock Screen never freezes at 1:07.
        XCTAssertEqual(state.effectiveMinimumRemainingSeconds(at: now.addingTimeInterval(35)), 0)
        // Past arrival time, floor is always 0.
        XCTAssertEqual(state.effectiveMinimumRemainingSeconds(at: now.addingTimeInterval(70)), 0)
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

    // MARK: - Auth & Cloud Profile Sync Tests

    func testAuthInputValidatorNormalizesAndValidatesEmail() throws {
        XCTAssertEqual(AuthInputValidator.normalizeEmail("  Marcus.Curry@Example.COM \n"), "marcus.curry@example.com")
        XCTAssertNil(AuthInputValidator.validateEmail("rider@soundly.app"))
        XCTAssertNotNil(AuthInputValidator.validateEmail(""))
        XCTAssertNotNil(AuthInputValidator.validateEmail("not-an-email"))
        XCTAssertNotNil(AuthInputValidator.validateEmail("missing-tld@domain"))
    }

    func testAuthInputValidatorEnforcesPasswordRules() throws {
        XCTAssertNotNil(AuthInputValidator.validatePasswordForSignIn(""))
        XCTAssertNil(AuthInputValidator.validatePasswordForSignIn("secret12"))

        XCTAssertNotNil(AuthInputValidator.validatePasswordForSignUp("short", confirmPassword: "short"))
        XCTAssertNotNil(AuthInputValidator.validatePasswordForSignUp("        ", confirmPassword: "        "))
        XCTAssertNotNil(AuthInputValidator.validatePasswordForSignUp("validpass123", confirmPassword: "mismatch123"))
        XCTAssertNil(AuthInputValidator.validatePasswordForSignUp("validpass123", confirmPassword: "validpass123"))
    }

    func testAuthUserInitialsUsesDisplayNameOrEmail() throws {
        let namedUser = AuthUser(
            uid: "uid-1",
            email: "marcus@example.com",
            displayName: "Marcus Curry",
            isEmailVerified: true,
            providerIDs: [AuthProviderKind.google.rawValue]
        )
        let emailOnlyUser = AuthUser(
            uid: "uid-2",
            email: "rider.seattle@example.com",
            displayName: "",
            isEmailVerified: false,
            providerIDs: [AuthProviderKind.password.rawValue]
        )
        let applePrivateUser = AuthUser(
            uid: "uid-3",
            email: "",
            displayName: "",
            isEmailVerified: true,
            providerIDs: [AuthProviderKind.apple.rawValue]
        )

        XCTAssertEqual(namedUser.initials, "MC")
        XCTAssertTrue(namedUser.usesGoogleAuth)
        XCTAssertFalse(namedUser.usesPasswordAuth)
        XCTAssertEqual(namedUser.providerSummary, "Google")

        XCTAssertEqual(emailOnlyUser.initials, "RS")
        XCTAssertTrue(emailOnlyUser.usesPasswordAuth)

        XCTAssertEqual(applePrivateUser.initials, "SR")
        XCTAssertTrue(applePrivateUser.usesAppleAuth)
        XCTAssertEqual(applePrivateUser.providerSummary, "Apple")
    }

    func testAuthNonceGeneratorProducesRandomAndHashedValues() throws {
        let nonceA = AuthNonceGenerator.randomNonceString(length: 32)
        let nonceB = AuthNonceGenerator.randomNonceString(length: 32)

        XCTAssertEqual(nonceA.count, 32)
        XCTAssertNotEqual(nonceA, nonceB)
        XCTAssertEqual(
            AuthNonceGenerator.sha256("abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
    }

    @MainActor
    func testUserPreferencesSnapshotRoundTripsAndClampsInvalidValues() throws {
        let suiteName = "SoundlyTests.UserPreferences.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set("Roosevelt Station", forKey: SharedStore.selectedStationIDKey)
        defaults.set("40_990003", forKey: SharedStore.selectedStopIDKey)
        defaults.set("Roosevelt Station", forKey: SharedStore.selectedStopNameKey)
        defaults.set("40_990004", forKey: SharedStore.selectedNorthboundStopIDKey)
        defaults.set("40_990003", forKey: SharedStore.selectedSouthboundStopIDKey)
        defaults.set("Invalid Method", forKey: SharedStore.selectedTransitMethodKey)
        defaults.set("Neon", forKey: SharedStore.appThemeKey)
        defaults.set("furlongs", forKey: SharedStore.distanceUnitKey)
        defaults.set(99, forKey: SharedStore.departureAlertLeadMinutesKey)
        defaults.set(false, forKey: SharedStore.hapticsEnabledKey)
        defaults.set(999, forKey: SharedStore.autoRefreshIntervalKey)
        defaults.set(-5, forKey: SharedStore.liveActivityDismissDelayKey)
        defaults.set("not-json", forKey: SharedStore.savedRoutesKey)

        let snapshot = UserPreferencesSnapshot.from(defaults: defaults)
        XCTAssertEqual(snapshot.selectedStationID, "Roosevelt Station")
        XCTAssertEqual(snapshot.selectedTransitMethod, TransitMethod.line1.rawValue)
        XCTAssertEqual(snapshot.appTheme, AppTheme.system.rawValue)
        XCTAssertEqual(snapshot.distanceUnit, "miles")
        XCTAssertEqual(snapshot.departureAlertLeadMinutes, SharedStore.defaultDepartureLeadMinutes)
        XCTAssertEqual(snapshot.autoRefreshInterval, 30)
        XCTAssertEqual(snapshot.liveActivityDismissDelay, 120)
        XCTAssertEqual(snapshot.savedRoutesJson, "[]")

        let targetSuite = "SoundlyTests.TargetPreferences.\(UUID().uuidString)"
        let targetDefaults = try XCTUnwrap(UserDefaults(suiteName: targetSuite))
        defer { targetDefaults.removePersistentDomain(forName: targetSuite) }

        targetDefaults.set(true, forKey: SharedStore.hapticsEnabledKey)
        snapshot.apply(to: targetDefaults)
        XCTAssertEqual(targetDefaults.string(forKey: SharedStore.selectedStationIDKey), "Roosevelt Station")
        // Tier 3 device-only settings remain untouched by remote preference snapshots
        XCTAssertTrue(targetDefaults.bool(forKey: SharedStore.hapticsEnabledKey))

        SharedStore.resetUserSessionData(in: targetDefaults)
        XCTAssertNil(targetDefaults.string(forKey: SharedStore.selectedStationIDKey))
    }

    func testAvatarImageHelperCropsAndCompressesToBoundedSquareBase64() throws {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 400))
        let rawPNG = renderer.pngData { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
        }

        let base64 = try XCTUnwrap(AvatarImageHelper.makeCompressedBase64(from: rawPNG))
        XCTAssertFalse(base64.isEmpty)
        XCTAssertLessThanOrEqual(base64.count, AvatarImageHelper.maxBase64Length)

        let decoded = try XCTUnwrap(AvatarImageHelper.decodeImage(from: base64))
        XCTAssertEqual(decoded.size.width, AvatarImageHelper.targetDimension)
        XCTAssertEqual(decoded.size.height, AvatarImageHelper.targetDimension)
    }

    // MARK: - Free vs. Soundly Pro Entitlement Rules Tests

    func testProAccessRulesEnforcesTwoSavedRoutesOnFreeAndPreservesLockedRoutes() throws {
        let routes = (1...4).map { index in
            SavedRoute(
                id: "route-\(index)",
                name: "Commute \(index)",
                symbol: .emoji("🚆"),
                transitMethod: .line1,
                originStationID: "Roosevelt Station",
                destinationStationID: "Westlake Station"
            )
        }

        XCTAssertTrue(ProAccessRules.canAddSavedRoute(currentCount: 0, isPro: false))
        XCTAssertTrue(ProAccessRules.canAddSavedRoute(currentCount: 1, isPro: false))
        XCTAssertFalse(ProAccessRules.canAddSavedRoute(currentCount: 2, isPro: false))
        XCTAssertTrue(ProAccessRules.canAddSavedRoute(currentCount: 9, isPro: true))
        XCTAssertFalse(ProAccessRules.canAddSavedRoute(currentCount: 10, isPro: true))

        let freePartition = ProAccessRules.partitionedRoutes(routes, isPro: false)
        XCTAssertEqual(freePartition.active.map(\.id), ["route-1", "route-2"])
        XCTAssertEqual(freePartition.locked.map(\.id), ["route-3", "route-4"])
        // Custom names stay preserved on Free
        XCTAssertEqual(freePartition.active.first?.title, "Commute 1")

        let proPartition = ProAccessRules.partitionedRoutes(routes, isPro: true)
        XCTAssertEqual(proPartition.active.count, 4)
        XCTAssertTrue(proPartition.locked.isEmpty)

        let twelveRoutes = (1...12).map { index in
            SavedRoute(
                id: "pro-\(index)",
                name: "Route \(index)",
                transitMethod: .line1,
                originStationID: "Roosevelt Station",
                destinationStationID: "Westlake Station"
            )
        }
        let cappedProPartition = ProAccessRules.partitionedRoutes(twelveRoutes, isPro: true)
        XCTAssertEqual(cappedProPartition.active.count, 10)
        XCTAssertTrue(cappedProPartition.locked.isEmpty)

        let swapped = routes[0].reversedDirection()
        XCTAssertEqual(swapped.id, routes[0].id)
        XCTAssertEqual(swapped.name, routes[0].name)
        XCTAssertEqual(swapped.originStationID, "Westlake Station")
        XCTAssertEqual(swapped.destinationStationID, "Roosevelt Station")
    }

    func testProAccessRulesClampsSymbolsRefreshAndThemeOnFree() throws {
        let customEmoji = SavedRouteSymbol.emoji("✈️")
        XCTAssertEqual(ProAccessRules.effectiveRouteSymbol(customEmoji, isPro: false), .default)
        XCTAssertEqual(ProAccessRules.effectiveRouteSymbol(customEmoji, isPro: true), customEmoji)

        XCTAssertEqual(ProAccessRules.effectiveAutoRefreshInterval(5, isPro: false), 30)
        XCTAssertEqual(ProAccessRules.effectiveAutoRefreshInterval(10, isPro: false), 30)
        XCTAssertEqual(ProAccessRules.effectiveAutoRefreshInterval(60, isPro: false), 60)
        XCTAssertEqual(ProAccessRules.effectiveAutoRefreshInterval(0, isPro: false), 0)
        XCTAssertEqual(ProAccessRules.effectiveAutoRefreshInterval(5, isPro: true), 5)
        XCTAssertEqual(ProAccessRules.effectiveAutoRefreshInterval(10, isPro: true), 10)

        XCTAssertEqual(ProAccessRules.effectiveAppTheme(AppTheme.dark.rawValue, isPro: false), .system)
        XCTAssertEqual(ProAccessRules.effectiveAppTheme(AppTheme.light.rawValue, isPro: false), .system)
        XCTAssertEqual(ProAccessRules.effectiveAppTheme(AppTheme.dark.rawValue, isPro: true), .dark)
    }

    func testProAccessRulesReadsSharedStoreAndDebugOverrides() throws {
        let suiteName = "SoundlyTests.ProAccess.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertFalse(ProAccessRules.isProEnabled(in: defaults))

        defaults.set(true, forKey: SharedStore.isProUnlockedKey)
        XCTAssertTrue(ProAccessRules.isProEnabled(in: defaults))

        defaults.set(DebugProOverride.forceFree.rawValue, forKey: SharedStore.debugProOverrideKey)
        XCTAssertFalse(ProAccessRules.isProEnabled(in: defaults))

        defaults.set(false, forKey: SharedStore.isProUnlockedKey)
        defaults.set(DebugProOverride.forcePro.rawValue, forKey: SharedStore.debugProOverrideKey)
        XCTAssertTrue(ProAccessRules.isProEnabled(in: defaults))

        // Public beta unlock helper activates only when the build flag is on and not under XCTest
        XCTAssertTrue(ProAccessRules.isPublicBetaProActive(flagEnabled: true, isRunningTests: false))
        XCTAssertFalse(ProAccessRules.isPublicBetaProActive(flagEnabled: true, isRunningTests: true))
        XCTAssertFalse(ProAccessRules.isPublicBetaProActive(flagEnabled: false, isRunningTests: false))
        XCTAssertFalse(ProAccessRules.isPublicBetaProActive)
    }

    func testProAppAccountTokenIsDeterministicUUIDAndDeepLinkMatches() throws {
        let tokenA = try XCTUnwrap(ProAccessRules.appAccountToken(forFirebaseUID: "firebase-user-123"))
        let tokenB = try XCTUnwrap(ProAccessRules.appAccountToken(forFirebaseUID: "firebase-user-123"))
        let tokenOther = try XCTUnwrap(ProAccessRules.appAccountToken(forFirebaseUID: "firebase-user-999"))

        XCTAssertEqual(tokenA, tokenB)
        XCTAssertNotEqual(tokenA, tokenOther)
        XCTAssertNil(ProAccessRules.appAccountToken(forFirebaseUID: "   "))

        XCTAssertTrue(ProDeepLink.isPaywallURL(ProDeepLink.paywallURL))
        XCTAssertFalse(ProDeepLink.isPaywallURL(URL(string: "https://www.rozar.net/soundly")!))
        XCTAssertFalse(ProDeepLink.isPaywallURL(URL(string: "https://rozar.net/soundly/privacy")!))
    }

    func testProPricingMetadataAndFreeTrialPaywallCopy() throws {
        XCTAssertEqual(SoundlyProProductID.monthly.displayTitle, "Explorer")
        XCTAssertEqual(SoundlyProProductID.annual.displayTitle, "Commuter")
        XCTAssertEqual(SoundlyProProductID.lifetime.displayTitle, "Emerald")
        XCTAssertEqual(ProPlanKind.free.displayName, "Soundly Umbrella (Free)")
        XCTAssertEqual(ProPlanKind.monthly.displayName, "Soundly Pro: Explorer")
        XCTAssertEqual(ProPlanKind.annual.displayName, "Soundly Pro: Commuter")
        XCTAssertEqual(ProPlanKind.lifetime.displayName, "Soundly Pro: Emerald")

        XCTAssertEqual(SoundlyProProductID.monthly.fallbackPriceText, "$0.99")
        XCTAssertEqual(SoundlyProProductID.annual.fallbackPriceText, "$9.99")
        XCTAssertEqual(SoundlyProProductID.lifetime.fallbackPriceText, "$39.99")
        XCTAssertEqual(SoundlyProProductID.annual.badgeText, "BEST VALUE · 2 MONTHS FREE")

        XCTAssertEqual(ProAccessRules.hyphenatedTrialTitle(value: 1, unit: .month), "1-Month")
        XCTAssertEqual(ProAccessRules.proseTrialPhrase(value: 1, unit: .month), "1 month")
        XCTAssertEqual(ProAccessRules.proseTrialPhrase(value: 3, unit: .month), "3 months")

        XCTAssertEqual(
            ProAccessRules.primaryPurchaseButtonTitle(
                productID: .annual,
                priceText: "$9.99",
                isCurrentPlan: false,
                eligibleTrialTitle: "1-Month"
            ),
            "Start 1-Month Free Trial"
        )
        XCTAssertEqual(
            ProAccessRules.trialDisclosureText(
                productID: .annual,
                priceText: "$9.99",
                isCurrentPlan: false,
                eligibleTrialProse: "1 month"
            ),
            "1 month free, then $9.99 / year · Cancel anytime"
        )
        XCTAssertEqual(
            ProAccessRules.primaryPurchaseButtonTitle(
                productID: .monthly,
                priceText: "$0.99",
                isCurrentPlan: false,
                eligibleTrialTitle: nil
            ),
            "Continue · $0.99 / month"
        )
        XCTAssertNil(
            ProAccessRules.trialDisclosureText(
                productID: .annual,
                priceText: "$9.99",
                isCurrentPlan: true,
                eligibleTrialProse: "1 month"
            )
        )
    }

    @MainActor
    func testDebugTierToggleAndLaunchArgumentsFlipBetweenFreeAndPro() throws {
        let suiteName = "SoundlyTests.DebugToggle.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let forcedProManager = SubscriptionManager(
            defaults: defaults,
            launchArguments: ["-SoundlyDebugMode", "-SoundlyForcePro"],
            startStoreKitListeners: false
        )
        XCTAssertTrue(forcedProManager.isPro)
        XCTAssertTrue(forcedProManager.showDebugTierPill)

        forcedProManager.toggleDebugProTier()
        XCTAssertFalse(forcedProManager.isPro)
        XCTAssertFalse(ProAccessRules.isProEnabled(in: defaults))

        forcedProManager.toggleDebugProTier()
        XCTAssertTrue(forcedProManager.isPro)
        XCTAssertTrue(ProAccessRules.isProEnabled(in: defaults))

        let forcedFreeManager = SubscriptionManager(
            defaults: defaults,
            launchArguments: ["-SoundlyForceFree"],
            startStoreKitListeners: false
        )
        XCTAssertFalse(forcedFreeManager.isPro)
        XCTAssertFalse(forcedFreeManager.showDebugTierPill)
    }

    func testSavedRouteStateSignatureAndEstimateFreshnessOnSwap() throws {
        let route = SavedRoute(
            id: "commute-1",
            name: "Morning Commute",
            transitMethod: .line1,
            originStationID: "Roosevelt Station",
            destinationStationID: "Westlake Station"
        )
        let plan = try XCTUnwrap(route.plan)

        let nowMs = Int64(Date.now.addingTimeInterval(6 * 60).timeIntervalSince1970 * 1_000)
        let arrival = Arrival(
            routeShortName: "1 Line",
            tripHeadsign: "Federal Way Downtown",
            scheduledArrivalTimeMs: nowMs,
            predictedArrivalTimeMs: nowMs,
            status: "On time"
        )

        let estimate = plan.estimate(using: arrival, upcomingArrivals: [arrival])
        XCTAssertTrue(estimate.matches(route))

        let swapped = route.reversedDirection()
        XCTAssertNotEqual(route.stateSignature, swapped.stateSignature)
        XCTAssertFalse(estimate.matches(swapped))

        var editedLine = route
        editedLine.transitMethod = .line2
        XCTAssertNotEqual(route.stateSignature, editedLine.stateSignature)
        XCTAssertFalse(estimate.matches(editedLine))
    }

    func testArrivalStableWatchKeySurvivesPredictionShifts() {
        let schedMs: Int64 = 1_780_000_000_000
        let initial = Arrival(
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            vehicleID: "40_123",
            scheduledArrivalTimeMs: schedMs,
            predictedArrivalTimeMs: schedMs + 30_000,
            status: "1m late",
            tripStatus: TripStatus(activeTripID: "40_trip_987")
        )
        let shifted = Arrival(
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            vehicleID: "40_123",
            scheduledArrivalTimeMs: schedMs,
            predictedArrivalTimeMs: schedMs + 150_000,
            status: "3m late",
            tripStatus: TripStatus(activeTripID: "40_trip_987")
        )

        XCTAssertNotEqual(initial.id, shifted.id)
        XCTAssertEqual(initial.stableWatchKey, shifted.stableWatchKey)

        // Fallback without activeTripID also stays stable across prediction shifts
        let vehicleInitial = Arrival(
            routeShortName: "2 Line",
            tripHeadsign: "Downtown Redmond",
            vehicleID: "40_555",
            scheduledArrivalTimeMs: schedMs,
            predictedArrivalTimeMs: schedMs,
            status: "On time"
        )
        let vehicleShifted = Arrival(
            routeShortName: "2 Line",
            tripHeadsign: "Downtown Redmond",
            vehicleID: "40_555",
            scheduledArrivalTimeMs: schedMs,
            predictedArrivalTimeMs: schedMs - 60_000,
            status: "1m early"
        )
        XCTAssertEqual(vehicleInitial.stableWatchKey, vehicleShifted.stableWatchKey)
    }

    @MainActor
    func testTripWatchStoreEnforcesExclusivitySwapInvalidationAndPredictionSync() throws {
        let store = TripWatchStore(performSystemSideEffects: false)

        let routeA = SavedRoute(
            id: "route-a",
            name: "To Downtown",
            transitMethod: .line1,
            originStationID: "Roosevelt Station",
            destinationStationID: "Westlake Station"
        )
        let routeB = SavedRoute(
            id: "route-b",
            name: "To Bellevue",
            transitMethod: .line2,
            originStationID: "Westlake Station",
            destinationStationID: "Bellevue Downtown"
        )

        let baseDate = Date.now.addingTimeInterval(8 * 60)
        let baseMs = Int64(baseDate.timeIntervalSince1970 * 1_000)

        let trainA = Arrival(
            routeShortName: "1 Line",
            tripHeadsign: "Federal Way Downtown",
            scheduledArrivalTimeMs: baseMs,
            predictedArrivalTimeMs: baseMs,
            status: "On time",
            tripStatus: TripStatus(activeTripID: "trip-a-1")
        )
        let trainB = Arrival(
            routeShortName: "2 Line",
            tripHeadsign: "Downtown Redmond",
            scheduledArrivalTimeMs: baseMs + 120_000,
            predictedArrivalTimeMs: baseMs + 120_000,
            status: "On time",
            tripStatus: TripStatus(activeTripID: "trip-b-1")
        )

        // 1. Watch train on Route A
        store.toggleSavedRouteWatch(arrival: trainA, route: routeA, rideMinutes: 11, isPro: true)
        XCTAssertTrue(store.isWatchingSavedRouteArrival(trainA, route: routeA))
        XCTAssertFalse(store.isWatchingSavedRouteArrival(trainA, route: routeA.reversedDirection()))

        // 2. Watching Route B replaces Route A globally (single active watch rule)
        store.toggleSavedRouteWatch(arrival: trainB, route: routeB, rideMinutes: 23, isPro: true)
        XCTAssertFalse(store.isWatchingSavedRouteArrival(trainA, route: routeA))
        XCTAssertTrue(store.isWatchingSavedRouteArrival(trainB, route: routeB))

        // 3. Real-time prediction shift >= 30s updates arrivalDate while preserving watched highlight
        let delayedMs = baseMs + 120_000 + 90_000
        let delayedTrainB = Arrival(
            routeShortName: "2 Line",
            tripHeadsign: "Downtown Redmond",
            scheduledArrivalTimeMs: baseMs + 120_000,
            predictedArrivalTimeMs: delayedMs,
            status: "Delayed",
            tripStatus: TripStatus(activeTripID: "trip-b-1")
        )
        let planB = try XCTUnwrap(routeB.plan)
        let updatedEstimateB = planB.estimate(using: delayedTrainB, upcomingArrivals: [delayedTrainB])
        store.reconcile(
            activeRoutes: [routeA, routeB],
            estimates: [routeB.id: updatedEstimateB],
            isPro: true,
            now: .now
        )
        XCTAssertTrue(store.isWatchingSavedRouteArrival(delayedTrainB, route: routeB))
        XCTAssertEqual(
            try XCTUnwrap(store.activeWatch?.arrivalDate).timeIntervalSince1970,
            delayedTrainB.effectiveArrivalDate.timeIntervalSince1970,
            accuracy: 0.5
        )

        // 4. Swapping Route B direction invalidates the watch immediately on reconcile
        let swappedRouteB = routeB.reversedDirection()
        store.reconcile(
            activeRoutes: [routeA, swappedRouteB],
            estimates: [routeB.id: updatedEstimateB],
            isPro: true,
            now: .now
        )
        XCTAssertNil(store.activeWatch)

        // 5. Watching on Home and losing Pro access preserves the Home watch (Watch a Train is free)
        store.toggleHomeWatch(arrival: trainA, stationName: "Roosevelt Station", isPro: true)
        XCTAssertTrue(store.isWatchingHomeArrival(trainA, stationName: "Roosevelt Station"))
        store.reconcile(activeRoutes: [routeA], estimates: [:], isPro: false, now: .now)
        XCTAssertTrue(store.isWatchingHomeArrival(trainA, stationName: "Roosevelt Station"))

        // 6. Switching Home line filter from 2 Line -> 1 Line cancels an incompatible Home watch
        store.toggleHomeWatch(arrival: trainB, stationName: "Westlake Station", isPro: true)
        XCTAssertTrue(store.isWatchingHomeArrival(trainB, stationName: "Westlake Station"))
        store.reconcileHome(
            arrivals: [trainA],
            stationName: "Westlake Station",
            selectedMethod: .line1,
            isPro: true,
            now: .now
        )
        XCTAssertNil(store.activeWatch)
    }

    func testEffectiveLiveActivityDismissDelayPreservesImmediateZeroSetting() throws {
        let suiteName = "SoundlyTests.DismissDelay.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Unset defaults to 120s (2 minutes)
        XCTAssertEqual(SharedStore.effectiveLiveActivityDismissDelaySeconds(in: defaults), 120)

        // Explicit 0 ("Immediate") is preserved as 0s rather than falling back to 120s
        defaults.set(0, forKey: SharedStore.liveActivityDismissDelayKey)
        XCTAssertEqual(SharedStore.effectiveLiveActivityDismissDelaySeconds(in: defaults), 0)

        defaults.set(300, forKey: SharedStore.liveActivityDismissDelayKey)
        XCTAssertEqual(SharedStore.effectiveLiveActivityDismissDelaySeconds(in: defaults), 300)
    }

    func testPlannerMidnightRolloverAdvancesNextDayWhenSelectingPastMidnightAtNight() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))

        // Current time: Nov 27 at 11:45 PM
        let lateNightNow = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 27, hour: 23, minute: 45)))
        // Picker hands back 12:15 AM stamped on Nov 27 (23.5h ago)
        let rawPickerSelection = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 27, hour: 0, minute: 15)))

        let normalized = SavedRouteTripPlannerContent.normalizedPlannerTargetDate(
            selected: rawPickerSelection,
            relativeTo: lateNightNow,
            calendar: calendar
        )
        let expectedNextDay = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 0, minute: 15)))
        XCTAssertEqual(normalized, expectedNextDay)

        // Picking 11:30 PM at 11:45 PM (only 15m earlier) stays on the same evening rather than jumping +24h
        let slightlyEarlier = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 27, hour: 23, minute: 30)))
        let normalizedSameEvening = SavedRouteTripPlannerContent.normalizedPlannerTargetDate(
            selected: slightlyEarlier,
            relativeTo: lateNightNow,
            calendar: calendar
        )
        XCTAssertEqual(normalizedSameEvening, slightlyEarlier)
    }

    func testHapticFeedbackRespectsStoredPreferenceAndDefaultsToEnabled() throws {
        let suiteName = "SoundlyTests.Haptics.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertTrue(HapticFeedback.isEnabled(in: defaults))

        defaults.set(false, forKey: SharedStore.hapticsEnabledKey)
        XCTAssertFalse(HapticFeedback.isEnabled(in: defaults))

        defaults.set(true, forKey: SharedStore.hapticsEnabledKey)
        XCTAssertTrue(HapticFeedback.isEnabled(in: defaults))
    }

    func testRecentStationsAndQuickSwitchDeduplicateExcludeCurrentAndReset() throws {
        let suiteName = "SoundlyTests.RecentStations.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        SharedStore.recordRecentStationID("Westlake Station", in: defaults)
        SharedStore.recordRecentStationID("Capitol Hill Station", in: defaults)
        SharedStore.recordRecentStationID("Roosevelt Station", in: defaults)
        // Re-selecting Westlake moves it to the front without duplicating
        SharedStore.recordRecentStationID("Westlake Station", in: defaults)
        // Unknown IDs are ignored
        SharedStore.recordRecentStationID("Nonexistent Stop", in: defaults)

        XCTAssertEqual(
            SharedStore.recentStationIDs(in: defaults),
            ["Westlake Station", "Roosevelt Station", "Capitol Hill Station"]
        )

        let savedRoutes = [
            SavedRoute(
                transitMethod: .line2,
                originStationID: "Westlake Station",
                destinationStationID: "Bellevue Downtown"
            ),
        ]

        let quickSwitch = SharedStore.quickSwitchStations(
            currentStationID: "Westlake Station",
            savedRoutes: savedRoutes,
            in: defaults
        )
        XCTAssertEqual(
            quickSwitch.map(\.id),
            ["Roosevelt Station", "Capitol Hill Station", "Bellevue Downtown"]
        )

        SharedStore.resetUserSessionData(in: defaults)
        XCTAssertTrue(SharedStore.recentStationIDs(in: defaults).isEmpty)
    }

    @MainActor
    func testHomeWatchAssignsDepartureNotificationIDAndBuildsNotificationPlans() throws {
        let store = TripWatchStore(performSystemSideEffects: false)
        let now = Date(timeIntervalSince1970: 1_780_000_000)

        let tenMinMs = Int64(now.addingTimeInterval(10 * 60).timeIntervalSince1970 * 1_000)
        let homeTrain = Arrival(
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            scheduledArrivalTimeMs: tenMinMs,
            predictedArrivalTimeMs: tenMinMs,
            status: "On time",
            tripStatus: TripStatus(activeTripID: "home-trip-1")
        )

        store.toggleHomeWatch(arrival: homeTrain, stationName: "Westlake Station", isPro: true)
        let active = try XCTUnwrap(store.activeWatch)
        XCTAssertNotNil(active.notificationRequestID)
        XCTAssertTrue(active.notificationRequestID?.contains("Westlake Station") == true)

        // >= 5 min away schedules "Leave Soon" at T - 5 min
        let leaveSoonPlan = try XCTUnwrap(
            TripWatchStore.makeDepartureNotificationPlan(
                headerTitle: "1 Line to Lynnwood",
                boardingStationName: "Westlake Station",
                lineLabel: "1 Line",
                arrival: homeTrain,
                now: now
            )
        )
        XCTAssertEqual(
            leaveSoonPlan.fireDate.timeIntervalSince1970,
            homeTrain.effectiveArrivalDate.addingTimeInterval(-5 * 60).timeIntervalSince1970,
            accuracy: 0.5
        )
        XCTAssertTrue(leaveSoonPlan.title.contains("Leave Soon"))
        XCTAssertTrue(leaveSoonPlan.body.contains("in 5 min"))

        // 3 min away schedules "Boarding Soon" at T - 60s
        let threeMinMs = Int64(now.addingTimeInterval(3 * 60).timeIntervalSince1970 * 1_000)
        let imminentTrain = Arrival(
            routeShortName: "2 Line",
            tripHeadsign: "Downtown Redmond",
            scheduledArrivalTimeMs: threeMinMs,
            predictedArrivalTimeMs: threeMinMs,
            status: "On time"
        )
        let boardingSoonPlan = try XCTUnwrap(
            TripWatchStore.makeDepartureNotificationPlan(
                headerTitle: "2 Line to Redmond",
                boardingStationName: "Bellevue Downtown",
                lineLabel: "2 Line",
                arrival: imminentTrain,
                now: now
            )
        )
        XCTAssertEqual(
            boardingSoonPlan.fireDate.timeIntervalSince1970,
            imminentTrain.effectiveArrivalDate.addingTimeInterval(-60).timeIntervalSince1970,
            accuracy: 0.5
        )
        XCTAssertTrue(boardingSoonPlan.title.contains("Boarding Soon"))

        // <= 60s away skips redundant notification
        let boardingNowMs = Int64(now.addingTimeInterval(45).timeIntervalSince1970 * 1_000)
        let boardingNowTrain = Arrival(
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            scheduledArrivalTimeMs: boardingNowMs,
            predictedArrivalTimeMs: boardingNowMs,
            status: "Arriving"
        )
        XCTAssertNil(
            TripWatchStore.makeDepartureNotificationPlan(
                headerTitle: "1 Line to Lynnwood",
                boardingStationName: "Westlake Station",
                lineLabel: "1 Line",
                arrival: boardingNowTrain,
                now: now
            )
        )
    }

    func testNotificationPermissionStatusMapsAuthorizationCases() {
        XCTAssertEqual(NotificationPermissionStatus.from(.authorized), .enabled)
        XCTAssertEqual(NotificationPermissionStatus.from(.ephemeral), .enabled)
        XCTAssertEqual(NotificationPermissionStatus.from(.provisional), .provisional)
        XCTAssertEqual(NotificationPermissionStatus.from(.denied), .denied)
        XCTAssertEqual(NotificationPermissionStatus.from(.notDetermined), .notDetermined)
    }

    func testStationPlatformLayoutsMatchPhysicalConfigurations() throws {
        let sideStations = [
            "Westlake Station",
            "Pioneer Square Station",
            "International District/Chinatown Station",
            "Shoreline North/185th",
            "Shoreline South/148th",
            "SODO Station",
            "Mount Baker Station",
            "Columbia City Station",
            "Tukwila International Boulevard Station",
            "Star Lake Station",
            "Bellevue Downtown",
            "Overlake Village",
        ]
        for id in sideStations {
            let station = try XCTUnwrap(TransitStation.stationPair(id: id))
            XCTAssertEqual(station.platformLayout, .sidePlatforms, "Expected \(id) to use sidePlatforms")
        }

        let islandStations = [
            "Lynnwood City Center",
            "Mountlake Terrace",
            "Northgate Station",
            "Roosevelt Station",
            "University of Washington Station",
            "Capitol Hill Station",
            "Beacon Hill Station",
            "SeaTac/Airport Station",
            "Angle Lake Station",
            "Federal Way Downtown Station",
            "Judkins Park",
            "Mercer Island",
            "Redmond Technology",
            "Downtown Redmond",
        ]
        for id in islandStations {
            let station = try XCTUnwrap(TransitStation.stationPair(id: id))
            XCTAssertEqual(station.platformLayout, .centerIsland, "Expected \(id) to use centerIsland")
        }
    }

    func testSharedStoreDefaultsMaintainsSingletonIdentity() {
        let firstRef = SharedStore.defaults
        let secondRef = SharedStore.defaults
        XCTAssertTrue(firstRef === secondRef)
    }

    @MainActor
    func testProfileSyncBlocksStaleSnapshotsDuringRapidLineSwitches() throws {
        let suiteName = "SoundlyTests.RapidLineSwitch.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(TransitMethod.line1.rawValue, forKey: SharedStore.selectedTransitMethodKey)
        let staleLine1Snapshot = UserPreferencesSnapshot.from(defaults: defaults)

        defaults.set(TransitMethod.line2.rawValue, forKey: SharedStore.selectedTransitMethodKey)
        let intermediateLine2Snapshot = UserPreferencesSnapshot.from(defaults: defaults)

        defaults.set(TransitMethod.allRail.rawValue, forKey: SharedStore.selectedTransitMethodKey)
        let externalSnapshot = UserPreferencesSnapshot.from(defaults: defaults)

        let syncService = UserProfileSyncService()

        // 1. Local pending-write echoes from Firestore (`hasPendingWrites == true`) are always ignored
        XCTAssertFalse(
            syncService.shouldApplyIncomingRemoteSnapshot(
                intermediateLine2Snapshot,
                hasPendingLocalWrites: true
            )
        )

        // 2. When idle with no unsynced local mutations, a genuine remote cross-device update is accepted
        XCTAssertTrue(
            syncService.shouldApplyIncomingRemoteSnapshot(
                externalSnapshot,
                hasPendingLocalWrites: false
            )
        )

        // 3. Rapid user taps (1 Line -> 2 Line -> All) increment localMutationGeneration immediately,
        //    blocking stale server echoes from an earlier tap before the debounce finishes.
        syncService.noteLocalPreferenceMutation()
        syncService.noteLocalPreferenceMutation()
        XCTAssertTrue(syncService.hasUnsyncedLocalMutations)
        XCTAssertFalse(
            syncService.shouldApplyIncomingRemoteSnapshot(
                staleLine1Snapshot,
                hasPendingLocalWrites: false
            )
        )
        XCTAssertFalse(
            syncService.shouldApplyIncomingRemoteSnapshot(
                intermediateLine2Snapshot,
                hasPendingLocalWrites: false
            )
        )

        syncService.stopSync()
        XCTAssertFalse(syncService.hasUnsyncedLocalMutations)
    }

    func testTransitAPIFastFailsCancellationWithoutRetrying() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        var requestCount = 0

        MockURLProtocol.requestHandler = { _ in
            requestCount += 1
            throw URLError(.cancelled)
        }

        let api = TransitAPI(
            session: session,
            configuration: TransitAPI.Configuration(
                proxyBaseURL: "https://example.com/get_arrivals",
                directAPIKey: nil
            )
        )

        do {
            _ = try await api.fetchArrivals(stopID: "40_990003", method: .line1)
            XCTFail("Expected CancellationError to be thrown immediately")
        } catch {
            XCTAssertTrue(TransitAPI.isCancellationError(error))
            XCTAssertEqual(requestCount, 1, "Cancelled requests should not sleep and retry")
        }
    }

    func testSharedStationArrivalsCacheReusesFreshSnapshotAndFiltersExpiredTrains() throws {
        let suiteName = "SoundlyTests.StationCache.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let baseNow = Date(timeIntervalSince1970: 1_785_000_000)
        let pastMs = Int64(baseNow.addingTimeInterval(-30).timeIntervalSince1970 * 1_000)
        let line1Ms = Int64(baseNow.addingTimeInterval(4 * 60).timeIntervalSince1970 * 1_000)
        let line2Ms = Int64(baseNow.addingTimeInterval(7 * 60).timeIntervalSince1970 * 1_000)

        let rawArrivals = [
            Arrival(
                routeShortName: "1 Line",
                tripHeadsign: "Lynnwood City Center",
                scheduledArrivalTimeMs: pastMs,
                predictedArrivalTimeMs: pastMs,
                status: "Departed"
            ),
            Arrival(
                routeShortName: "1 Line",
                tripHeadsign: "Lynnwood City Center",
                scheduledArrivalTimeMs: line1Ms,
                predictedArrivalTimeMs: line1Ms,
                status: "On time"
            ),
            Arrival(
                routeShortName: "2 Line",
                tripHeadsign: "Downtown Redmond",
                scheduledArrivalTimeMs: line2Ms,
                predictedArrivalTimeMs: line2Ms,
                status: "On time"
            ),
        ]

        SharedStore.saveStationArrivalsCache(
            stopIDs: ["40_1108", "40_1121"],
            arrivals: rawArrivals,
            timestamp: baseNow,
            in: defaults
        )

        // Order-independent stopID matching within maxAge (e.g. 25s for Widget reuse)
        let freshHit = try XCTUnwrap(
            SharedStore.loadStationArrivalsCache(
                forStopIDs: ["40_1121", "40_1108"],
                maxAge: 25,
                now: baseNow.addingTimeInterval(10),
                in: defaults
            )
        )
        XCTAssertEqual(freshHit.arrivals.count, 2)
        // Instant in-memory filtering for 1 Line vs 2 Line from the single cached `.allRail` payload
        XCTAssertEqual(
            TransitAPI.sanitizedArrivals(freshHit.arrivals, method: .line1, now: baseNow).count,
            1
        )
        XCTAssertEqual(
            TransitAPI.sanitizedArrivals(freshHit.arrivals, method: .line2, now: baseNow).count,
            1
        )

        // Exceeding maxAge returns nil so Widget falls back to live network fetch
        XCTAssertNil(
            SharedStore.loadStationArrivalsCache(
                forStopIDs: ["40_1121", "40_1108"],
                maxAge: 25,
                now: baseNow.addingTimeInterval(40),
                in: defaults
            )
        )

        // Different station stopIDs never collide
        XCTAssertNil(
            SharedStore.loadStationArrivalsCache(
                forStopIDs: ["40_990003", "40_990004"],
                now: baseNow,
                in: defaults
            )
        )
    }

    func testAvatarImageHelperCachesDecodedUIImageReference() throws {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 128, height: 128))
        let pngData = renderer.pngData { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 128, height: 128))
        }
        let base64 = try XCTUnwrap(AvatarImageHelper.makeCompressedBase64(from: pngData))

        let firstDecode = try XCTUnwrap(AvatarImageHelper.decodeImage(from: base64))
        let secondDecode = try XCTUnwrap(AvatarImageHelper.decodeImage(from: base64))
        XCTAssertTrue(firstDecode === secondDecode)
    }

    func testSavedRouteSchedulePlannerSelectsBestTrainAndThreePriorTrains() throws {
        let baseDate = Date(timeIntervalSince1970: 1_780_000_000)
        let makeTrain = { (offsetMinutes: Int, tripID: String) -> Arrival in
            let ms = Int64(baseDate.addingTimeInterval(Double(offsetMinutes * 60)).timeIntervalSince1970 * 1_000)
            return Arrival(
                tripID: tripID,
                routeShortName: "1 Line",
                tripHeadsign: "Federal Way Downtown",
                scheduledArrivalTimeMs: ms,
                predictedArrivalTimeMs: ms,
                status: "On time"
            )
        }

        // Trains departing origin at +5m, +15m, +25m, +35m, +45m, +55m
        let trains = [
            makeTrain(5, "t-5"),
            makeTrain(15, "t-15"),
            makeTrain(25, "t-25"),
            makeTrain(35, "t-35"),
            makeTrain(45, "t-45"),
            makeTrain(55, "t-55"),
        ]

        // 1. Leave At +40m -> best train is +45m; 3 prior trains before +40m are [+15m, +25m, +35m]
        let leaveAtTarget = baseDate.addingTimeInterval(40 * 60)
        let leaveRes = SavedRouteSchedulePlanner.resolve(
            arrivals: trains,
            planMode: .leaveAt,
            targetTime: leaveAtTarget,
            rideMinutes: 20
        )
        guard case .matched(let leaveBest, let leaveActive, let leavePrior, let leaveLate) = leaveRes.status else {
            return XCTFail("Expected matched Leave At resolution")
        }
        XCTAssertEqual(leaveBest.tripID, "t-45")
        XCTAssertEqual(leaveActive.tripID, "t-45")
        XCTAssertEqual(leavePrior.compactMap(\.tripID), ["t-15", "t-25", "t-35"])
        XCTAssertFalse(leaveLate)

        // Selecting one of the 3 prior trains ("t-35") makes it the active train for Notify
        let leaveOverridden = SavedRouteSchedulePlanner.resolve(
            arrivals: trains,
            planMode: .leaveAt,
            targetTime: leaveAtTarget,
            rideMinutes: 20,
            selectedPriorTrainKey: trains[3].stableWatchKey
        )
        if case .matched(_, let activeOverride, _, _) = leaveOverridden.status {
            XCTAssertEqual(activeOverride.tripID, "t-35")
        } else {
            XCTFail("Expected matched overridden resolution")
        }

        // 2. Arrive By +58m with 20m ride -> must board <= +38m -> best train is +35m (arrives +55m);
        //    3 trains arriving prior to +58m are [+15m, +25m, +35m]
        let arriveByTarget = baseDate.addingTimeInterval(58 * 60)
        let arriveRes = SavedRouteSchedulePlanner.resolve(
            arrivals: trains,
            planMode: .arriveBy,
            targetTime: arriveByTarget,
            rideMinutes: 20
        )
        guard case .matched(let arrBest, let arrActive, let arrPrior, let arrLate) = arriveRes.status else {
            return XCTFail("Expected matched Arrive By resolution")
        }
        XCTAssertEqual(arrBest.tripID, "t-35")
        XCTAssertEqual(arrActive.tripID, "t-35")
        XCTAssertEqual(arrPrior.compactMap(\.tripID), ["t-15", "t-25", "t-35"])
        XCTAssertFalse(arrLate)

        // 3. Collapsed Watch row surfaces a watched 5th-out planned train ("t-45") in slot 3
        let rowTrains = SavedRouteSchedulePlanner.collapsedWatchRowTrains(
            upcomingArrivals: trains,
            watchedTrain: trains[4]
        )
        XCTAssertEqual(rowTrains.compactMap(\.tripID), ["t-5", "t-15", "t-45"])
    }

    @MainActor
    func testPlannedTrainWatchNeverCollidesAcrossSharedVehicleBlocksOrTurnarounds() throws {
        let store = TripWatchStore(performSystemSideEffects: false)
        let route = SavedRoute(
            id: "commute-plan",
            name: "Evening Commute",
            transitMethod: .line1,
            originStationID: "U District Station",
            destinationStationID: "Symphony Station"
        )
        let plan = try XCTUnwrap(route.plan)

        let now = Date.now
        let immediateMs = Int64(now.addingTimeInterval(4 * 60).timeIntervalSince1970 * 1_000)
        let plannedMs = Int64(now.addingTimeInterval(44 * 60).timeIntervalSince1970 * 1_000)

        // Both entries currently report the same `tripStatus.activeTripID` before turnaround
        let immediateTrain = Arrival(
            tripID: "gtfs-run-101",
            routeShortName: "1 Line",
            tripHeadsign: "Federal Way Downtown",
            vehicleID: "40_201",
            scheduledArrivalTimeMs: immediateMs,
            predictedArrivalTimeMs: immediateMs,
            status: "On time",
            tripStatus: TripStatus(activeTripID: "shared-block-trip")
        )
        let plannedScheduledTrain = Arrival(
            tripID: "gtfs-run-205",
            routeShortName: "1 Line",
            tripHeadsign: "Federal Way Downtown",
            vehicleID: nil,
            scheduledArrivalTimeMs: plannedMs,
            predictedArrivalTimeMs: nil,
            status: "Scheduled",
            tripStatus: TripStatus(activeTripID: "shared-block-trip")
        )

        XCTAssertNotEqual(immediateTrain.stableWatchKey, plannedScheduledTrain.stableWatchKey)

        // Watch the 44m planned train
        store.toggleSavedRouteWatch(arrival: plannedScheduledTrain, route: route, rideMinutes: 10, isPro: true)
        XCTAssertFalse(store.isWatchingSavedRouteArrival(immediateTrain, route: route))
        XCTAssertTrue(store.isWatchingSavedRouteArrival(plannedScheduledTrain, route: route))

        // Later refresh: planned train starts its run with live GPS + 60s delay and a new activeTripID
        let plannedLiveTrain = Arrival(
            tripID: "gtfs-run-205",
            routeShortName: "1 Line",
            tripHeadsign: "Federal Way Downtown",
            vehicleID: "40_201",
            scheduledArrivalTimeMs: plannedMs,
            predictedArrivalTimeMs: plannedMs + 60_000,
            status: "1m late",
            tripStatus: TripStatus(activeTripID: "gtfs-run-205")
        )
        let refreshedEstimate = plan.estimate(
            using: immediateTrain,
            upcomingArrivals: [immediateTrain, plannedLiveTrain]
        )
        store.reconcile(
            activeRoutes: [route],
            estimates: [route.id: refreshedEstimate],
            isPro: true,
            now: now
        )

        // Watch stays locked onto the planned 45m train (never hijacked by the 4m train)
        XCTAssertFalse(store.isWatchingSavedRouteArrival(immediateTrain, route: route))
        XCTAssertTrue(store.isWatchingSavedRouteArrival(plannedLiveTrain, route: route))
        XCTAssertEqual(store.watchedSavedRouteArrival(for: route)?.tripID, "gtfs-run-205")
    }

    func testWidgetTrainStyleDefaultsToAeroN700AndPersistsOptions() throws {
        let suiteName = "SoundlyTests.WidgetTrainStyle.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Default is Option 1 (.aeroN700 / "Aero")
        XCTAssertEqual(WidgetTrainStyle.defaultStyle, .aeroN700)
        XCTAssertEqual(WidgetTrainStyle.allCases, [.aeroN700, .chevrons, .linePucks])
        XCTAssertEqual(WidgetTrainStyle.aeroN700.pickerTitle, "Aero")
        XCTAssertEqual(WidgetTrainStyle.chevrons.pickerTitle, "Chevrons")
        XCTAssertEqual(WidgetTrainStyle.linePucks.pickerTitle, "1▲/2▼ Pucks")
        XCTAssertEqual(SharedStore.effectiveWidgetTrainStyle(in: defaults), .aeroN700)

        // Option 2 (.chevrons) & Option 3 (.linePucks) round-trip cleanly
        defaults.set(WidgetTrainStyle.chevrons.rawValue, forKey: SharedStore.widgetTrainStyleKey)
        XCTAssertEqual(SharedStore.effectiveWidgetTrainStyle(in: defaults), .chevrons)

        defaults.set(WidgetTrainStyle.linePucks.rawValue, forKey: SharedStore.widgetTrainStyleKey)
        XCTAssertEqual(SharedStore.effectiveWidgetTrainStyle(in: defaults), .linePucks)

        // Unknown or retired values fall back safely to .aeroN700
        defaults.set("unknownStyle", forKey: SharedStore.widgetTrainStyleKey)
        XCTAssertEqual(SharedStore.effectiveWidgetTrainStyle(in: defaults), .aeroN700)

        // Reset restores default (.aeroN700)
        defaults.set(WidgetTrainStyle.chevrons.rawValue, forKey: SharedStore.widgetTrainStyleKey)
        SharedStore.resetUserSessionData(in: defaults)
        XCTAssertEqual(SharedStore.effectiveWidgetTrainStyle(in: defaults), .aeroN700)
    }

    func testDepartureAlertLeadMinutesPersistenceClampingAndPlanTiming() throws {
        let suiteName = "SoundlyTests.LeadMinutes.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Default when unset is 5 minutes
        XCTAssertEqual(SharedStore.effectiveDepartureAlertLeadMinutes(in: defaults), 5)

        for valid in SharedStore.allowedDepartureLeadMinutes {
            defaults.set(valid, forKey: SharedStore.departureAlertLeadMinutesKey)
            XCTAssertEqual(SharedStore.effectiveDepartureAlertLeadMinutes(in: defaults), valid)
        }

        // Unsupported values fall back safely to 5 minutes
        defaults.set(42, forKey: SharedStore.departureAlertLeadMinutesKey)
        XCTAssertEqual(SharedStore.effectiveDepartureAlertLeadMinutes(in: defaults), 5)

        SharedStore.resetUserSessionData(in: defaults)
        XCTAssertEqual(SharedStore.effectiveDepartureAlertLeadMinutes(in: defaults), 5)

        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let fourteenMinMs = Int64(now.addingTimeInterval(14 * 60).timeIntervalSince1970 * 1_000)
        let train14m = Arrival(
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            scheduledArrivalTimeMs: fourteenMinMs,
            predictedArrivalTimeMs: fourteenMinMs,
            status: "On time"
        )

        // With a 10-minute lead time, a train 14m away fires at T - 10m ("in 10 min.")
        let tenMinPlan = try XCTUnwrap(
            TripWatchStore.makeDepartureNotificationPlan(
                headerTitle: "Morning Commute",
                boardingStationName: "Roosevelt Station",
                lineLabel: "1 Line",
                arrival: train14m,
                leadMinutes: 10,
                now: now
            )
        )
        XCTAssertEqual(
            tenMinPlan.fireDate.timeIntervalSince1970,
            train14m.effectiveArrivalDate.addingTimeInterval(-10 * 60).timeIntervalSince1970,
            accuracy: 0.5
        )
        XCTAssertTrue(tenMinPlan.title.contains("Leave Soon"))
        XCTAssertTrue(tenMinPlan.body.contains("in 10 min."))

        // With a 15-minute lead time, a train 14m away is already inside the lead window -> Boarding Soon at T - 60s
        let insideWindowPlan = try XCTUnwrap(
            TripWatchStore.makeDepartureNotificationPlan(
                headerTitle: "Morning Commute",
                boardingStationName: "Roosevelt Station",
                lineLabel: "1 Line",
                arrival: train14m,
                leadMinutes: 15,
                now: now
            )
        )
        XCTAssertEqual(
            insideWindowPlan.fireDate.timeIntervalSince1970,
            train14m.effectiveArrivalDate.addingTimeInterval(-60).timeIntervalSince1970,
            accuracy: 0.5
        )
        XCTAssertTrue(insideWindowPlan.title.contains("Boarding Soon"))
    }

    func testLocationPermissionStatusMapsCLAuthorizationCases() {
        XCTAssertEqual(LocationPermissionStatus.from(.authorizedWhenInUse), .enabled)
        XCTAssertEqual(LocationPermissionStatus.from(.authorizedAlways), .enabled)
        XCTAssertEqual(LocationPermissionStatus.from(.denied), .denied)
        XCTAssertEqual(LocationPermissionStatus.from(.restricted), .denied)
        XCTAssertEqual(LocationPermissionStatus.from(.notDetermined), .notDetermined)
    }

    // MARK: - Ride Stats & Corridor Calculator Tests

    func testLinkCorridorCalculatorResolvesLine1Line2AndTransferTrips() throws {
        let line1Trip = try XCTUnwrap(
            LinkCorridorCalculator.resolveTrip(
                originStationID: "Roosevelt Station",
                destinationStationID: "Westlake Station",
                preferredMethod: .line1
            )
        )
        XCTAssertEqual(line1Trip.transitMethod, .line1)
        XCTAssertEqual(line1Trip.stopsCount, 4)
        XCTAssertEqual(
            line1Trip.intermediateStationIDs,
            ["U District Station", "University of Washington Station", "Capitol Hill Station"]
        )
        XCTAssertGreaterThan(line1Trip.distanceMeters, 7_000)
        XCTAssertLessThan(line1Trip.distanceMeters, 11_000)

        let line2Trip = try XCTUnwrap(
            LinkCorridorCalculator.resolveTrip(
                originStationID: "Westlake Station",
                destinationStationID: "Bellevue Downtown"
            )
        )
        XCTAssertEqual(line2Trip.transitMethod, .line2)
        XCTAssertEqual(line2Trip.stopsCount, 7)
        XCTAssertGreaterThan(line2Trip.distanceMeters, 12_000)

        let transferTrip = try XCTUnwrap(
            LinkCorridorCalculator.resolveTrip(
                originStationID: "Beacon Hill Station",
                destinationStationID: "Bellevue Downtown"
            )
        )
        XCTAssertEqual(transferTrip.transitMethod, .allRail)
        XCTAssertTrue(transferTrip.intermediateStationIDs.contains("International District/Chinatown Station"))
        XCTAssertEqual(transferTrip.stopsCount, 7)
    }

    func testRideDistanceFormatterConvertsMilesAndKilometers() {
        let tenKilometersInMeters = 10_000.0
        XCTAssertEqual(
            RideDistanceFormatter.formattedWithUnit(meters: tenKilometersInMeters, unit: .kilometers),
            "10.0 km"
        )
        XCTAssertEqual(
            RideDistanceFormatter.formattedWithUnit(meters: tenKilometersInMeters, unit: .miles),
            "6.2 mi"
        )
    }

    func testRideStatsStoreEnforcesOptInAndRejectsHighwayDriveBys() throws {
        let suiteName = "RideStatsTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let storageURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ride-stats-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: storageURL) }

        let store = RideStatsStore(storageURL: storageURL, defaults: defaults)
        XCTAssertFalse(store.isTrackingEnabled)

        let t0 = Date(timeIntervalSince1970: 1_750_000_000)

        // Ignored while opted out
        store.processStationObservation(stationID: "Roosevelt Station", at: t0)
        XCTAssertEqual(store.uniqueVisitedStationsCount, 0)
        XCTAssertNil(store.snapshot.activeSession)

        // Opt in
        store.setTrackingEnabled(true, now: t0)
        XCTAssertTrue(store.isTrackingEnabled)

        // Highway drive-by on I-5 near Northgate at 28 m/s (~63 mph) should NOT start a boarding session
        let northgate = try XCTUnwrap(TransitStation.stationPair(id: "Northgate Station")?.centerCoordinate)
        let freewayFix = CLLocation(
            coordinate: northgate,
            altitude: 50,
            horizontalAccuracy: 15,
            verticalAccuracy: 15,
            course: 180,
            speed: 28.0,
            timestamp: t0
        )
        store.processLocation(freewayFix)
        XCTAssertNil(store.snapshot.activeSession)
        XCTAssertEqual(store.uniqueVisitedStationsCount, 0)
    }

    func testRideStatsStoreRecordsMultiStopTripStationCountsDeletionAndPersistence() throws {
        let suiteName = "RideStatsFlowTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let storageURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ride-stats-flow-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: storageURL) }

        let store = RideStatsStore(storageURL: storageURL, defaults: defaults)
        let t0 = Date(timeIntervalSince1970: 1_750_100_000)
        store.setTrackingEnabled(true, now: t0)

        // 1. Enter Columbia City and wait 2 minutes (multiple pings deduplicate to 1 visit)
        store.processStationObservation(stationID: "Columbia City Station", at: t0)
        store.processStationObservation(stationID: "Columbia City Station", at: t0.addingTimeInterval(60))
        store.processStationObservation(stationID: "Columbia City Station", at: t0.addingTimeInterval(120))
        XCTAssertEqual(store.snapshot.stationStats["Columbia City Station"]?.visitCount, 1)

        // 2. Train passes Othello (+5m) and Rainier Beach (+8m), then reaches Tukwila (+16m)
        store.processStationObservation(stationID: "Othello Station", at: t0.addingTimeInterval(5 * 60))
        store.processStationObservation(stationID: "Rainier Beach Station", at: t0.addingTimeInterval(8 * 60))
        store.processStationObservation(stationID: "Tukwila International Boulevard Station", at: t0.addingTimeInterval(16 * 60))

        // Still one in-progress trip before deboard settle
        XCTAssertEqual(store.totalTrips, 0)

        // 3. User walks away from Tukwila (> 360m away at walking speed 1.4 m/s, 2m after arrival)
        store.processOffStationLocation(
            distanceToNearestStation: 500,
            speedMetersPerSecond: 1.4,
            at: t0.addingTimeInterval(18 * 60)
        )

        // Verify 1 consolidated trip (Columbia City -> Tukwila)
        XCTAssertEqual(store.totalTrips, 1)
        XCTAssertEqual(store.line1Trips, 1)
        XCTAssertEqual(store.totalStopsRidden, 3)
        XCTAssertEqual(store.uniqueVisitedStationsCount, 2)
        XCTAssertEqual(store.snapshot.stationStats["Columbia City Station"]?.boardCount, 1)
        XCTAssertEqual(store.snapshot.stationStats["Tukwila International Boulevard Station"]?.deboardCount, 1)
        XCTAssertEqual(store.snapshot.stationStats["Tukwila International Boulevard Station"]?.visitCount, 1)
        XCTAssertEqual(store.snapshot.stationStats["Othello Station"]?.passThroughCount, 1)
        XCTAssertEqual(store.snapshot.stationStats["Rainier Beach Station"]?.passThroughCount, 1)

        // 4. Reload from disk in a fresh store instance to verify persistence
        let reloadedStore = RideStatsStore(storageURL: storageURL, defaults: defaults)
        XCTAssertEqual(reloadedStore.totalTrips, 1)
        XCTAssertEqual(reloadedStore.recentTrips.first?.originStationID, "Columbia City Station")
        XCTAssertEqual(reloadedStore.recentTrips.first?.destinationStationID, "Tukwila International Boulevard Station")

        // 5. Deleting the trip decrements totals, boards, deboards, and pass-throughs cleanly
        let tripID = try XCTUnwrap(reloadedStore.recentTrips.first?.id)
        reloadedStore.deleteTrip(id: tripID)
        XCTAssertEqual(reloadedStore.totalTrips, 0)
        XCTAssertEqual(reloadedStore.totalDistanceMeters, 0, accuracy: 0.001)
        XCTAssertEqual(reloadedStore.snapshot.stationStats["Columbia City Station"]?.boardCount, 0)
        XCTAssertEqual(reloadedStore.snapshot.stationStats["Tukwila International Boulevard Station"]?.deboardCount, 0)
        XCTAssertEqual(reloadedStore.snapshot.stationStats["Othello Station"]?.passThroughCount, 0)

        // 6. Reset wipes all remaining visit counts
        reloadedStore.resetAllStats()
        XCTAssertEqual(reloadedStore.uniqueVisitedStationsCount, 0)
    }

    func testAppIconOptionMapsDefaultAndAlternateBundleNames() throws {
        XCTAssertEqual(AppIconOption.defaultOption, .pugetTeal)
        XCTAssertNil(AppIconOption.pugetTeal.alternateIconName)
        XCTAssertEqual(AppIconOption.classicAlabaster.alternateIconName, "AppIconClassic")
        XCTAssertEqual(AppIconOption.dualLine.alternateIconName, "AppIconDualLine")

        XCTAssertEqual(AppIconOption(alternateIconName: nil), .pugetTeal)
        XCTAssertEqual(AppIconOption(alternateIconName: "AppIconClassic"), .classicAlabaster)
        XCTAssertEqual(AppIconOption(alternateIconName: "AppIconDualLine"), .dualLine)
        XCTAssertEqual(AppIconOption(alternateIconName: "UnknownIcon"), .pugetTeal)

        let suiteName = "SoundlyTests.AppIcon.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(SharedStore.effectiveAppIconOption(in: defaults), .pugetTeal)
        defaults.set(AppIconOption.dualLine.rawValue, forKey: SharedStore.appIconKey)
        XCTAssertEqual(SharedStore.effectiveAppIconOption(in: defaults), .dualLine)
        SharedStore.resetUserSessionData(in: defaults)
        XCTAssertEqual(SharedStore.effectiveAppIconOption(in: defaults), .pugetTeal)
    }

    // MARK: - 3-Tier Multi-Account Data, Avatar & Ride Stats Isolation Tests

    func testThreeTierUserSessionIsolatesSavedRoutesPrefsAndPreservesDeviceSettings() throws {
        let suiteName = "SoundlyTests.ThreeTierSession.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Pre-login leftover machine routes must NEVER leak into a newly signed-in user
        let leftoverMachineRoute = SavedRoute(
            id: "machine-leftover",
            name: "Stale Machine Route",
            transitMethod: .line1,
            originStationID: "Angle Lake Station",
            destinationStationID: "Westlake Station"
        )
        defaults.set(SavedRoute.encodeList([leftoverMachineRoute]), forKey: SharedStore.savedRoutesKey)

        // 1. User A signs in for the first time -> starts clean, ignoring unattributed machine state
        SharedStore.activateUserSession(uid: "user-a", in: defaults)
        XCTAssertEqual(SharedStore.activeSignedInUID(in: defaults), "user-a")
        XCTAssertTrue(SavedRoute.decodeList(from: defaults.string(forKey: SharedStore.savedRoutesKey) ?? "").isEmpty)

        // User A saves a route, station, Tier 2 preferences, and Tier 3 device settings
        let routeA = SavedRoute(
            id: "route-user-a",
            name: "User A Commute",
            transitMethod: .line1,
            originStationID: "Roosevelt Station",
            destinationStationID: "Westlake Station"
        )
        defaults.set(SavedRoute.encodeList([routeA]), forKey: SharedStore.savedRoutesKey)
        defaults.set("Roosevelt Station", forKey: SharedStore.selectedStationIDKey)
        defaults.set(AppTheme.dark.rawValue, forKey: SharedStore.appThemeKey)
        defaults.set("kilometers", forKey: SharedStore.distanceUnitKey)
        defaults.set(10, forKey: SharedStore.departureAlertLeadMinutesKey)
        SharedStore.recordRecentStationID("Roosevelt Station", in: defaults)
        SharedStore.persistActiveSessionToUserScope(uid: "user-a", in: defaults)

        // Tier 3 device-only settings
        defaults.set(AppIconOption.dualLine.rawValue, forKey: SharedStore.appIconKey)
        defaults.set(WidgetTrainStyle.chevrons.rawValue, forKey: SharedStore.widgetTrainStyleKey)
        defaults.set(false, forKey: SharedStore.hapticsEnabledKey)

        // 2. User A signs out -> active Tier 1 & Tier 2 keys clear; Tier 3 device settings persist
        SharedStore.deactivateUserSession(in: defaults)
        XCTAssertNil(SharedStore.activeSignedInUID(in: defaults))
        XCTAssertNil(defaults.string(forKey: SharedStore.savedRoutesKey))
        XCTAssertNil(defaults.string(forKey: SharedStore.selectedStationIDKey))
        XCTAssertEqual(SharedStore.effectiveAppIconOption(in: defaults), .dualLine)
        XCTAssertEqual(SharedStore.effectiveWidgetTrainStyle(in: defaults), .chevrons)
        XCTAssertFalse(HapticFeedback.isEnabled(in: defaults))

        // 3. User B signs in -> sees 0 routes, no station, and default Tier 2 prefs (never User A's data)
        SharedStore.activateUserSession(uid: "user-b", in: defaults)
        XCTAssertEqual(SharedStore.activeSignedInUID(in: defaults), "user-b")
        XCTAssertTrue(SavedRoute.decodeList(from: defaults.string(forKey: SharedStore.savedRoutesKey) ?? "").isEmpty)
        XCTAssertNil(defaults.string(forKey: SharedStore.selectedStationIDKey))
        XCTAssertTrue(SharedStore.recentStationIDs(in: defaults).isEmpty)
        XCTAssertEqual(SharedStore.effectiveDepartureAlertLeadMinutes(in: defaults), 5)

        let routeB = SavedRoute(
            id: "route-user-b",
            name: "User B Eastside",
            transitMethod: .line2,
            originStationID: "Westlake Station",
            destinationStationID: "Bellevue Downtown"
        )
        defaults.set(SavedRoute.encodeList([routeB]), forKey: SharedStore.savedRoutesKey)
        defaults.set("Bellevue Downtown", forKey: SharedStore.selectedStationIDKey)
        SharedStore.persistActiveSessionToUserScope(uid: "user-b", in: defaults)

        // 4. Switch directly or via sign-out back to User A -> User A's exact routes & prefs return
        SharedStore.activateUserSession(uid: "user-a", in: defaults)
        let restoredRoutesA = SavedRoute.decodeList(from: defaults.string(forKey: SharedStore.savedRoutesKey) ?? "")
        XCTAssertEqual(restoredRoutesA, [routeA])
        XCTAssertEqual(defaults.string(forKey: SharedStore.selectedStationIDKey), "Roosevelt Station")
        XCTAssertEqual(defaults.string(forKey: SharedStore.appThemeKey), AppTheme.dark.rawValue)
        XCTAssertEqual(defaults.string(forKey: SharedStore.distanceUnitKey), "kilometers")
        XCTAssertEqual(SharedStore.effectiveDepartureAlertLeadMinutes(in: defaults), 10)
        XCTAssertEqual(SharedStore.recentStationIDs(in: defaults), ["Roosevelt Station"])

        // 5. Deleting User B's account purges User B's cached scope without affecting User A
        SharedStore.purgeUserScope(uid: "user-b", in: defaults)
        XCTAssertFalse(SharedStore.hasInitializedUserScope(forUID: "user-b", in: defaults))
        XCTAssertEqual(SavedRoute.decodeList(from: defaults.string(forKey: SharedStore.savedRoutesKey) ?? ""), [routeA])
    }

    @MainActor
    func testPerUIDAvatarStoragePersistsIsolatesAndDeletesAcrossAccounts() async throws {
        let suiteName = "SoundlyTests.AvatarIsolation.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempBaseDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SoundlyAvatarTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempBaseDir) }

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 320))
        let image = renderer.image { ctx in
            UIColor.systemGreen.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 320, height: 320))
        }
        let compressedBase64 = try XCTUnwrap(AvatarImageHelper.makeCompressedBase64(from: image))

        let userA = AuthUser(uid: "avatar-user-a", email: "a@soundly.app", displayName: "Rider A", isEmailVerified: true)
        let userB = AuthUser(uid: "avatar-user-b", email: "b@soundly.app", displayName: "Rider B", isEmailVerified: true)

        // Persist and load directly via per-UID disk helper (works offline and independent of Firebase network)
        AvatarImageHelper.saveLocalAvatarBase64(compressedBase64, forUID: userA.uid, baseDirectory: tempBaseDir)
        XCTAssertEqual(
            AvatarImageHelper.loadLocalAvatarBase64(forUID: userA.uid, baseDirectory: tempBaseDir),
            compressedBase64
        )
        XCTAssertEqual(
            AvatarImageHelper.loadLocalAvatarBase64(forUID: userB.uid, baseDirectory: tempBaseDir),
            ""
        )

        let syncService = UserProfileSyncService()
        syncService.activateLocalSession(for: userA, in: defaults, avatarBaseDirectory: tempBaseDir)
        XCTAssertEqual(syncService.currentAvatarBase64, compressedBase64)

        // Signing out clears in-memory avatar while keeping User A's disk cache intact
        syncService.stopSync()
        XCTAssertEqual(syncService.currentAvatarBase64, "")

        // Signing into User B never shows User A's profile photo
        syncService.activateLocalSession(for: userB, in: defaults, avatarBaseDirectory: tempBaseDir)
        XCTAssertEqual(syncService.currentAvatarBase64, "")

        // Signing back into User A restores User A's profile photo immediately from disk
        syncService.activateLocalSession(for: userA, in: defaults, avatarBaseDirectory: tempBaseDir)
        XCTAssertEqual(syncService.currentAvatarBase64, compressedBase64)

        // Removing photo clears both memory and User A's per-UID file
        AvatarImageHelper.deleteLocalAvatar(forUID: userA.uid, baseDirectory: tempBaseDir)
        syncService.activateLocalSession(for: userA, in: defaults, avatarBaseDirectory: tempBaseDir)
        XCTAssertEqual(syncService.currentAvatarBase64, "")
    }

    @MainActor
    func testRideStatsStoreIsolatesTripsPerUserAndMigratesLegacyFileOnce() throws {
        let suiteName = "SoundlyTests.MultiUserRideStats.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempBaseDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SoundlyMultiUserStats-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempBaseDir) }

        // Seed a legacy pre-multi-account file (`Soundly/ride_stats_v1.json`) with 1 trip + opt-in = true
        let legacyURL = tempBaseDir
            .appendingPathComponent("Soundly", isDirectory: true)
            .appendingPathComponent("ride_stats_v1.json", isDirectory: false)
        let legacySeedStore = RideStatsStore(storageURL: legacyURL, defaults: defaults)
        defaults.set(true, forKey: SharedStore.rideStatsTrackingEnabledKey)
        _ = legacySeedStore.logManualTrip(
            originStationID: "Roosevelt Station",
            destinationStationID: "Westlake Station",
            preferredMethod: .line1
        )
        XCTAssertEqual(legacySeedStore.totalTrips, 1)

        // 1. User A activates first -> inherits the 1 legacy trip & opt-in once, removing the legacy file
        let store = RideStatsStore(baseDirectory: tempBaseDir, initialUID: "rider-a", defaults: defaults)
        XCTAssertEqual(store.activeUID, "rider-a")
        XCTAssertTrue(store.isTrackingEnabled)
        XCTAssertEqual(store.totalTrips, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyURL.path))

        // User A logs a second trip (total = 2)
        _ = store.logManualTrip(
            originStationID: "Westlake Station",
            destinationStationID: "Capitol Hill Station",
            preferredMethod: .line1
        )
        XCTAssertEqual(store.totalTrips, 2)

        // 2. Switch to User B -> starts at 0 trips and tracking Off (never sees User A's stats)
        store.setActiveUser(uid: "rider-b")
        XCTAssertEqual(store.activeUID, "rider-b")
        XCTAssertFalse(store.isTrackingEnabled)
        XCTAssertEqual(store.totalTrips, 0)
        XCTAssertEqual(store.uniqueVisitedStationsCount, 0)

        // User B opts in and logs 1 Eastside trip
        store.setTrackingEnabled(true)
        _ = store.logManualTrip(
            originStationID: "Bellevue Downtown",
            destinationStationID: "Downtown Redmond",
            preferredMethod: .line2
        )
        XCTAssertEqual(store.totalTrips, 1)
        XCTAssertEqual(store.line2Trips, 1)

        // 3. Sign out (`uid: nil`) -> in-memory stats & tracking clear immediately
        store.setActiveUser(uid: nil)
        XCTAssertNil(store.activeUID)
        XCTAssertFalse(store.isTrackingEnabled)
        XCTAssertEqual(store.totalTrips, 0)

        // 4. Sign back into User A -> User A's 2 Line-1 trips are intact
        store.setActiveUser(uid: "rider-a")
        XCTAssertEqual(store.totalTrips, 2)
        XCTAssertEqual(store.line1Trips, 2)
        XCTAssertEqual(store.line2Trips, 0)
        XCTAssertTrue(store.isTrackingEnabled)

        // 5. Deleting User B's account purges User B's file without affecting User A
        store.purgeStats(forUID: "rider-b")
        XCTAssertEqual(store.totalTrips, 2)
        store.setActiveUser(uid: "rider-b")
        XCTAssertEqual(store.totalTrips, 0)
        XCTAssertFalse(store.isTrackingEnabled)
    }

    func testDynamicIslandStationBadgesAndStatusFormattingNeverTruncateMidWord() throws {
        // OneBusAway headsigns (both with and without " Station") compact cleanly
        XCTAssertEqual(TransitActivityAttributes.compactStationTitle("Federal Way Downtown"), "Federal Way")
        XCTAssertEqual(TransitActivityAttributes.compactStationTitle("Federal Way Downtown Station"), "Federal Way")
        XCTAssertEqual(TransitActivityAttributes.compactStationTitle("Downtown Redmond"), "Redmond")
        XCTAssertEqual(TransitActivityAttributes.compactStationTitle("University of Washington"), "UW")
        XCTAssertEqual(TransitActivityAttributes.compactStationTitle("International District/Chinatown"), "Intl District")
        XCTAssertEqual(TransitActivityAttributes.compactStationTitle("SeaTac/Airport"), "SeaTac")

        // Compact Dynamic Island pill station badges stay <= 10 chars and never chop mid-word
        XCTAssertEqual(TransitActivityAttributes.microStationBadge("Capitol Hill Station"), "Cap Hill")
        XCTAssertEqual(TransitActivityAttributes.microStationBadge("U District Station"), "U Dist")
        XCTAssertEqual(TransitActivityAttributes.microStationBadge("Columbia City Station"), "Columbia")
        XCTAssertEqual(TransitActivityAttributes.microStationBadge("Federal Way Downtown Station"), "Fed Way")
        XCTAssertEqual(TransitActivityAttributes.microStationBadge("Mountlake Terrace"), "Mountlake")

        for pair in TransitStation.allStationPairs {
            let badge = TransitActivityAttributes.microStationBadge(pair.name)
            XCTAssertFalse(badge.isEmpty)
            XCTAssertLessThanOrEqual(badge.count, 10, "Badge '\(badge)' for \(pair.name) exceeds compact pill limit")
            XCTAssertGreaterThanOrEqual(badge.count, 2, "Badge '\(badge)' for \(pair.name) is overly truncated")
        }

        // Raw OneBusAway status strings normalize cleanly for Live Activity badges
        let nowMs = Int64(Date().addingTimeInterval(300).timeIntervalSince1970 * 1_000)
        let scheduledRaw = Arrival(
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            scheduledArrivalTimeMs: nowMs,
            predictedArrivalTimeMs: nil,
            status: "scheduled"
        )
        XCTAssertEqual(LiveActivityManager.cleanStatusLabel(for: scheduledRaw), "Scheduled")

        let liveOnTime = Arrival(
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            scheduledArrivalTimeMs: nowMs,
            predictedArrivalTimeMs: nowMs,
            status: "ON_TIME"
        )
        XCTAssertEqual(LiveActivityManager.cleanStatusLabel(for: liveOnTime), "On time")

        let delayedTrain = Arrival(
            routeShortName: "2 Line",
            tripHeadsign: "Downtown Redmond",
            scheduledArrivalTimeMs: nowMs,
            predictedArrivalTimeMs: nowMs + 180_000,
            status: "DELAYED"
        )
        XCTAssertEqual(LiveActivityManager.cleanStatusLabel(for: delayedTrain), "Delayed")
    }

    @MainActor
    func testOnboardingTipStorePacesHomeAndSavedRoutesBubblesWithoutOverlap() throws {
        let suiteName = "SoundlyTests.OnboardingTips.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        SharedStore.activateUserSession(uid: "rider-alpha", in: defaults)
        let store = OnboardingTipStore(defaults: defaults)

        // 1. Landing state (no station yet) shows only .homePickStation
        XCTAssertEqual(
            store.activeHomeTip(
                hasSelectedStation: false,
                hasArrivals: false,
                isSwipeReady: false,
                isPro: false,
                hasActiveWatch: false
            ),
            .homePickStation
        )

        // 1b. Replaying the guide when a station is already selected still starts at Step 1 (.homePickStation)
        XCTAssertEqual(
            store.activeHomeTip(
                hasSelectedStation: true,
                hasArrivals: true,
                isSwipeReady: true,
                isPro: false,
                hasActiveWatch: false
            ),
            .homePickStation
        )

        // 2. Once Step 1 is dismissed, .homeQuickSwitchAndScroll (Tap a Direction Box) takes priority over .homeSwipeToWatch
        store.dismiss(.homePickStation)
        XCTAssertEqual(
            store.activeHomeTip(
                hasSelectedStation: true,
                hasArrivals: true,
                isSwipeReady: true,
                isPro: false,
                hasActiveWatch: false
            ),
            .homeQuickSwitchAndScroll
        )

        // 3. Dismissing Quick Switch reveals .homeSwipeToWatch once swipe delay is ready
        store.dismiss(.homeQuickSwitchAndScroll)
        XCTAssertNil(
            store.activeHomeTip(
                hasSelectedStation: true,
                hasArrivals: true,
                isSwipeReady: false,
                isPro: false,
                hasActiveWatch: false
            )
        )
        XCTAssertEqual(
            store.activeHomeTip(
                hasSelectedStation: true,
                hasArrivals: true,
                isSwipeReady: true,
                isPro: false,
                hasActiveWatch: false
            ),
            .homeSwipeToWatch
        )

        // 4. First Pro Live Activity watch takes immediate priority so Dynamic Island confirmation shows right away
        XCTAssertEqual(
            store.activeHomeTip(
                hasSelectedStation: true,
                hasArrivals: true,
                isSwipeReady: true,
                isPro: true,
                hasActiveWatch: true
            ),
            .proLiveActivityPinned
        )

        // 5. Saved Routes tab paces Step 4 swap/map tip (including empty-routes guided tour landing) before Pro routes/stats tip
        XCTAssertNil(store.activeSavedRoutesTip(hasActiveRoutes: false, isPro: true, allowWhenEmpty: false))
        XCTAssertEqual(store.activeSavedRoutesTip(hasActiveRoutes: false, isPro: true, allowWhenEmpty: true), .savedRoutesMapAndSwap)
        XCTAssertEqual(store.activeSavedRoutesTip(hasActiveRoutes: true, isPro: true), .savedRoutesMapAndSwap)

        // Advancing from Step 3 (.homeSwipeToWatch) emits cross-tab navigation to Saved Routes for Step 4
        store.resetAllGuides()
        store.advanceGuidedTour(from: .homePickStation, hasSelectedStation: false)
        XCTAssertEqual(store.consumePendingTourNavigation(), .openHomeStationPicker)
        store.advanceGuidedTour(from: .homeQuickSwitchAndScroll)
        store.advanceGuidedTour(from: .homeSwipeToWatch)
        XCTAssertEqual(store.consumePendingTourNavigation(), .switchToSavedRoutesTab)
        XCTAssertFalse(store.isFirstTimeGuidedTourComplete)

        store.advanceGuidedTour(from: .savedRoutesMapAndSwap)
        XCTAssertEqual(store.consumePendingTourNavigation(), .switchToHomeTab)
        XCTAssertFalse(store.isFirstTimeGuidedTourComplete)
        XCTAssertEqual(store.activeSavedRoutesTip(hasActiveRoutes: true, isPro: true), .proRoutesAndRideStats)
        XCTAssertNil(store.activeSavedRoutesTip(hasActiveRoutes: true, isPro: false))
        XCTAssertEqual(
            store.activeHomeTip(
                hasSelectedStation: true,
                hasArrivals: false,
                isSwipeReady: false,
                isPro: false,
                hasActiveWatch: false
            ),
            .homeFeedbackAndReporting
        )

        store.advanceGuidedTour(from: .homeFeedbackAndReporting)
        XCTAssertTrue(store.isFirstTimeGuidedTourComplete)

        // Skip tour dismisses all 5 guided steps in one tap without touching Pro follow-up tips
        store.resetAllGuides()
        XCTAssertFalse(store.isFirstTimeGuidedTourComplete)
        store.skipFirstTimeGuidedTour()
        XCTAssertTrue(store.isFirstTimeGuidedTourComplete)
        XCTAssertFalse(store.isDismissed(.proWidgetHomeScreenSetup))
    }

    @MainActor
    func testOnboardingTipStoreProWelcomeUserScopingAndReplayReset() throws {
        let suiteName = "SoundlyTests.ProWelcome.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        SharedStore.activateUserSession(uid: "rider-1", in: defaults)
        let store = OnboardingTipStore(defaults: defaults)

        XCTAssertFalse(store.hasSeenProWelcomeSheet)
        XCTAssertFalse(store.isPresentingProWelcomeSheet)

        // Free -> Pro while paywall is still closing marks seen & defers immediate sheet collision
        store.handleProStatusEvaluation(wasPro: false, isNowPro: true, isPaywallCurrentlyPresented: true)
        XCTAssertTrue(store.hasSeenProWelcomeSheet)
        XCTAssertFalse(store.isPresentingProWelcomeSheet)

        // Follow-up presentation after paywall closes works cleanly
        store.presentProWelcomeSheet(markSeen: true)
        XCTAssertTrue(store.isPresentingProWelcomeSheet)

        // Quick action deep-link consumes once
        store.triggerProQuickAction(.styleHomeScreenWidget)
        XCTAssertFalse(store.isPresentingProWelcomeSheet)
        XCTAssertEqual(store.consumePendingProQuickAction(), .styleHomeScreenWidget)
        XCTAssertNil(store.consumePendingProQuickAction())

        // Dismiss a tip for rider-1, then switch to rider-2 -> rider-2 starts with fresh guides
        store.dismiss(.proWidgetHomeScreenSetup)
        XCTAssertFalse(store.shouldShowWidgetSetupTip(isPro: true))

        SharedStore.activateUserSession(uid: "rider-2", in: defaults)
        store.syncActiveUser(uid: "rider-2")
        XCTAssertFalse(store.hasSeenProWelcomeSheet)
        XCTAssertTrue(store.shouldShowWidgetSetupTip(isPro: true))

        // Switching back to rider-1 restores rider-1's dismissed guide state
        SharedStore.activateUserSession(uid: "rider-1", in: defaults)
        store.syncActiveUser(uid: "rider-1")
        XCTAssertTrue(store.hasSeenProWelcomeSheet)
        XCTAssertFalse(store.shouldShowWidgetSetupTip(isPro: true))

        // Replay Tutorial Guides resets bubbles while keeping Pro Welcome Pass seen unless explicitly requested
        store.resetAllGuides(includeProWelcomeSheet: false)
        XCTAssertTrue(store.shouldShowWidgetSetupTip(isPro: true))
        XCTAssertTrue(store.hasSeenProWelcomeSheet)

        store.resetAllGuides(includeProWelcomeSheet: true)
        XCTAssertFalse(store.hasSeenProWelcomeSheet)
    }

    @MainActor
    func testOnboardingTipStoreBackNavigationMilestonesLeadTimeAndVersionedWhatsNew() throws {
        let suiteName = "SoundlyTests.OnboardingPolish.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // 1. Fresh install on v1.0 stamps baseline What's New version so the 5-step tour isn't doubled up
        SharedStore.activateUserSession(uid: "rider-fresh", in: defaults)
        let store = OnboardingTipStore(defaults: defaults, currentVersion: "1.0")
        XCTAssertFalse(store.shouldShowWhatsNewCard)
        XCTAssertEqual(store.lastSeenWhatsNewVersion, "1.0")

        // 2. Step forward to Step 5, then rewind backward through Steps 5 -> 4 -> 3 -> 2 -> 1
        store.advanceGuidedTour(from: .homePickStation, hasSelectedStation: true)
        store.advanceGuidedTour(from: .homeQuickSwitchAndScroll)
        store.advanceGuidedTour(from: .homeSwipeToWatch)
        XCTAssertEqual(store.consumePendingTourNavigation(), .switchToSavedRoutesTab)

        store.advanceGuidedTour(from: .savedRoutesMapAndSwap)
        XCTAssertEqual(store.consumePendingTourNavigation(), .switchToHomeTab)
        XCTAssertEqual(
            store.activeHomeTip(
                hasSelectedStation: true,
                hasArrivals: true,
                isSwipeReady: true,
                isPro: false,
                hasActiveWatch: false
            ),
            .homeFeedbackAndReporting
        )

        // Back from Step 5 -> returns to Step 4 on Saved Routes
        store.rewindGuidedTour(from: .homeFeedbackAndReporting)
        XCTAssertEqual(store.consumePendingTourNavigation(), .switchToSavedRoutesTab)
        XCTAssertEqual(store.activeSavedRoutesTip(hasActiveRoutes: false, isPro: false, allowWhenEmpty: true), .savedRoutesMapAndSwap)

        // Back from Step 4 -> returns to Step 3 on Home (or falls back to Step 2 if service is closed / no arrivals)
        store.rewindGuidedTour(from: .savedRoutesMapAndSwap)
        XCTAssertEqual(store.consumePendingTourNavigation(), .switchToHomeTab)
        XCTAssertEqual(
            store.activeHomeTip(
                hasSelectedStation: true,
                hasArrivals: true,
                isSwipeReady: true,
                isPro: false,
                hasActiveWatch: false
            ),
            .homeSwipeToWatch
        )

        // Late-night service-closed fallback: rewinding to Home with 0 arrivals lands cleanly on Step 2 instead of nil
        store.reconcileHomeRewindFallback(hasSelectedStation: true, hasArrivals: false, isLoadingArrivals: false)
        XCTAssertEqual(
            store.activeHomeTip(
                hasSelectedStation: true,
                hasArrivals: false,
                isSwipeReady: false,
                isPro: false,
                hasActiveWatch: false
            ),
            .homeQuickSwitchAndScroll
        )

        // Back from Step 2 -> returns to Step 1
        store.rewindGuidedTour(from: .homeQuickSwitchAndScroll)
        XCTAssertEqual(
            store.activeHomeTip(
                hasSelectedStation: true,
                hasArrivals: false,
                isSwipeReady: false,
                isPro: false,
                hasActiveWatch: false
            ),
            .homePickStation
        )

        // Complete the 5-step tour on v1.0 -> What's New still does NOT fire redundantly on v1.0
        store.skipFirstTimeGuidedTour()
        XCTAssertTrue(store.isFirstTimeGuidedTourComplete)
        XCTAssertFalse(store.shouldShowWhatsNewCard)

        // 3. Milestone tips trigger just-in-time without overlapping
        // 3a. Station Picker tip starts available and dismisses cleanly
        XCTAssertTrue(store.shouldShowStationPickerTip)
        store.dismiss(.stationPickerRecentAndSharedCorridor)
        XCTAssertFalse(store.shouldShowStationPickerTip)

        // 3b. First saved route unlocks Plan Ahead & Commute Alerts tip (prioritized ahead of Pro routes tip)
        XCTAssertNil(store.activeSavedRoutesTip(hasActiveRoutes: true, isPro: false))
        store.unlockMilestone(.firstRouteSaved)
        XCTAssertEqual(store.activeSavedRoutesTip(hasActiveRoutes: true, isPro: true), .milestoneFirstRoutePlanAndAlerts)
        store.dismiss(.milestoneFirstRoutePlanAndAlerts)
        XCTAssertEqual(store.activeSavedRoutesTip(hasActiveRoutes: true, isPro: true), .proRoutesAndRideStats)

        // 3c. Departure lead-time pre-prompt surfaces on both Home and Saved Routes when notification permission was requested
        store.dismiss(.proLiveActivityPinned)
        store.unlockMilestone(.firstWatchNotificationRequested)
        XCTAssertEqual(
            store.activeHomeTip(
                hasSelectedStation: true,
                hasArrivals: true,
                isSwipeReady: true,
                isPro: false,
                hasActiveWatch: true
            ),
            .departureLeadTimePrePrompt
        )
        XCTAssertEqual(
            store.activeSavedRoutesTip(
                hasActiveRoutes: true,
                isPro: false,
                hasActiveWatch: true
            ),
            .departureLeadTimePrePrompt
        )
        XCTAssertEqual(
            store.activeSavedRoutesWatchOverlayTip(hasActiveWatch: true),
            .departureLeadTimePrePrompt
        )
        store.dismiss(.departureLeadTimePrePrompt)

        // 3d. First completed watched train unlocks Ride Stats tip, waiting until Arrival Accuracy feedback card is dismissed
        store.unlockMilestone(.firstWatchedTrainCompleted)
        XCTAssertNil(
            store.activeHomeTip(
                hasSelectedStation: true,
                hasArrivals: true,
                isSwipeReady: true,
                isPro: false,
                hasActiveWatch: false,
                hasPendingArrivalFeedback: true
            )
        )
        XCTAssertEqual(
            store.activeHomeTip(
                hasSelectedStation: true,
                hasArrivals: true,
                isSwipeReady: true,
                isPro: false,
                hasActiveWatch: false,
                hasPendingArrivalFeedback: false
            ),
            .milestoneFirstWatchRideStats
        )

        // 4. Upgrading app version to v1.1 reveals What's New card (and suppresses lower-priority milestone bubble while visible)
        store.setCurrentAppVersion("1.1")
        XCTAssertTrue(store.shouldShowWhatsNewCard)
        XCTAssertNil(
            store.activeHomeTip(
                hasSelectedStation: true,
                hasArrivals: true,
                isSwipeReady: true,
                isPro: false,
                hasActiveWatch: false,
                hasPendingArrivalFeedback: false
            )
        )

        // Selecting a What's New action marks v1.1 seen and emits deep-link navigation
        store.triggerWhatsNewAction(.openCommuteAlerts)
        XCTAssertFalse(store.shouldShowWhatsNewCard)
        XCTAssertEqual(store.lastSeenWhatsNewVersion, "1.1")
        XCTAssertEqual(store.consumePendingTourNavigation(), .openCommuteAlerts)

        // Now that What's New is dismissed, the pending Ride Stats milestone tip resumes cleanly
        XCTAssertEqual(
            store.activeHomeTip(
                hasSelectedStation: true,
                hasArrivals: true,
                isSwipeReady: true,
                isPro: false,
                hasActiveWatch: false,
                hasPendingArrivalFeedback: false
            ),
            .milestoneFirstWatchRideStats
        )

        // 5. Existing v1 rider who had already completed onboarding before version tracking existed gets What's New immediately
        let legacyUID = "rider-legacy-v1"
        defaults.set(
            SoundlyGuideTip.firstTimeRiderTips.map(\.rawValue),
            forKey: SharedStore.scopedKey(SharedStore.dismissedOnboardingTipsKey, forUID: legacyUID)
        )
        SharedStore.activateUserSession(uid: legacyUID, in: defaults)
        let legacyStore = OnboardingTipStore(defaults: defaults, currentVersion: "1.0")
        XCTAssertTrue(legacyStore.isFirstTimeGuidedTourComplete)
        XCTAssertTrue(legacyStore.shouldShowWhatsNewCard)
        legacyStore.dismissWhatsNewCard()
        XCTAssertFalse(legacyStore.shouldShowWhatsNewCard)
    }

    func testHomeAndDynamicIslandTrainPositionStayAlignedForInTransitAndBoarding() throws {
        let now = Date(timeIntervalSince1970: 1_795_000_000)
        let twoMinOutMs = Int64(now.addingTimeInterval(120).timeIntervalSince1970 * 1_000)
        let twentyFiveSecOutMs = Int64(now.addingTimeInterval(25).timeIntervalSince1970 * 1_000)

        // Case 1: Train approaching Pioneer Square (40_532) while OneBusAway has already snapped
        // `closestStop == nextStop == Pioneer Square`, with 45s remaining -> BOTH must say "In transit to Pioneer Square"
        let approachingPioneerSq = Arrival(
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            stopID: "40_455", // Watching from Symphony / Westlake or Pioneer Sq
            numberOfStopsAway: 1,
            scheduledArrivalTimeMs: twoMinOutMs,
            predictedArrivalTimeMs: twoMinOutMs,
            status: "On time",
            tripStatus: TripStatus(
                closestStopID: "40_532",
                nextStopID: "40_532",
                nextStopTimeOffset: 45,
                phase: "IN_PROGRESS"
            )
        )

        XCTAssertEqual(approachingPioneerSq.estimatedLocationText, "In transit to Pioneer Square Station")
        XCTAssertEqual(
            approachingPioneerSq.liveApproachStatusText(boardingStationName: "Symphony Station", now: now),
            "In transit to Pioneer Square"
        )

        // Case 2: Negative `nextStopTimeOffset` (train running slightly behind schedule in tunnel between
        // Intl District 40_621 and Pioneer Square 40_532) must NEVER falsely trigger "Boarding Pioneer Square"!
        let laggingInTunnel = Arrival(
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            stopID: "40_532",
            numberOfStopsAway: 1,
            scheduledArrivalTimeMs: twentyFiveSecOutMs,
            predictedArrivalTimeMs: twentyFiveSecOutMs,
            status: "Delayed",
            tripStatus: TripStatus(
                closestStopID: "40_621",
                nextStopID: "40_532",
                nextStopTimeOffset: -18,
                phase: "IN_PROGRESS"
            )
        )

        XCTAssertEqual(
            laggingInTunnel.estimatedLocationText,
            "In transit International District/Chinatown Station -> Pioneer Square Station"
        )
        let islandTunnelText = laggingInTunnel.liveApproachStatusText(boardingStationName: "Pioneer Square Station", now: now)
        XCTAssertEqual(islandTunnelText, "In transit Intl District → Pioneer Square")

        // Even when arrivalDate is only 25s away, ContentState.liveApproachStatus respects live GPS "In transit" text
        // instead of prematurely overriding to "Boarding Pioneer Square" at <= 30s!
        let tunnelState = TransitActivityAttributes.ContentState(
            trackingStartDate: now.addingTimeInterval(-180),
            arrivalDate: now.addingTimeInterval(25),
            status: "Delayed",
            realtimeApproachText: islandTunnelText,
            realtimeUpdatedAt: now,
            milestones: []
        )
        XCTAssertEqual(
            tunnelState.liveApproachStatus(at: now, boardingStation: "Pioneer Square"),
            "In transit Intl District → Pioneer Square"
        )

        // Case 3: Train physically stopped / boarding at Pioneer Square (`numberOfStopsAway == 0` or `STOPPED` at station)
        // -> BOTH Home and Dynamic Island report "Boarding at Pioneer Square"!
        let dwellingPioneerSq = Arrival(
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            stopID: "40_532",
            numberOfStopsAway: 0,
            scheduledArrivalTimeMs: twentyFiveSecOutMs,
            predictedArrivalTimeMs: twentyFiveSecOutMs,
            status: "On time",
            tripStatus: TripStatus(
                closestStopID: "40_532",
                nextStopID: "40_532",
                nextStopTimeOffset: 4,
                phase: "STOPPED_AT"
            )
        )

        XCTAssertEqual(dwellingPioneerSq.estimatedLocationText, "Boarding at Pioneer Square Station")
        XCTAssertEqual(
            dwellingPioneerSq.liveApproachStatusText(boardingStationName: "Pioneer Square Station", now: now),
            "Boarding at Pioneer Square"
        )
    }

    func testPioneerSquareToSymphonyNeverContradictsCountdownWithUpstreamTelemetry() throws {
        let now = Date(timeIntervalSince1970: 1_795_000_000)
        let twentySecOutMs = Int64(now.addingTimeInterval(20).timeIntervalSince1970 * 1_000)
        let tenSecOutMs = Int64(now.addingTimeInterval(10).timeIntervalSince1970 * 1_000)
        let thirtyFiveSecOutMs = Int64(now.addingTimeInterval(35).timeIntervalSince1970 * 1_000)

        // 1. Train approaching Pioneer Square (40_532) while user views Symphony (40_565), even if predictedArrivalTime
        // at Symphony has ticked down to 20s (< 30s): right side must clamp to "1m", never "Arriving"!
        let approachingUpstream = Arrival(
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            stopID: "40_565",
            numberOfStopsAway: 1,
            scheduledArrivalTimeMs: twentySecOutMs,
            predictedArrivalTimeMs: twentySecOutMs,
            status: "On time",
            tripStatus: TripStatus(
                closestStopID: "40_532",
                nextStopID: "40_532",
                nextStopTimeOffset: 25,
                phase: "IN_PROGRESS"
            )
        )
        XCTAssertEqual(approachingUpstream.estimatedLocationText(now: now), "In transit to Pioneer Square Station")
        XCTAssertEqual(approachingUpstream.minutesUntilArrival(now: now), 1)
        XCTAssertEqual(approachingUpstream.relativeMinutesText(now: now), "1m")

        // 2. Train dwelling at Pioneer Square (`closestStop == nextStop == 40_532`, `phase == IN_PROGRESS`,
        // negative dwell offset `-10s`): must report "Boarding at Pioneer Square Station" (never revert to
        // "In transit to Pioneer Square") AND Symphony countdown must remain "1m", never "Arriving"!
        let dwellingUpstream = Arrival(
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            stopID: "40_565",
            numberOfStopsAway: 1,
            scheduledArrivalTimeMs: twentySecOutMs,
            predictedArrivalTimeMs: twentySecOutMs,
            status: "On time",
            tripStatus: TripStatus(
                closestStopID: "40_532",
                nextStopID: "40_532",
                nextStopTimeOffset: -10,
                phase: "IN_PROGRESS"
            )
        )
        XCTAssertEqual(dwellingUpstream.estimatedLocationText(now: now), "Boarding at Pioneer Square Station")
        XCTAssertEqual(dwellingUpstream.minutesUntilArrival(now: now), 1)
        XCTAssertEqual(dwellingUpstream.relativeMinutesText(now: now), "1m")

        // 3. Train has departed Pioneer Square (`offset == -28s` < -20s) before OBA flips `nextStop` to Symphony:
        // advances to "In transit Pioneer Square Station -> Symphony Station", showing "1m" at 20s and "Arriving" at <= 15s.
        let departingUpstreamAt20s = Arrival(
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            stopID: "40_565",
            numberOfStopsAway: 1,
            scheduledArrivalTimeMs: twentySecOutMs,
            predictedArrivalTimeMs: twentySecOutMs,
            status: "On time",
            tripStatus: TripStatus(
                closestStopID: "40_532",
                nextStopID: "40_532",
                nextStopTimeOffset: -28,
                phase: "IN_PROGRESS"
            )
        )
        XCTAssertEqual(
            departingUpstreamAt20s.estimatedLocationText(now: now),
            "In transit Pioneer Square Station -> Symphony Station"
        )
        XCTAssertEqual(departingUpstreamAt20s.relativeMinutesText(now: now), "1m")

        let enteringSymphonyAt10s = Arrival(
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            stopID: "40_565",
            numberOfStopsAway: 1,
            scheduledArrivalTimeMs: tenSecOutMs,
            predictedArrivalTimeMs: tenSecOutMs,
            status: "On time",
            tripStatus: TripStatus(
                closestStopID: "40_532",
                nextStopID: "40_532",
                nextStopTimeOffset: -38,
                phase: "IN_PROGRESS"
            )
        )
        XCTAssertEqual(
            enteringSymphonyAt10s.estimatedLocationText(now: now),
            "In transit Pioneer Square Station -> Symphony Station"
        )
        XCTAssertEqual(enteringSymphonyAt10s.relativeMinutesText(now: now), "Arriving")

        // 4. Conversely, once telemetry confirms the train is physically boarding at Symphony (`numberOfStopsAway == 0`),
        // countdown immediately reads "Arriving" (0m) even if predictedArrivalTimeMs is still 35s in the future.
        let boardingAtSymphonyEarly = Arrival(
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            stopID: "40_565",
            numberOfStopsAway: 0,
            scheduledArrivalTimeMs: thirtyFiveSecOutMs,
            predictedArrivalTimeMs: thirtyFiveSecOutMs,
            status: "Early",
            tripStatus: TripStatus(
                closestStopID: "40_565",
                nextStopID: "40_565",
                nextStopTimeOffset: 8,
                phase: "IN_PROGRESS"
            )
        )
        XCTAssertEqual(boardingAtSymphonyEarly.estimatedLocationText(now: now), "Boarding at Symphony Station")
        XCTAssertEqual(boardingAtSymphonyEarly.minutesUntilArrival(now: now), 0)
        XCTAssertEqual(boardingAtSymphonyEarly.relativeMinutesText(now: now), "Arriving")

        // 5. Dynamic Island ContentState: fresh (<15s) upstream telemetry is flagged as upstream (no premature override),
        // while stale (>=15s) upstream "Boarding at Pioneer Square" cleanly transitions to "Boarding at Symphony" at <=8s,
        // and "South Bellevue" never false-matches "Bellevue".
        let freshUpstreamState = TransitActivityAttributes.ContentState(
            trackingStartDate: now.addingTimeInterval(-120),
            arrivalDate: now.addingTimeInterval(5),
            status: "Delayed",
            realtimeApproachText: "Boarding at Pioneer Square",
            realtimeUpdatedAt: now.addingTimeInterval(-4),
            milestones: []
        )
        XCTAssertTrue(freshUpstreamState.isConfirmedUpstream(at: now, boardingStation: "Symphony"))
        XCTAssertEqual(freshUpstreamState.liveApproachStatus(at: now, boardingStation: "Symphony"), "Boarding at Pioneer Square")
        XCTAssertEqual(
            freshUpstreamState.liveApproachStatus(at: now.addingTimeInterval(20), boardingStation: "Symphony"),
            "Boarding at Symphony"
        )

        let southBellevueState = TransitActivityAttributes.ContentState(
            trackingStartDate: now.addingTimeInterval(-180),
            arrivalDate: now.addingTimeInterval(5),
            status: "On time",
            realtimeApproachText: "In transit Mercer Island → South Bellevue",
            realtimeUpdatedAt: now.addingTimeInterval(-3),
            milestones: []
        )
        XCTAssertTrue(southBellevueState.isConfirmedUpstream(at: now, boardingStation: "Bellevue"))
        XCTAssertFalse(southBellevueState.isConfirmedUpstream(at: now, boardingStation: "South Bellevue"))
    }

    func testRealSymphonyTrajectoryFixesUpstreamETAKeepsTrainUntilBoardingAndDropsAfterDeparture() throws {
        // Replays real captured OneBusAway Puget Sound payloads for Northbound 2 Line train 40_648.436632
        // queried at Symphony Station (40_565):
        //
        // Snapshot 1 (T=0s): Train physically at Pioneer Square (657.7m away, stopsAway=1), yet OBA's
        // raw predictedArrivalTime at Symphony is only +14.4s in the future!
        let t0Ms: Int64 = 1_796_681_038_551
        let t0 = Date(timeIntervalSince1970: TimeInterval(t0Ms) / 1_000)
        let snap1AtPioneerSquare = Arrival(
            tripID: "40_LLR_2LINE_3064",
            routeShortName: "2 Line",
            tripHeadsign: "Lynnwood City Center",
            stopID: "40_565",
            vehicleID: "40_648.436632",
            numberOfStopsAway: 1,
            distanceFromStopMeters: 657.75,
            scheduledArrivalTimeMs: 1_796_681_070_000,
            predictedArrivalTimeMs: 1_796_681_053_000,
            scheduledDepartureTimeMs: 1_796_681_100_000,
            predictedDepartureTimeMs: 1_796_681_083_000,
            status: "default",
            tripStatus: TripStatus(
                closestStopID: "40_532",
                closestStopTimeOffset: 0,
                nextStopID: "40_532",
                nextStopTimeOffset: 0,
                scheduleDeviation: -17,
                lastUpdateTimeMs: 1_796_681_022_000,
                lastLocationUpdateTimeMs: 1_796_681_022_000,
                lastKnownLocation: .init(lat: 47.603367, lon: -122.331863),
                position: .init(lat: 47.603157, lon: -122.331694),
                phase: "in_progress",
                status: "SCHEDULED"
            )
        )

        // Physics floor shifts Symphony arrival from OBA's premature +14.4s to ~+38.5s ("1m")
        // and keeps the train visible even 20s later (when raw predictedArrivalTime would have expired!).
        let adjustedDeltaAtT0 = Double(snap1AtPioneerSquare.effectiveArrivalTimeMs - t0Ms) / 1_000.0
        XCTAssertGreaterThan(adjustedDeltaAtT0, 30.0)
        XCTAssertEqual(snap1AtPioneerSquare.estimatedLocationText(now: t0), "Boarding at Pioneer Square Station")
        XCTAssertEqual(snap1AtPioneerSquare.relativeMinutesText(now: t0), "1m")
        XCTAssertEqual(
            TransitAPI.sanitizedArrivals([snap1AtPioneerSquare], method: .allRail, now: t0.addingTimeInterval(20)).count,
            1,
            "Train must not vanish 20s later while still traveling from Pioneer Square to Symphony"
        )

        // Snapshot 2 (T=+28s): Train just left Pioneer Square into the tunnel (`numberOfStopsAway == 0`,
        // `nextStop == 40_565` Symphony, `closestStop == 40_532` Pioneer Square, `distanceFromStop == 548.1m`).
        // Must report `In transit Pioneer Square Station -> Symphony Station` (NEVER prematurely `Boarding at Symphony`)!
        let t28Ms: Int64 = 1_796_681_066_201
        let t28 = Date(timeIntervalSince1970: TimeInterval(t28Ms) / 1_000)
        let snap2InTunnel = Arrival(
            tripID: "40_LLR_2LINE_3064",
            routeShortName: "2 Line",
            tripHeadsign: "Lynnwood City Center",
            stopID: "40_565",
            vehicleID: "40_648.436632",
            numberOfStopsAway: 0,
            distanceFromStopMeters: 548.12,
            scheduledArrivalTimeMs: 1_796_681_070_000,
            predictedArrivalTimeMs: 1_796_681_068_000,
            scheduledDepartureTimeMs: 1_796_681_100_000,
            predictedDepartureTimeMs: 1_796_681_098_000,
            status: "default",
            tripStatus: TripStatus(
                closestStopID: "40_532",
                closestStopTimeOffset: -5,
                nextStopID: "40_565",
                nextStopTimeOffset: 25,
                scheduleDeviation: -2,
                lastUpdateTimeMs: 1_796_681_043_000,
                lastLocationUpdateTimeMs: 1_796_681_043_000,
                lastKnownLocation: .init(lat: 47.603367, lon: -122.331863),
                position: .init(lat: 47.604004, lon: -122.332441),
                phase: "in_progress",
                status: "SCHEDULED"
            )
        )
        XCTAssertEqual(
            snap2InTunnel.estimatedLocationText(now: t28),
            "In transit Pioneer Square Station -> Symphony Station"
        )
        XCTAssertEqual(TransitAPI.sanitizedArrivals([snap2InTunnel], method: .allRail, now: t28).count, 1)

        // Snapshot 3 (T=+49s): Train physically arrives and is BOARDING at Symphony (`lastKnownLocation` = Symphony
        // platform, `predictedArrivalTime` = -10.9s ago, `predictedDepartureTime` = +19.1s remaining), even though
        // OBA's synthetic `nextStop` prematurely jumped to Westlake (`40_1121`) with `numberOfStopsAway = -1`!
        let t49Ms: Int64 = 1_796_681_087_938
        let t49 = Date(timeIntervalSince1970: TimeInterval(t49Ms) / 1_000)
        let snap3BoardingAtSymphony = Arrival(
            tripID: "40_LLR_2LINE_3064",
            routeShortName: "2 Line",
            tripHeadsign: "Lynnwood City Center",
            stopID: "40_565",
            vehicleID: "40_648.436632",
            numberOfStopsAway: -1,
            distanceFromStopMeters: -362.98,
            scheduledArrivalTimeMs: 1_796_681_070_000,
            predictedArrivalTimeMs: 1_796_681_077_000,
            scheduledDepartureTimeMs: 1_796_681_100_000,
            predictedDepartureTimeMs: 1_796_681_107_000,
            status: "default",
            tripStatus: TripStatus(
                closestStopID: "40_1121",
                closestStopTimeOffset: 29,
                nextStopID: "40_1121",
                nextStopTimeOffset: 29,
                scheduleDeviation: -84,
                lastUpdateTimeMs: 1_796_681_077_000,
                lastLocationUpdateTimeMs: 1_796_681_077_000,
                lastKnownLocation: .init(lat: 47.607185, lon: -122.335381),
                position: .init(lat: 47.611043, lon: -122.337841),
                phase: "in_progress",
                status: "SCHEDULED"
            )
        )
        let boardWhileBoarding = TransitAPI.sanitizedArrivals([snap3BoardingAtSymphony], method: .allRail, now: t49)
        XCTAssertEqual(boardWhileBoarding.count, 1, "Train MUST remain on Home screen while boarding at Symphony")
        XCTAssertEqual(snap3BoardingAtSymphony.estimatedLocationText(now: t49), "Boarding at Symphony Station")
        XCTAssertEqual(snap3BoardingAtSymphony.relativeMinutesText(now: t49), "Arriving")

        // Snapshot 4 (T=+90s): Once the boarding departure window at Symphony has completed, the train leaves the board.
        let t90 = t49.addingTimeInterval(40)
        XCTAssertTrue(
            TransitAPI.sanitizedArrivals([snap3BoardingAtSymphony], method: .allRail, now: t90).isEmpty,
            "Train should leave the board once its Symphony boarding departure window finishes"
        )

        // Snapshot 5 (Real 4:50 PM edge case): Train just tripped Symphony's entry circuit 13.7s ago, while OBA
        // froze `predictedDepartureTime` at -39.7s in the past — recent platform entry circuit keeps it BOARDING
        // at Symphony until dwell completes or the exit circuit (+42m north of platform) trips!
        let t450Ms: Int64 = 1_796_683_836_739
        let t450 = Date(timeIntervalSince1970: TimeInterval(t450Ms) / 1_000)
        let frozenDepartureButAtPlatform = Arrival(
            tripID: "40_LLR_2LINE_3069",
            routeShortName: "2 Line",
            tripHeadsign: "Lynnwood City Center",
            stopID: "40_565",
            vehicleID: "40_648.333042",
            numberOfStopsAway: -1,
            distanceFromStopMeters: -511.74,
            scheduledArrivalTimeMs: 1_796_683_770_000,
            predictedArrivalTimeMs: 1_796_683_767_000,
            scheduledDepartureTimeMs: 1_796_683_800_000,
            predictedDepartureTimeMs: 1_796_683_797_000,
            status: "default",
            tripStatus: TripStatus(
                closestStopID: "40_1121",
                closestStopTimeOffset: 4,
                nextStopID: "40_1121",
                nextStopTimeOffset: 4,
                scheduleDeviation: -63,
                lastUpdateTimeMs: 1_796_683_823_000,
                lastLocationUpdateTimeMs: 1_796_683_823_000,
                lastKnownLocation: .init(lat: 47.607185, lon: -122.335381),
                position: .init(lat: 47.611761, lon: -122.336169),
                phase: "in_progress",
                status: "SCHEDULED"
            )
        )
        XCTAssertEqual(
            TransitAPI.sanitizedArrivals([frozenDepartureButAtPlatform], method: .allRail, now: t450).count,
            1
        )
        XCTAssertEqual(frozenDepartureButAtPlatform.estimatedLocationText(now: t450), "Boarding at Symphony Station")
        XCTAssertEqual(frozenDepartureButAtPlatform.relativeMinutesText(now: t450), "Arriving")

        // Once the train trips Symphony's downstream exit circuit (47.608654, -122.336700 -> +42m north toward Westlake),
        // it immediately clears from the Symphony board even if `lastLocationUpdateTime` was < 28s ago!
        let exitedNorthOfSymphony = Arrival(
            tripID: "40_LLR_2LINE_3065",
            routeShortName: "2 Line",
            tripHeadsign: "Lynnwood City Center",
            stopID: "40_565",
            vehicleID: "40_646.763462",
            numberOfStopsAway: -2,
            distanceFromStopMeters: -604.77,
            scheduledArrivalTimeMs: 1_796_681_670_000,
            predictedArrivalTimeMs: 1_796_681_788_000,
            scheduledDepartureTimeMs: 1_796_681_700_000,
            predictedDepartureTimeMs: 1_796_681_855_000,
            status: "default",
            tripStatus: TripStatus(
                closestStopID: "40_1121",
                closestStopTimeOffset: -6,
                nextStopID: "40_99603",
                nextStopTimeOffset: 144,
                scheduleDeviation: 65,
                lastUpdateTimeMs: 1_796_681_891_000,
                lastLocationUpdateTimeMs: 1_796_681_895_000,
                lastKnownLocation: .init(lat: 47.608654, lon: -122.336700),
                position: .init(lat: 47.612216, lon: -122.335127),
                phase: "in_progress",
                status: "SCHEDULED"
            )
        )
        let tExited = Date(timeIntervalSince1970: 1_796_681_909.294)
        XCTAssertTrue(TransitAPI.sanitizedArrivals([exitedNorthOfSymphony], method: .allRail, now: tExited).isEmpty)
    }

    func testWatchTimerEnforcesPriorStationAndFinalLegHardFloorsWithoutUpwardSawtoothJumps() throws {
        let now = Date(timeIntervalSince1970: 1_796_685_000)
        let nowMs = Int64(now.timeIntervalSince1970 * 1_000)
        let bogusTwentySecOutMs = nowMs + 20_000

        // 1. Stage A (Before reaching Pioneer Square — the station prior to Symphony):
        // Hard floor MUST be strictly >= 60s (67s = 22s Pioneer Sq dwell + 45s Pioneer Sq -> Symphony transit),
        // and Watch departure notification must NOT drop below 1 minute!
        let beforePriorStation = Arrival(
            tripID: "40_LLR_1LINE_9001",
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            stopID: "40_565", // Symphony Northbound
            numberOfStopsAway: 1,
            scheduledArrivalTimeMs: bogusTwentySecOutMs,
            predictedArrivalTimeMs: bogusTwentySecOutMs,
            status: "On time",
            tripStatus: TripStatus(
                closestStopID: "40_621", // Intl District
                nextStopID: "40_532",    // Approaching Pioneer Square
                nextStopTimeOffset: 28,
                lastUpdateTimeMs: nowMs,
                phase: "in_progress"
            )
        )

        XCTAssertEqual(beforePriorStation.finalLegTransitSeconds(), 45)
        let stageAFloor = beforePriorStation.minimumStageRemainingSeconds(now: now)
        XCTAssertGreaterThanOrEqual(stageAFloor, 60)
        XCTAssertEqual(stageAFloor, 67)
        XCTAssertGreaterThanOrEqual(beforePriorStation.clampedArrivalDate(now: now).timeIntervalSince(now), 67)
        XCTAssertNotNil(
            TripWatchStore.makeDepartureNotificationPlan(
                headerTitle: "1 Line to Lynnwood",
                boardingStationName: "Symphony Station",
                lineLabel: "1 Line",
                arrival: beforePriorStation,
                leadMinutes: 5,
                now: now
            ),
            "Watch departure notification must not drop below 1 minute before train reaches the prior station"
        )

        // 2. Stage B (At Pioneer Square, dwelling < 22s — before crossing the departure threshold to Symphony):
        // Hard floor MUST equal the 45-second Pioneer Square -> Symphony transit time ("0:45").
        let atPioneerSquare = Arrival(
            tripID: "40_LLR_1LINE_9001",
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            stopID: "40_565",
            numberOfStopsAway: 1,
            distanceFromStopMeters: 657.7,
            scheduledArrivalTimeMs: bogusTwentySecOutMs,
            predictedArrivalTimeMs: bogusTwentySecOutMs,
            status: "On time",
            tripStatus: TripStatus(
                closestStopID: "40_532",
                nextStopID: "40_532",
                nextStopTimeOffset: 0,
                lastUpdateTimeMs: nowMs - 8_000,
                lastLocationUpdateTimeMs: nowMs - 8_000,
                lastKnownLocation: .init(lat: 47.603367, lon: -122.331863),
                phase: "in_progress"
            )
        )
        let stageBFloor = atPioneerSquare.minimumStageRemainingSeconds(now: now)
        XCTAssertEqual(stageBFloor, 45)
        XCTAssertEqual(TransitActivityAttributes.ContentState.formattedFloorCountdown(seconds: stageBFloor), "0:45")
        XCTAssertGreaterThanOrEqual(atPioneerSquare.clampedArrivalDate(now: now).timeIntervalSince(now), 45)

        // 3. Stage C (Threshold crossed — > 22s elapsed at Pioneer Square and OBA advanced `nextStop` to Symphony):
        // Hard floor releases to 0s so the Watch timer counts smoothly down to arrival.
        let onFinalTunnelLeg = Arrival(
            tripID: "40_LLR_1LINE_9001",
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            stopID: "40_565",
            numberOfStopsAway: 0,
            distanceFromStopMeters: 420.0,
            scheduledArrivalTimeMs: nowMs + 30_000,
            predictedArrivalTimeMs: nowMs + 30_000,
            status: "On time",
            tripStatus: TripStatus(
                closestStopID: "40_532",
                nextStopID: "40_565",
                nextStopTimeOffset: 24,
                lastUpdateTimeMs: nowMs - 24_000,
                lastLocationUpdateTimeMs: nowMs - 24_000,
                lastKnownLocation: .init(lat: 47.603367, lon: -122.331863),
                phase: "in_progress"
            )
        )
        XCTAssertEqual(onFinalTunnelLeg.minimumStageRemainingSeconds(now: now), 0)

        // 4. Anti-Sawtooth Stabilization: minor +14s upward OBA jitter is ignored (no upward timer jump),
        // while a genuine +35s operational delay recalibrates cleanly.
        let baseDate = now.addingTimeInterval(150) // 2:30 out
        let jitteryPoll = Arrival(
            tripID: "40_LLR_1LINE_9002",
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            stopID: "40_565",
            numberOfStopsAway: 2,
            scheduledArrivalTimeMs: Int64(baseDate.addingTimeInterval(14).timeIntervalSince1970 * 1_000),
            predictedArrivalTimeMs: Int64(baseDate.addingTimeInterval(14).timeIntervalSince1970 * 1_000),
            status: "On time",
            tripStatus: TripStatus(
                closestStopID: "40_99260",
                nextStopID: "40_621",
                nextStopTimeOffset: 40,
                lastUpdateTimeMs: nowMs,
                phase: "in_progress"
            )
        )
        let stabilizedJitter = LiveActivityManager.stabilizedWatchTiming(
            for: jitteryPoll,
            previousArrivalDate: baseDate,
            now: now
        )
        XCTAssertEqual(
            stabilizedJitter.arrivalDate,
            baseDate,
            "Minor < 25s upward OBA jitter must not make the Watch timer jump backward/upward"
        )

        let majorDelayPoll = Arrival(
            tripID: "40_LLR_1LINE_9002",
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            stopID: "40_565",
            numberOfStopsAway: 2,
            scheduledArrivalTimeMs: Int64(baseDate.addingTimeInterval(40).timeIntervalSince1970 * 1_000),
            predictedArrivalTimeMs: Int64(baseDate.addingTimeInterval(40).timeIntervalSince1970 * 1_000),
            status: "Delayed",
            tripStatus: TripStatus(
                closestStopID: "40_99260",
                nextStopID: "40_621",
                nextStopTimeOffset: 80,
                lastUpdateTimeMs: nowMs,
                phase: "in_progress"
            )
        )
        let stabilizedMajorDelay = LiveActivityManager.stabilizedWatchTiming(
            for: majorDelayPoll,
            previousArrivalDate: baseDate,
            now: now
        )
        XCTAssertEqual(stabilizedMajorDelay.arrivalDate, baseDate.addingTimeInterval(40))
    }

    @MainActor
    func testPendingLocalAvatarSurvivesMissingOrStaleRemoteListenerCallbacks() async throws {
        let suiteName = "SoundlyTests.PendingAvatarGuard.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempBaseDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SoundlyPendingAvatar-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempBaseDir) }

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 300))
        let newImage = renderer.image { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 300, height: 300))
        }
        let newBase64 = try XCTUnwrap(AvatarImageHelper.makeCompressedBase64(from: newImage))
        let user = AuthUser(uid: "pending-avatar-user", email: "rider@soundly.app", displayName: "Rider", isEmailVerified: true)

        // Simulate picking a photo whose cloud upload hasn't completed yet (or rolled back while offline)
        let syncService = UserProfileSyncService()
        syncService.activateLocalSession(for: user, in: defaults, avatarBaseDirectory: tempBaseDir)
        UserProfileSyncService.setPendingAvatarUpload(true, forUID: user.uid, in: defaults)
        AvatarImageHelper.saveLocalAvatarBase64(newBase64, forUID: user.uid, baseDirectory: tempBaseDir)
        syncService.activateLocalSession(for: user, in: defaults, avatarBaseDirectory: tempBaseDir)
        XCTAssertEqual(syncService.currentAvatarBase64, newBase64)

        // 1. `!snapshot.exists` from Firestore listener must NOT wipe the unsynced local avatar
        XCTAssertFalse(
            syncService.shouldApplyIncomingRemoteAvatar(
                remoteExists: false,
                remoteBase64: "",
                hasPendingLocalWrites: false,
                forUID: user.uid,
                in: defaults
            )
        )
        XCTAssertTrue(UserProfileSyncService.hasPendingAvatarUpload(forUID: user.uid, in: defaults))
        XCTAssertEqual(
            AvatarImageHelper.loadLocalAvatarBase64(forUID: user.uid, baseDirectory: tempBaseDir),
            newBase64
        )

        // 2. Stale older remote avatar must NOT overwrite the newer pending local photo
        XCTAssertFalse(
            syncService.shouldApplyIncomingRemoteAvatar(
                remoteExists: true,
                remoteBase64: "older-avatar-b64",
                hasPendingLocalWrites: false,
                forUID: user.uid,
                in: defaults
            )
        )
        XCTAssertTrue(UserProfileSyncService.hasPendingAvatarUpload(forUID: user.uid, in: defaults))

        // 3. Matching remote echo confirms upload and clears the pending flag
        XCTAssertFalse(
            syncService.shouldApplyIncomingRemoteAvatar(
                remoteExists: true,
                remoteBase64: newBase64,
                hasPendingLocalWrites: false,
                forUID: user.uid,
                in: defaults
            )
        )
        XCTAssertFalse(UserProfileSyncService.hasPendingAvatarUpload(forUID: user.uid, in: defaults))

        // 4. Subsequent genuine remote update from another device is accepted
        XCTAssertTrue(
            syncService.shouldApplyIncomingRemoteAvatar(
                remoteExists: true,
                remoteBase64: "external-device-avatar",
                hasPendingLocalWrites: false,
                forUID: user.uid,
                in: defaults
            )
        )

        // 5. Pending local deletion blocks stale remote resurrection until server confirms `!remoteExists`
        UserProfileSyncService.setPendingAvatarDelete(true, forUID: user.uid, in: defaults)
        XCTAssertFalse(
            syncService.shouldApplyIncomingRemoteAvatar(
                remoteExists: true,
                remoteBase64: newBase64,
                hasPendingLocalWrites: false,
                forUID: user.uid,
                in: defaults
            )
        )
        XCTAssertTrue(UserProfileSyncService.hasPendingAvatarDelete(forUID: user.uid, in: defaults))

        XCTAssertFalse(
            syncService.shouldApplyIncomingRemoteAvatar(
                remoteExists: false,
                remoteBase64: "",
                hasPendingLocalWrites: false,
                forUID: user.uid,
                in: defaults
            )
        )
        XCTAssertFalse(UserProfileSyncService.hasPendingAvatarDelete(forUID: user.uid, in: defaults))
    }

    @MainActor
    func testAvatarImageHelperDecodesHEICAndStandardDataViaImageIO() throws {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 640, height: 480))
        let sourceUIImage = renderer.image { ctx in
            UIColor.systemIndigo.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 640, height: 480))
        }
        let cgImage = try XCTUnwrap(sourceUIImage.cgImage)

        let mutableData = NSMutableData()
        if let heicDestination = CGImageDestinationCreateWithData(
            mutableData,
            UTType.heic.identifier as CFString,
            1,
            nil
        ) {
            CGImageDestinationAddImage(heicDestination, cgImage, nil)
            if CGImageDestinationFinalize(heicDestination) {
                let compressedFromHEIC = try XCTUnwrap(AvatarImageHelper.makeCompressedBase64(from: mutableData as Data))
                XCTAssertLessThanOrEqual(compressedFromHEIC.count, AvatarImageHelper.maxBase64Length)
                let decoded = try XCTUnwrap(AvatarImageHelper.decodeImage(from: compressedFromHEIC))
                XCTAssertEqual(decoded.size.width, AvatarImageHelper.targetDimension, accuracy: 1.0)
                XCTAssertEqual(decoded.size.height, AvatarImageHelper.targetDimension, accuracy: 1.0)
            }
        }

        let pngData = try XCTUnwrap(sourceUIImage.pngData())
        let compressedFromPNG = try XCTUnwrap(AvatarImageHelper.makeCompressedBase64(from: pngData))
        XCTAssertLessThanOrEqual(compressedFromPNG.count, AvatarImageHelper.maxBase64Length)
        let decodedPNG = try XCTUnwrap(AvatarImageHelper.decodeImage(from: compressedFromPNG))
        XCTAssertEqual(decodedPNG.size.width, AvatarImageHelper.targetDimension, accuracy: 1.0)
        XCTAssertEqual(decodedPNG.size.height, AvatarImageHelper.targetDimension, accuracy: 1.0)

        // Verify file-URL downsampling path used by FileRepresentation(importedContentType: .image)
        let tempImageURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("SoundlyAvatarFileRep-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tempImageURL) }
        try pngData.write(to: tempImageURL, options: [.atomic])

        let compressedFromFileURL = try XCTUnwrap(AvatarImageHelper.makeCompressedBase64(fromFileURL: tempImageURL))
        XCTAssertLessThanOrEqual(compressedFromFileURL.count, AvatarImageHelper.maxBase64Length)
        let decodedFileImg = try XCTUnwrap(AvatarImageHelper.decodeImage(from: compressedFromFileURL))
        XCTAssertEqual(decodedFileImg.size.width, AvatarImageHelper.targetDimension, accuracy: 1.0)
        XCTAssertEqual(decodedFileImg.size.height, AvatarImageHelper.targetDimension, accuracy: 1.0)
    }

    @MainActor
    func testAvatarScopedDefaultsBackupHealsDisplacedDiskFileAndBlocksCacheMissErase() throws {
        let suiteName = "SoundlyTests.AvatarSelfHeal.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempBaseDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SoundlyAvatarSelfHeal-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempBaseDir) }

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 320))
        let image = renderer.image { ctx in
            UIColor.systemGreen.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 320, height: 320))
        }
        let base64 = try XCTUnwrap(AvatarImageHelper.makeCompressedBase64(from: image))
        let uid = "self-heal-rider-uid"

        // Save to both disk and scoped UserDefaults backup
        XCTAssertTrue(
            AvatarImageHelper.saveLocalAvatarBase64(
                base64,
                forUID: uid,
                baseDirectory: tempBaseDir,
                defaults: defaults
            )
        )
        let primaryFileURL = AvatarImageHelper.avatarFileURL(forUID: uid, baseDirectory: tempBaseDir)
        XCTAssertTrue(FileManager.default.fileExists(atPath: primaryFileURL.path))

        // Simulate app container rotation wiping the disk file while App Group UserDefaults survives
        try FileManager.default.removeItem(at: primaryFileURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: primaryFileURL.path))

        let recovered = AvatarImageHelper.loadLocalAvatarBase64(
            forUID: uid,
            baseDirectory: tempBaseDir,
            defaults: defaults
        )
        XCTAssertEqual(recovered, base64)
        // Disk file is automatically restored on read
        XCTAssertTrue(FileManager.default.fileExists(atPath: primaryFileURL.path))

        // Deleting clears both disk file and scoped UserDefaults backup
        AvatarImageHelper.deleteLocalAvatar(forUID: uid, baseDirectory: tempBaseDir, defaults: defaults)
        XCTAssertFalse(FileManager.default.fileExists(atPath: primaryFileURL.path))
        XCTAssertEqual(
            AvatarImageHelper.loadLocalAvatarBase64(forUID: uid, baseDirectory: tempBaseDir, defaults: defaults),
            ""
        )

        // Verify Firestore offline cache miss (`isFromCache: true, remoteExists: false`) never erases a saved photo
        let syncService = UserProfileSyncService()
        XCTAssertFalse(
            syncService.shouldApplyIncomingRemoteAvatar(
                remoteExists: false,
                remoteBase64: "",
                isFromCache: true,
                hasPendingLocalWrites: false,
                forUID: uid,
                in: defaults
            )
        )
        // Authoritative server deletion (`isFromCache: false, remoteExists: false`) with no pending upload is allowed
        XCTAssertTrue(
            syncService.shouldApplyIncomingRemoteAvatar(
                remoteExists: false,
                remoteBase64: "",
                isFromCache: false,
                hasPendingLocalWrites: false,
                forUID: uid,
                in: defaults
            )
        )
    }

    func testTransitAlertCleansHTMLDeduplicatesHeadlineAndExtractsURL() throws {
        let alert = TransitAlert(
            id: "40_alert_1",
            summary: LocalizedStringValue(
                lang: nil,
                value: "Service Alert: 1 Line &amp; 2 Line delays&#39; near&nbsp;SODO"
            ),
            description: LocalizedStringValue(
                lang: "en",
                value: """
                <p>1 Line &amp; 2 Line delays' near SODO.</p>
                <p>Trains are single-tracking through downtown Seattle:</p>
                <ul>
                  <li>Expect 10&ndash;12 min headways</li>
                  <li>Use northbound platform at Pioneer Square</li>
                </ul>
                <p>More info: https://www.soundtransit.org/ride-with-us/service-alerts/link-delay</p>
                """
            ),
            reason: "UNKNOWN_CAUSE",
            consequences: [.init(condition: "SIGNIFICANT_DELAYS")]
        )

        XCTAssertEqual(alert.cleanTitle, "1 Line & 2 Line delays' near SODO")
        XCTAssertNil(alert.formattedReason, "Placeholder UNKNOWN_CAUSE should never surface in the UI")
        XCTAssertEqual(alert.formattedEffect, "Delays")
        XCTAssertEqual(alert.metadataTagText, "Delays")
        XCTAssertEqual(alert.affectedLines, [.line1, .line2])
        XCTAssertEqual(
            alert.resolvedURL?.absoluteString,
            "https://www.soundtransit.org/ride-with-us/service-alerts/link-delay"
        )
        XCTAssertEqual(alert.linkLabelText, "More info on Sound Transit")
        XCTAssertEqual(
            alert.bodyBlocks,
            [
                .paragraph("Trains are single-tracking through downtown Seattle:"),
                .bullet("Expect 10–12 min headways"),
                .bullet("Use northbound platform at Pioneer Square"),
            ]
        )
    }

    func testTransitAlertPromotesHeadlineWhenSummaryMissingAndHumanizesCodes() throws {
        let facilityAlert = TransitAlert(
            id: "40_elevator_1",
            summary: nil,
            description: LocalizedStringValue(
                value: "Westlake Station elevator out of service\n\nUse the Pine St entrance elevator near Macy&#39;s."
            ),
            reason: "TECHNICAL_PROBLEM"
        )

        XCTAssertEqual(facilityAlert.cleanTitle, "Westlake Station elevator out of service")
        XCTAssertEqual(facilityAlert.cleanDescription, "Use the Pine St entrance elevator near Macy's.")
        XCTAssertEqual(facilityAlert.category, .facilityNotice)
        XCTAssertEqual(facilityAlert.formattedReason, "Equipment issue")

        XCTAssertNil(TransitAlert.humanizeCode("OTHER_CAUSE"))
        XCTAssertNil(TransitAlert.humanizeCode(""))
        XCTAssertEqual(TransitAlert.humanizeCode("heavySnowFall"), "Snow / weather")
        XCTAssertEqual(TransitAlert.humanizeCode("POLICE_ACTIVITY"), "Police activity")
        XCTAssertEqual(TransitAlert.humanizeCode("trackInspection"), "Track inspection")

        // Identical summary and description should collapse cleanDescription to nil (no empty disclosure)
        let identicalAlert = TransitAlert(
            id: "40_holiday",
            summary: LocalizedStringValue(value: "Trains operating on a Sunday holiday schedule."),
            description: LocalizedStringValue(value: "Trains operating on a Sunday holiday schedule"),
            reason: "HOLIDAY"
        )
        XCTAssertNil(identicalAlert.cleanDescription)
        XCTAssertFalse(identicalAlert.hasAdditionalDetails)
        XCTAssertEqual(identicalAlert.category, .scheduleAdvisory)
    }

    func testTransitAPIFiltersExpiredAndBusAlertsMergesDuplicatesAndSortsByPriority() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let nowDate = Date()
        let nowMs = Int64(nowDate.timeIntervalSince1970 * 1_000)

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
                  "situationIds": [],
                  "arrivalsAndDepartures": [
                    {
                      "routeShortName": "1 Line",
                      "tripHeadsign": "Lynnwood City Center",
                      "scheduledArrivalTime": \(nowMs + 240000),
                      "predictedArrivalTime": \(nowMs + 240000),
                      "status": "default",
                      "situationIds": ["alert_delay_nb"]
                    }
                  ]
                },
                "references": {
                  "routes": [
                    { "id": "40_100479", "shortName": "1 Line" },
                    { "id": "40_2LINE", "shortName": "2 Line" },
                    { "id": "40_100236", "shortName": "550" }
                  ],
                  "situations": [
                    {
                      "id": "alert_elevator",
                      "summary": { "value": "Westlake Mezzanine escalator out of service" },
                      "reason": "MAINTENANCE"
                    },
                    {
                      "id": "alert_delay_nb",
                      "summary": { "value": "Trains delayed up to 12 minutes due to signal issue" },
                      "description": { "value": "Trains delayed up to 12 minutes due to signal issue.<br/>Crews are on site." },
                      "reason": "SIGNAL_PROBLEM",
                      "allAffects": [{ "routeId": "40_100479" }],
                      "activeWindows": [{ "from": \(nowMs - 3600000), "to": \(nowMs + 3600000) }]
                    },
                    {
                      "id": "alert_delay_sb_dup",
                      "summary": { "value": "Trains delayed up to 12 minutes due to signal issue" },
                      "description": { "value": "Crews are on site." },
                      "reason": "SIGNAL_PROBLEM",
                      "allAffects": [{ "routeId": "40_2LINE" }]
                    },
                    {
                      "id": "alert_bus_only",
                      "summary": { "value": "Route 550 rerouted off Bellevue Way" },
                      "allAffects": [{ "routeId": "40_100236" }]
                    },
                    {
                      "id": "alert_expired",
                      "summary": { "value": "Yesterday's track closure" },
                      "activeWindows": [{ "from": \(nowMs - 86400000), "to": \(nowMs - 3600000) }]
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

        let (_, alerts) = try await api.fetchArrivalsAndAlerts(stopID: "40_1121", method: .allRail)

        // Bus-only (550) and expired alerts are excluded; duplicate NB/SB delay alerts merge; delay sorts ahead of escalator notice.
        XCTAssertEqual(alerts.count, 2)
        XCTAssertEqual(alerts[0].cleanTitle, "Trains delayed up to 12 minutes due to signal issue")
        XCTAssertEqual(alerts[0].cleanDescription, "Crews are on site.")
        XCTAssertEqual(alerts[0].affectedLines, [.line1, .line2])
        XCTAssertEqual(alerts[1].cleanTitle, "Westlake Mezzanine escalator out of service")
        XCTAssertEqual(alerts[1].category, .facilityNotice)
    }

    // MARK: - Feedback, Shake/Screenshot Banner & Watched Train Arrival Accuracy Tests

    @MainActor
    func testFeedbackServiceEnvironmentDefaultsCooldownAndPayloadSerialization() async throws {
        let suiteName = "SoundlyFeedbackTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set("Capitol Hill", forKey: SharedStore.selectedStationIDKey)
        defaults.set("Capitol Hill", forKey: SharedStore.selectedStopNameKey)
        defaults.set(TransitMethod.line1.rawValue, forKey: SharedStore.selectedTransitMethodKey)

        var capturedPayloads: [FeedbackSubmissionPayload] = []
        let testFlightService = FeedbackService(
            defaults: defaults,
            environment: .testFlight,
            observeSystemEvents: false,
            submitHandler: { payload in
                capturedPayloads.append(payload)
            }
        )
        let appStoreService = FeedbackService(
            defaults: defaults,
            environment: .appStore,
            observeSystemEvents: false
        )

        // Shake & screenshot prompt defaults ON in TestFlight/Debug and OFF in App Store
        XCTAssertTrue(testFlightService.isShakeAndScreenshotPromptEnabled)
        XCTAssertFalse(appStoreService.isShakeAndScreenshotPromptEnabled)

        let baseNow = Date(timeIntervalSince1970: 1_790_000_000)
        testFlightService.handleCaptureTrigger(entryPoint: .shakeBanner, now: baseNow, autoDismiss: false)
        XCTAssertEqual(testFlightService.activeCaptureBannerEntryPoint, .shakeBanner)

        // Cooldown suppresses back-to-back shake/screenshot triggers within 12s
        testFlightService.dismissCaptureBanner()
        testFlightService.handleCaptureTrigger(
            entryPoint: .screenshotBanner,
            now: baseNow.addingTimeInterval(4),
            autoDismiss: false
        )
        XCTAssertNil(testFlightService.activeCaptureBannerEntryPoint)

        // After cooldown expires, screenshot trigger displays banner, and opening sheet clears banner
        testFlightService.handleCaptureTrigger(
            entryPoint: .screenshotBanner,
            now: baseNow.addingTimeInterval(15),
            autoDismiss: false
        )
        XCTAssertEqual(testFlightService.activeCaptureBannerEntryPoint, .screenshotBanner)

        testFlightService.presentFeedbackSheet(category: .bug, entryPoint: .screenshotBanner)
        XCTAssertNil(testFlightService.activeCaptureBannerEntryPoint)
        XCTAssertEqual(testFlightService.presentedDraft?.entryPoint, .screenshotBanner)

        // Manual bug report requires a non-empty message
        do {
            try await testFlightService.submit(
                uid: "uid_tester_1",
                category: .bug,
                topic: "Widget Sync",
                message: "   ",
                entryPoint: .settingsCard,
                includeDiagnostics: true,
                isPro: true
            )
            XCTFail("Expected emptyMessage error for manual bug report")
        } catch let error as FeedbackSubmissionError {
            XCTAssertEqual(error, .emptyMessage)
        }

        // Valid submission with diagnostics attaches privacy-safe context and matches Firestore schema keys
        testFlightService.recordApiStaleFallback(reason: "HTTP 504")
        try await testFlightService.submit(
            uid: "uid_tester_1",
            category: .bug,
            topic: "Widget Sync",
            message: "Home Screen widget lagged behind app.",
            entryPoint: .settingsCard,
            includeDiagnostics: true,
            isPro: true
        )
        XCTAssertEqual(capturedPayloads.count, 1)

        let firstFields = capturedPayloads[0].toFirestoreFields(createdAtValue: "SERVER_TS")
        XCTAssertEqual(firstFields["uid"] as? String, "uid_tester_1")
        XCTAssertEqual(firstFields["category"] as? String, "bug")
        XCTAssertEqual(firstFields["environment"] as? String, "testflight")
        XCTAssertEqual(firstFields["includeDiagnostics"] as? Bool, true)
        let diagMap = try XCTUnwrap(firstFields["diagnostics"] as? [String: Any])
        XCTAssertEqual(diagMap["isPro"] as? Bool, true)
        XCTAssertEqual(diagMap["selectedStationName"] as? String, "Capitol Hill")
        XCTAssertEqual(diagMap["transitFilter"] as? String, "1 Line")
        XCTAssertEqual(diagMap["lastApiStatus"] as? String, "stale_fallback: HTTP 504")

        // When includeDiagnostics is false, diagnostics map must be omitted completely
        try await testFlightService.submit(
            uid: "uid_tester_1",
            category: .feature,
            topic: "Widget Style",
            message: "Add compact 2-row widget option.",
            entryPoint: .settingsCard,
            includeDiagnostics: false,
            isPro: false
        )
        let secondFields = capturedPayloads[1].toFirestoreFields(createdAtValue: "SERVER_TS")
        XCTAssertEqual(secondFields["includeDiagnostics"] as? Bool, false)
        XCTAssertNil(secondFields["diagnostics"])
    }

    @MainActor
    func testWatchedTrainArrivalAccuracyPromptLifecycleDeduplicationAndBackgroundPersistence() async throws {
        let suiteName = "SoundlyWatchFeedbackTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = TripWatchStore(
            performSystemSideEffects: false,
            defaults: defaults,
            persistArrivalFeedbackState: true
        )

        let startNow = Date.now
        let arrivalDate = startNow.addingTimeInterval(6 * 60)
        let arrivalMs = Int64(arrivalDate.timeIntervalSince1970 * 1_000)

        // 1. Train initially approaching Capitol Hill Station (currently upstream at Westlake Station)
        let approachingTrain = Arrival(
            tripID: "trip-accuracy-101",
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            stopID: "40_99603",
            vehicleID: "214",
            numberOfStopsAway: 1,
            scheduledArrivalTimeMs: arrivalMs - 30_000,
            predictedArrivalTimeMs: arrivalMs,
            status: "On time",
            tripStatus: TripStatus(
                activeTripID: "trip-accuracy-101",
                closestStopID: "40_1121",
                nextStopID: "40_99603",
                phase: "IN_PROGRESS"
            )
        )
        XCTAssertFalse(approachingTrain.isShowingBoarding(atStationNamed: "Capitol Hill Station", now: startNow))

        store.toggleHomeWatch(arrival: approachingTrain, stationName: "Capitol Hill Station", isPro: true)
        XCTAssertNotNil(store.activeWatch)
        XCTAssertNil(store.activeWatch?.boardingObservedAt)
        XCTAssertNil(store.pendingArrivalFeedback)

        // 2. Even AFTER predicted `arrivalDate` passes, if train is STILL in transit (or boarding at upstream Westlake),
        // it must NEVER prompt before showing 'Boarding' at Capitol Hill Station!
        let delayedPastEtaNow = arrivalDate.addingTimeInterval(45)
        let upstreamBoardingTrain = Arrival(
            tripID: "trip-accuracy-101",
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            stopID: "40_99603",
            vehicleID: "214",
            numberOfStopsAway: 1,
            scheduledArrivalTimeMs: arrivalMs - 30_000,
            predictedArrivalTimeMs: arrivalMs + 60_000,
            status: "Delayed",
            tripStatus: TripStatus(
                activeTripID: "trip-accuracy-101",
                closestStopID: "40_1121",
                nextStopID: "40_1121",
                phase: "STOPPED_AT"
            )
        )
        XCTAssertTrue(upstreamBoardingTrain.isShowingBoarding(atStationNamed: "Westlake Station", now: delayedPastEtaNow))
        XCTAssertFalse(upstreamBoardingTrain.isShowingBoarding(atStationNamed: "Capitol Hill Station", now: delayedPastEtaNow))

        store.reconcileHome(
            arrivals: [upstreamBoardingTrain],
            stationName: "Capitol Hill Station",
            selectedMethod: .line1,
            isPro: true,
            now: delayedPastEtaNow
        )
        store.evaluateArrivalPromptIfArrived(now: delayedPastEtaNow)
        XCTAssertNil(store.activeWatch?.boardingObservedAt)
        XCTAssertNil(store.pendingArrivalFeedback)

        // 3. Manual cancellation before showing 'Boarding' at Capitol Hill clears snapshot and never prompts
        store.cancelActiveWatch()
        store.evaluateArrivalPromptIfArrived(now: delayedPastEtaNow.addingTimeInterval(60))
        XCTAssertNil(store.pendingArrivalFeedback)

        // 4. Re-watch train; now train physically arrives and shows "Boarding at Capitol Hill Station"
        store.toggleHomeWatch(arrival: approachingTrain, stationName: "Capitol Hill Station", isPro: true)
        let boardingStartNow = arrivalDate.addingTimeInterval(65)
        let boardingStartMs = Int64(boardingStartNow.timeIntervalSince1970 * 1_000)
        let boardingAtTargetTrain = Arrival(
            tripID: "trip-accuracy-101",
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            stopID: "40_99603",
            vehicleID: "214",
            numberOfStopsAway: 0,
            scheduledArrivalTimeMs: arrivalMs - 30_000,
            predictedArrivalTimeMs: boardingStartMs,
            predictedDepartureTimeMs: boardingStartMs + 25_000,
            status: "Arriving",
            tripStatus: TripStatus(
                activeTripID: "trip-accuracy-101",
                closestStopID: "40_99603",
                nextStopID: "40_99603",
                lastUpdateTimeMs: boardingStartMs,
                lastLocationUpdateTimeMs: boardingStartMs,
                lastKnownLocation: .init(lat: 47.619621, lon: -122.320038),
                phase: "STOPPED_AT"
            )
        )
        XCTAssertTrue(boardingAtTargetTrain.isShowingBoarding(atStationNamed: "Capitol Hill Station", now: boardingStartNow))

        // At T = 0s of showing 'Boarding', boardingObservedAt is recorded, and prompt waits until AFTER boarding
        store.reconcileHome(
            arrivals: [boardingAtTargetTrain],
            stationName: "Capitol Hill Station",
            selectedMethod: .line1,
            isPro: true,
            now: boardingStartNow
        )
        XCTAssertNotNil(store.activeWatch?.boardingObservedAt)
        XCTAssertNil(store.pendingArrivalFeedback)

        // 5. Once train finishes 'Boarding' at Capitol Hill and departs the board, prompt triggers immediately!
        let departedNow = boardingStartNow.addingTimeInterval(18)
        store.reconcileHome(
            arrivals: [],
            stationName: "Capitol Hill Station",
            selectedMethod: .line1,
            isPro: true,
            now: departedNow
        )

        let prompt = try XCTUnwrap(store.pendingArrivalFeedback)
        XCTAssertEqual(prompt.displayStationName, "Capitol Hill Station")
        XCTAssertEqual(prompt.lineLabel, "1 Line")
        XCTAssertEqual(prompt.tripID, "trip-accuracy-101")
        XCTAssertTrue(prompt.isRealtimePredicted)

        store.markArrivalFeedbackSubmitted(rating: .late, autoDismissAfterSeconds: nil)
        XCTAssertEqual(store.submittedArrivalFeedbackRating, .late)
        store.dismissArrivalFeedbackPrompt()
        XCTAssertNil(store.pendingArrivalFeedback)

        // Same watched train never re-prompts after dismissal/submission
        store.evaluateArrivalPromptIfArrived(now: departedNow.addingTimeInterval(30))
        XCTAssertNil(store.pendingArrivalFeedback)

        // 6. Saved Route watch: relaunching app WITHOUT observing 'Boarding' must NOT prompt;
        // relaunching AFTER observing 'Boarding' at Bellevue Downtown DOES prompt!
        let bellevuePair = try XCTUnwrap(TransitStation.stationPair(id: "Bellevue Downtown"))
        let bellevueStop = bellevuePair.northboundStop
        let route = SavedRoute(
            id: "route-commute",
            name: "Eastside Commute",
            transitMethod: .line2,
            originStationID: "Bellevue Downtown",
            destinationStationID: "Redmond Technology"
        )
        let secondArrivalDate = startNow.addingTimeInterval(12 * 60)
        let secondMs = Int64(secondArrivalDate.timeIntervalSince1970 * 1_000)
        let unboardedRouteTrain = Arrival(
            tripID: "trip-line2-505",
            routeShortName: "2 Line",
            tripHeadsign: "Downtown Redmond",
            stopID: bellevueStop.stopID,
            numberOfStopsAway: 2,
            scheduledArrivalTimeMs: secondMs,
            predictedArrivalTimeMs: secondMs,
            status: "On time",
            tripStatus: TripStatus(
                activeTripID: "trip-line2-505",
                closestStopID: "40_1121",
                nextStopID: bellevueStop.stopID,
                phase: "IN_PROGRESS"
            )
        )

        store.toggleSavedRouteWatch(arrival: unboardedRouteTrain, route: route, rideMinutes: 9, isPro: true)

        // Simulate app relaunch 3 min past ETA when 'Boarding' was NEVER observed -> must NOT prompt
        let unboardedRelaunchStore = TripWatchStore(
            performSystemSideEffects: false,
            defaults: defaults,
            persistArrivalFeedbackState: true
        )
        unboardedRelaunchStore.evaluateArrivalPromptIfArrived(now: secondArrivalDate.addingTimeInterval(3 * 60))
        XCTAssertNil(unboardedRelaunchStore.pendingArrivalFeedback)

        // Now LiveActivity / SavedRoute telemetry observes 'Boarding' at Bellevue Downtown before backgrounding
        let bellevueBoardingTrain = Arrival(
            tripID: "trip-line2-505",
            routeShortName: "2 Line",
            tripHeadsign: "Downtown Redmond",
            stopID: bellevueStop.stopID,
            numberOfStopsAway: 0,
            scheduledArrivalTimeMs: secondMs,
            predictedArrivalTimeMs: secondMs,
            predictedDepartureTimeMs: secondMs + 25_000,
            status: "Arriving",
            tripStatus: TripStatus(
                activeTripID: "trip-line2-505",
                closestStopID: bellevueStop.stopID,
                nextStopID: bellevueStop.stopID,
                lastUpdateTimeMs: secondMs,
                phase: "STOPPED_AT"
            )
        )
        XCTAssertTrue(bellevueBoardingTrain.isShowingBoarding(atStationNamed: "Bellevue Downtown", now: secondArrivalDate))
        store.ingestLiveTelemetry(arrival: bellevueBoardingTrain, stationName: "Bellevue Downtown", now: secondArrivalDate)
        XCTAssertNotNil(store.activeWatch?.boardingObservedAt)

        // Simulate fresh app launch 2 minutes after boarding completed
        let relaunchedAfterBoardingStore = TripWatchStore(
            performSystemSideEffects: false,
            defaults: defaults,
            persistArrivalFeedbackState: true
        )
        relaunchedAfterBoardingStore.evaluateArrivalPromptIfArrived(
            now: secondArrivalDate.addingTimeInterval(2 * 60)
        )

        let restoredPrompt = try XCTUnwrap(relaunchedAfterBoardingStore.pendingArrivalFeedback)
        XCTAssertEqual(restoredPrompt.displayStationName, "Bellevue Downtown")
        XCTAssertEqual(restoredPrompt.lineLabel, "2 Line")
        XCTAssertEqual(restoredPrompt.tripID, "trip-line2-505")
    }

    // MARK: - Multi-Station Tabbed Meridian Widget Tests

    func testTabbedMeridianResolveTabsCapsAtThreeAndDeduplicates() throws {
        let suiteName = "SoundlyTests.TabbedMeridianResolve.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set("Roosevelt Station", forKey: SharedStore.selectedStationIDKey)
        SharedStore.recordRecentStationID("Capitol Hill Station", in: defaults)

        // Unconfigured slots fall back to 3 personalized distinct stations
        let unconfiguredTabs = TabbedMeridianWidgetConfig.resolveTabs(
            configuredIDs: [nil, nil, nil],
            in: defaults
        )
        XCTAssertEqual(unconfiguredTabs.count, 3)
        XCTAssertEqual(unconfiguredTabs[0].id, "Roosevelt Station")
        XCTAssertEqual(unconfiguredTabs[1].id, "Capitol Hill Station")
        XCTAssertEqual(Set(unconfiguredTabs.map(\.id)).count, 3)

        // Explicit configuration deduplicates, ignores "__none__", and enforces hard cap of 3
        let configuredTabs = TabbedMeridianWidgetConfig.resolveTabs(
            configuredIDs: [
                "Westlake Station",
                "Westlake Station",
                TabbedMeridianWidgetConfig.noneStationID,
                "Bellevue Downtown",
                "SeaTac/Airport Station",
                "Northgate Station",
            ],
            in: defaults
        )
        XCTAssertEqual(
            configuredTabs.map(\.id),
            ["Westlake Station", "Bellevue Downtown", "SeaTac/Airport Station"]
        )

        // 2-tab configuration with Tab 3 set to None produces exactly 2 tabs
        let twoTabs = TabbedMeridianWidgetConfig.resolveTabs(
            configuredIDs: [
                "University of Washington Station",
                "Westlake Station",
                TabbedMeridianWidgetConfig.noneStationID,
            ],
            in: defaults
        )
        XCTAssertEqual(twoTabs.map(\.id), ["University of Washington Station", "Westlake Station"])

        // All None safely falls back to 1 valid station so the Meridian is never empty
        let allNoneFallback = TabbedMeridianWidgetConfig.resolveTabs(
            configuredIDs: [
                TabbedMeridianWidgetConfig.noneStationID,
                TabbedMeridianWidgetConfig.noneStationID,
                TabbedMeridianWidgetConfig.noneStationID,
            ],
            in: defaults
        )
        XCTAssertEqual(allNoneFallback.count, 1)
        XCTAssertEqual(allNoneFallback.first?.id, "Roosevelt Station")
    }

    func testTabbedMeridianActiveTabSelectionIsolatesWidgetInstancesAndClearsOnSignOut() throws {
        let suiteName = "SoundlyTests.TabbedMeridianActive.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let widgetATabs = try [
            XCTUnwrap(TransitStation.stationPair(id: "Westlake Station")),
            XCTUnwrap(TransitStation.stationPair(id: "Capitol Hill Station")),
            XCTUnwrap(TransitStation.stationPair(id: "Bellevue Downtown")),
        ]
        let widgetBTabs = try [
            XCTUnwrap(TransitStation.stationPair(id: "Roosevelt Station")),
            XCTUnwrap(TransitStation.stationPair(id: "Northgate Station")),
        ]

        let sigA = TabbedMeridianWidgetConfig.configurationSignature(for: widgetATabs)
        let sigB = TabbedMeridianWidgetConfig.configurationSignature(for: widgetBTabs)

        XCTAssertEqual(TabbedMeridianWidgetConfig.activeStation(for: widgetATabs, in: defaults)?.id, "Westlake Station")
        XCTAssertEqual(TabbedMeridianWidgetConfig.activeStation(for: widgetBTabs, in: defaults)?.id, "Roosevelt Station")

        TabbedMeridianWidgetConfig.setActiveStation(
            stationID: "Bellevue Downtown",
            configurationSignature: sigA,
            in: defaults
        )
        XCTAssertEqual(TabbedMeridianWidgetConfig.activeStation(for: widgetATabs, in: defaults)?.id, "Bellevue Downtown")
        XCTAssertEqual(TabbedMeridianWidgetConfig.activeStation(for: widgetBTabs, in: defaults)?.id, "Roosevelt Station")

        // Removing the selected tab via Edit Widget falls back cleanly to Tab 1
        let editedATabs = Array(widgetATabs.prefix(2))
        XCTAssertEqual(TabbedMeridianWidgetConfig.activeStation(for: editedATabs, in: defaults)?.id, "Westlake Station")

        // Sign-out wipes active tab map
        SharedStore.deactivateUserSession(in: defaults)
        XCTAssertEqual(TabbedMeridianWidgetConfig.activeStation(for: widgetATabs, in: defaults)?.id, "Westlake Station")
    }

    func testTabbedMeridianFormattingKeepsAllStationsCompactForThreeTabs() throws {
        for pair in TransitStation.allStationPairs {
            let threeTabLabel = TabbedMeridianWidgetConfig.tabTitle(for: pair.name, tabCount: 3)
            let twoTabLabel = TabbedMeridianWidgetConfig.tabTitle(for: pair.name, tabCount: 2)

            XCTAssertFalse(threeTabLabel.isEmpty, "Empty 3-tab title for \(pair.name)")
            XCTAssertFalse(threeTabLabel.contains("Station"), "Unstripped 'Station' suffix in \(threeTabLabel)")
            XCTAssertLessThanOrEqual(
                threeTabLabel.count,
                14,
                "3-tab pill label '\(threeTabLabel)' for \(pair.name) is too long for a 98pt capsule"
            )
            XCTAssertFalse(twoTabLabel.isEmpty)
        }
    }

    func testMultiStationArrivalsCacheRetainsMultipleTabsSimultaneously() throws {
        let suiteName = "SoundlyTests.MultiStationCache.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let now = Date()
        let arrivalMs = Int64(now.addingTimeInterval(5 * 60).timeIntervalSince1970 * 1_000)

        let westlake = try XCTUnwrap(TransitStation.stationPair(id: "Westlake Station"))
        let capHill = try XCTUnwrap(TransitStation.stationPair(id: "Capitol Hill Station"))
        let bellevue = try XCTUnwrap(TransitStation.stationPair(id: "Bellevue Downtown"))

        let westlakeStops = [westlake.northboundStop.stopID, westlake.southboundStop.stopID]
        let capHillStops = [capHill.northboundStop.stopID, capHill.southboundStop.stopID]
        let bellevueStops = [bellevue.northboundStop.stopID, bellevue.southboundStop.stopID]

        SharedStore.saveStationArrivalsCache(
            stopIDs: westlakeStops,
            arrivals: [Arrival(routeShortName: "1 Line", tripHeadsign: "Lynnwood City Center", scheduledArrivalTimeMs: arrivalMs, predictedArrivalTimeMs: arrivalMs, status: "On time")],
            timestamp: now,
            in: defaults
        )
        SharedStore.saveStationArrivalsCache(
            stopIDs: capHillStops,
            arrivals: [Arrival(routeShortName: "1 Line", tripHeadsign: "Federal Way Downtown", scheduledArrivalTimeMs: arrivalMs, predictedArrivalTimeMs: arrivalMs, status: "On time")],
            timestamp: now,
            in: defaults
        )
        SharedStore.saveStationArrivalsCache(
            stopIDs: bellevueStops,
            arrivals: [Arrival(routeShortName: "2 Line", tripHeadsign: "Downtown Redmond", scheduledArrivalTimeMs: arrivalMs, predictedArrivalTimeMs: arrivalMs, status: "On time")],
            timestamp: now,
            in: defaults
        )

        let cachedWestlake = try XCTUnwrap(SharedStore.loadStationArrivalsCache(forStopIDs: westlakeStops, maxAge: 75, now: now, in: defaults))
        let cachedCapHill = try XCTUnwrap(SharedStore.loadStationArrivalsCache(forStopIDs: capHillStops, maxAge: 75, now: now, in: defaults))
        let cachedBellevue = try XCTUnwrap(SharedStore.loadStationArrivalsCache(forStopIDs: bellevueStops, maxAge: 75, now: now, in: defaults))

        XCTAssertEqual(cachedWestlake.arrivals.first?.tripHeadsign, "Lynnwood City Center")
        XCTAssertEqual(cachedCapHill.arrivals.first?.tripHeadsign, "Federal Way Downtown")
        XCTAssertEqual(cachedBellevue.arrivals.first?.routeLabel, "2 Line")

        // Batched load decodes all 3 stations in one pass and respects maxAge
        let batched = SharedStore.loadStationArrivalsCaches(
            forStopIDGroups: [westlakeStops, capHillStops, bellevueStops],
            maxAge: 300,
            now: now.addingTimeInterval(120),
            in: defaults
        )
        XCTAssertEqual(batched.count, 3)
        XCTAssertEqual(batched[SharedStore.stationCacheStopKey(for: bellevueStops)]?.arrivals.first?.routeLabel, "2 Line")

        // Batched save preserves existing alerts while updating all stations in a single write
        let alert = TransitAlert(
            id: "alert-batch-1",
            summary: LocalizedStringValue(value: "Escalator Outage"),
            description: LocalizedStringValue(value: "North mezzanine escalator out of service."),
            severity: "INFO",
            activeWindows: [TransitAlert.ActiveWindow(from: Int64(now.timeIntervalSince1970 * 1_000) - 60_000, to: Int64(now.timeIntervalSince1970 * 1_000) + 3_600_000)]
        )
        SharedStore.saveStationArrivalsCache(
            stopIDs: westlakeStops,
            arrivals: [],
            alerts: [alert],
            timestamp: now,
            in: defaults
        )
        SharedStore.saveStationArrivalsCaches(
            [
                (
                    stopIDs: westlakeStops,
                    arrivals: [Arrival(routeShortName: "1 Line", tripHeadsign: "Lynnwood City Center", scheduledArrivalTimeMs: arrivalMs, predictedArrivalTimeMs: arrivalMs, status: "On time")],
                    alerts: [],
                    timestamp: now.addingTimeInterval(30)
                ),
                (
                    stopIDs: capHillStops,
                    arrivals: [Arrival(routeShortName: "2 Line", tripHeadsign: "Downtown Redmond", scheduledArrivalTimeMs: arrivalMs, predictedArrivalTimeMs: arrivalMs, status: "On time")],
                    alerts: [],
                    timestamp: now.addingTimeInterval(30)
                ),
            ],
            preserveExistingAlerts: true,
            in: defaults
        )
        let afterBatch = SharedStore.loadStationArrivalsCaches(
            forStopIDGroups: [westlakeStops, capHillStops],
            maxAge: 75,
            now: now.addingTimeInterval(45),
            in: defaults
        )
        XCTAssertEqual(afterBatch[SharedStore.stationCacheStopKey(for: westlakeStops)]?.alerts.map(\.id), ["alert-batch-1"])
        XCTAssertEqual(afterBatch[SharedStore.stationCacheStopKey(for: capHillStops)]?.arrivals.first?.routeLabel, "2 Line")
    }

    func testTabbedMeridianInteractiveTabSwitchMarkerAndInstantFetchPlan() throws {
        let suiteName = "SoundlyTests.TabbedMeridianFastSwitch.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tabs = try [
            XCTUnwrap(TransitStation.stationPair(id: "Westlake Station")),
            XCTUnwrap(TransitStation.stationPair(id: "Capitol Hill Station")),
            XCTUnwrap(TransitStation.stationPair(id: "Bellevue Downtown")),
        ]
        let sig = TabbedMeridianWidgetConfig.configurationSignature(for: tabs)

        // Effective active ID defaults to first tab in signature before any tap
        XCTAssertEqual(
            TabbedMeridianWidgetConfig.effectiveActiveStationID(for: sig, in: defaults),
            "Westlake Station"
        )

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? .current
        let noon = try XCTUnwrap(
            cal.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 12, minute: 0, second: 0))
        )

        // 1. Marking tab switch to Capitol Hill is consumed only for Capitol Hill and never clobbers a newer rapid tap.
        TabbedMeridianWidgetConfig.markInteractiveTabSwitch(
            stationID: "Capitol Hill Station",
            configurationSignature: sig,
            at: noon,
            in: defaults
        )
        // Rapid second tap to Bellevue overwrites marker; an older timeline checking Capitol Hill does not consume Bellevue's marker.
        TabbedMeridianWidgetConfig.markInteractiveTabSwitch(
            stationID: "Bellevue Downtown",
            configurationSignature: sig,
            at: noon.addingTimeInterval(0.3),
            in: defaults
        )
        XCTAssertFalse(
            TabbedMeridianWidgetConfig.consumeInteractiveTabSwitch(
                for: sig,
                activeStationID: "Capitol Hill Station",
                now: noon.addingTimeInterval(0.4),
                in: defaults
            )
        )
        XCTAssertTrue(
            TabbedMeridianWidgetConfig.consumeInteractiveTabSwitch(
                for: sig,
                activeStationID: "Bellevue Downtown",
                now: noon.addingTimeInterval(0.5),
                in: defaults
            )
        )
        // Second consume returns false (one-shot)
        XCTAssertFalse(
            TabbedMeridianWidgetConfig.consumeInteractiveTabSwitch(
                for: sig,
                activeStationID: "Bellevue Downtown",
                now: noon.addingTimeInterval(0.6),
                in: defaults
            )
        )

        // 2. Expired markers (>12s) are ignored and cleaned up; sign-out clears active markers too.
        TabbedMeridianWidgetConfig.markInteractiveTabSwitch(
            stationID: "Capitol Hill Station",
            configurationSignature: sig,
            at: noon,
            in: defaults
        )
        XCTAssertFalse(
            TabbedMeridianWidgetConfig.consumeInteractiveTabSwitch(
                for: sig,
                activeStationID: "Capitol Hill Station",
                now: noon.addingTimeInterval(20),
                in: defaults
            )
        )
        TabbedMeridianWidgetConfig.markInteractiveTabSwitch(
            stationID: "Capitol Hill Station",
            configurationSignature: sig,
            at: noon,
            in: defaults
        )
        SharedStore.deactivateUserSession(in: defaults)
        XCTAssertFalse(
            TabbedMeridianWidgetConfig.consumeInteractiveTabSwitch(
                for: sig,
                activeStationID: "Capitol Hill Station",
                now: noon.addingTimeInterval(1),
                in: defaults
            )
        )

        // 3. Timeline fetch planner: interactive tap with 2-minute-old cache swaps immediately (0 network wait)
        //    even when other tabs are stale, preserving the remaining 3-minute refresh cadence.
        let upcomingArrival = Arrival(
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            scheduledArrivalTimeMs: Int64(noon.addingTimeInterval(5 * 60).timeIntervalSince1970 * 1_000),
            predictedArrivalTimeMs: Int64(noon.addingTimeInterval(5 * 60).timeIntervalSince1970 * 1_000),
            status: "On time"
        )
        let twoMinOldCache = SharedStationArrivalsCache(
            stopKey: "40_1121,40_99610",
            arrivals: [upcomingArrival],
            alerts: [],
            timestamp: noon.addingTimeInterval(-120)
        )
        let planNormalCycle = TabbedMeridianWidgetConfig.resolveTimelineFetchPlan(
            isInteractiveTabSwitch: true,
            activeStationCache: twoMinOldCache,
            activeMethod: .allRail,
            hasAnyStaleTab: true,
            normalRefreshInterval: 300,
            staleFallbackMaxAge: 1_200,
            now: noon
        )
        XCTAssertEqual(planNormalCycle, .serveCachedImmediately(nextReloadInterval: 180))

        // 4. Interactive tap with 8-minute-old cache that still has upcoming trains swaps immediately
        //    and schedules a prompt background revalidation (15s).
        let eightMinOldCache = SharedStationArrivalsCache(
            stopKey: "40_1121,40_99610",
            arrivals: [upcomingArrival],
            alerts: [],
            timestamp: noon.addingTimeInterval(-480)
        )
        let planStaleUsable = TabbedMeridianWidgetConfig.resolveTimelineFetchPlan(
            isInteractiveTabSwitch: true,
            activeStationCache: eightMinOldCache,
            activeMethod: .allRail,
            hasAnyStaleTab: true,
            normalRefreshInterval: 300,
            staleFallbackMaxAge: 1_200,
            now: noon
        )
        XCTAssertEqual(
            planStaleUsable,
            .serveCachedImmediately(nextReloadInterval: TabbedMeridianWidgetConfig.staleTabRevalidateDelay)
        )

        // 5. Interactive tap with 8-minute-old cache whose trains already departed (daytime) fetches active station only.
        let departedArrival = Arrival(
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            scheduledArrivalTimeMs: Int64(noon.addingTimeInterval(-120).timeIntervalSince1970 * 1_000),
            predictedArrivalTimeMs: Int64(noon.addingTimeInterval(-120).timeIntervalSince1970 * 1_000),
            status: "On time"
        )
        let depletedCache = SharedStationArrivalsCache(
            stopKey: "40_1121,40_99610",
            arrivals: [departedArrival],
            alerts: [],
            timestamp: noon.addingTimeInterval(-480)
        )
        let planDepleted = TabbedMeridianWidgetConfig.resolveTimelineFetchPlan(
            isInteractiveTabSwitch: true,
            activeStationCache: depletedCache,
            activeMethod: .allRail,
            hasAnyStaleTab: true,
            normalRefreshInterval: 300,
            staleFallbackMaxAge: 1_200,
            now: noon
        )
        XCTAssertEqual(planDepleted, .fetchActiveStationOnly)

        // 6. Interactive tap with cold cache miss (nil) fetches ONLY the active station instead of blocking on all 3 tabs.
        let planColdMiss = TabbedMeridianWidgetConfig.resolveTimelineFetchPlan(
            isInteractiveTabSwitch: true,
            activeStationCache: nil,
            activeMethod: .allRail,
            hasAnyStaleTab: true,
            normalRefreshInterval: 300,
            staleFallbackMaxAge: 1_200,
            now: noon
        )
        XCTAssertEqual(planColdMiss, .fetchActiveStationOnly)

        // 7. Scheduled background refresh (not a tab switch) with 2-minute-old cache pre-warms all stale tabs together.
        let planScheduledRefresh = TabbedMeridianWidgetConfig.resolveTimelineFetchPlan(
            isInteractiveTabSwitch: false,
            activeStationCache: twoMinOldCache,
            activeMethod: .allRail,
            hasAnyStaleTab: true,
            normalRefreshInterval: 300,
            staleFallbackMaxAge: 1_200,
            now: noon
        )
        XCTAssertEqual(planScheduledRefresh, .fetchStaleTabs)
    }

    func testStationDeepLinkRoundTripsAndActivatesStation() throws {
        let suiteName = "SoundlyTests.StationDeepLink.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let seatac = try XCTUnwrap(TransitStation.stationPair(id: "SeaTac/Airport Station"))
        let bellevue = try XCTUnwrap(TransitStation.stationPair(id: "Bellevue Downtown"))

        let url = try XCTUnwrap(ProDeepLink.stationURL(stationID: seatac.id))
        XCTAssertFalse(ProDeepLink.isPaywallURL(url))
        XCTAssertEqual(ProDeepLink.stationID(from: url), seatac.id)

        SharedStore.activateDeepLinkedStation(bellevue, in: defaults)
        XCTAssertEqual(defaults.string(forKey: SharedStore.selectedStationIDKey), bellevue.id)
        XCTAssertEqual(defaults.string(forKey: SharedStore.selectedNorthboundStopIDKey), bellevue.northboundStop.stopID)
        XCTAssertEqual(defaults.string(forKey: SharedStore.selectedSouthboundStopIDKey), bellevue.southboundStop.stopID)
        XCTAssertEqual(defaults.string(forKey: SharedStore.selectedTransitMethodKey), TransitMethod.line2.rawValue)
    }

    @MainActor
    func testEmpiricalEtaStrikethroughClockAndFeedbackBaselinePreservation() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let baseDate = try XCTUnwrap(
            cal.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 21, minute: 59, second: 10))
        )
        let obaMs = Int64(baseDate.timeIntervalSince1970 * 1_000)
        let empShiftedMs = obaMs + 72_000 // +72s -> 10:00:22 PM

        // 1. JSON decoding preserves obaPredictedArrivalTime, empiricalResidualSeconds, and empiricalModelVersion.
        let payloadJSON = """
        {
          "tripId": "40_trip_emp_1",
          "routeShortName": "1 Line",
          "tripHeadsign": "Lynnwood City Center",
          "stopId": "40_1121",
          "vehicleId": "40_211",
          "numberOfStopsAway": 4,
          "scheduledArrivalTime": \(obaMs - 60_000),
          "predictedArrivalTime": \(empShiftedMs),
          "obaPredictedArrivalTime": \(obaMs),
          "empiricalResidualSeconds": 72.0,
          "empiricalModelVersion": "gbdt_20261211_191557",
          "status": "default"
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(Arrival.self, from: payloadJSON)
        XCTAssertEqual(decoded.obaPredictedArrivalTimeMs, obaMs)
        XCTAssertEqual(decoded.empiricalResidualSeconds, 72.0)
        XCTAssertEqual(decoded.empiricalModelVersion, "gbdt_20261211_191557")

        let strikeText = try XCTUnwrap(decoded.strikethroughObaClockText)
        XCTAssertTrue(strikeText.contains("59"), "Expected crossed-out :59 OBA minute, got \(strikeText)")
        XCTAssertNotEqual(strikeText, decoded.clockTimeText)
        if decoded.clockTimeText.uppercased().contains("PM") {
            XCTAssertFalse(strikeText.uppercased().contains("PM"), "Shared PM suffix should be stripped from \(strikeText)")
        }

        // 2. Shifts under 45s do not show a strikethrough.
        let minorShift = Arrival(
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            scheduledArrivalTimeMs: obaMs,
            predictedArrivalTimeMs: obaMs + 30_000,
            status: "default",
            obaPredictedArrivalTimeMs: obaMs
        )
        XCTAssertNil(minorShift.strikethroughObaClockText)

        // 3. Shifts >= 45s that remain within the exact same formatted clock minute never render duplicate times.
        let sameMinuteStart = try XCTUnwrap(
            cal.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 21, minute: 59, second: 5))
        )
        let sameMinObaMs = Int64(sameMinuteStart.timeIntervalSince1970 * 1_000)
        let sameMinuteShift = Arrival(
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            scheduledArrivalTimeMs: sameMinObaMs,
            predictedArrivalTimeMs: sameMinObaMs + 48_000, // 21:59:53 -> still 9:59 PM
            status: "default",
            obaPredictedArrivalTimeMs: sameMinObaMs
        )
        XCTAssertNil(sameMinuteShift.strikethroughObaClockText)

        // 4. Rescued multi-hour corrupt OBA clock-skew glitches (> 60m delta) suppress strikethrough.
        let rescuedGlitch = Arrival(
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            scheduledArrivalTimeMs: empShiftedMs,
            predictedArrivalTimeMs: empShiftedMs,
            status: "default",
            obaPredictedArrivalTimeMs: empShiftedMs - 86_400_000
        )
        XCTAssertNil(rescuedGlitch.strikethroughObaClockText)

        // 5. TripWatchStore preserves raw OBA baseline in `predictedArrivalTimeMs` and empirical ETA in `expectedArrivalTimeMs`.
        let suiteName = "SoundlyTests.EmpiricalWatch.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = TripWatchStore(
            performSystemSideEffects: false,
            defaults: defaults,
            persistArrivalFeedbackState: true
        )
        store.toggleHomeWatch(arrival: decoded, stationName: "Westlake Station", isPro: true)
        XCTAssertEqual(store.activeWatch?.watchedArrival.validObaBaselineArrivalTimeMs, obaMs)
        XCTAssertEqual(store.activeWatch?.watchedArrival.effectiveArrivalTimeMs, empShiftedMs)
    }

    func testWidgetTimelineSyncAlignsWallClockTicksPrunesDepartedTrainsAndRespectsHomeFilter() throws {
        let suiteName = "SoundlyTests.WidgetSync.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let symphony = try XCTUnwrap(TransitStation.stationPair(id: "Symphony Station"))
        let capHill = try XCTUnwrap(TransitStation.stationPair(id: "Capitol Hill Station"))
        let pioneerSq = try XCTUnwrap(TransitStation.stationPair(id: "Pioneer Square Station"))
        let idChinatown = try XCTUnwrap(TransitStation.stationPair(id: "International District/Chinatown Station"))
        let symphonyStops = [symphony.northboundStop.stopID, symphony.southboundStop.stopID]

        defaults.set(symphony.id, forKey: SharedStore.selectedStationIDKey)
        defaults.set(symphony.northboundStop.stopID, forKey: SharedStore.selectedNorthboundStopIDKey)
        defaults.set(symphony.southboundStop.stopID, forKey: SharedStore.selectedSouthboundStopIDKey)
        defaults.set(TransitMethod.line1.rawValue, forKey: SharedStore.selectedTransitMethodKey)

        XCTAssertTrue(TabbedMeridianWidgetConfig.matchesSingleWidgetStation(symphony, in: defaults))
        XCTAssertFalse(TabbedMeridianWidgetConfig.matchesSingleWidgetStation(capHill, in: defaults))
        XCTAssertEqual(TabbedMeridianWidgetConfig.effectiveMethod(for: symphony), .allRail)

        // 1. Two widgets refreshing 15s apart snap onto the exact same wall-clock :00 / :30 slice boundaries.
        let baseEpoch: TimeInterval = 1_800_000_000 // exact :00 boundary
        let widgetAStart = Date(timeIntervalSince1970: baseEpoch + 7)
        let widgetBStart = Date(timeIntervalSince1970: baseEpoch + 22)
        let datesA = TabbedMeridianWidgetConfig.alignedTimelineDates(from: widgetAStart, refreshInterval: 300)
        let datesB = TabbedMeridianWidgetConfig.alignedTimelineDates(from: widgetBStart, refreshInterval: 300)

        XCTAssertEqual(datesA.first, widgetAStart)
        XCTAssertEqual(datesB.first, widgetBStart)
        XCTAssertEqual(datesA[1], Date(timeIntervalSince1970: baseEpoch + 30))
        XCTAssertEqual(datesB[1], Date(timeIntervalSince1970: baseEpoch + 30))
        XCTAssertEqual(Array(datesA.dropFirst().prefix(8)), Array(datesB.dropFirst().prefix(8)))

        // 2. Shared `.allRail` cache preserves active app service alerts on widget writeback and supports
        //    both Small Widget's Home filter (`.line1` / `.allRail`) and Multi-Station Widget's `.allRail`.
        let fetchedAt = Date(timeIntervalSince1970: baseEpoch)
        let fetchedMs = Int64(baseEpoch * 1_000)

        let activeAlert = TransitAlert(
            id: "alert-symphony-1",
            summary: LocalizedStringValue(value: "Minor Link Delay"),
            description: LocalizedStringValue(value: "Trains operating every 10 minutes."),
            severity: "WARNING",
            activeWindows: [TransitAlert.ActiveWindow(from: fetchedMs - 60_000, to: fetchedMs + 3_600_000)]
        )
        SharedStore.saveStationArrivalsCache(
            stopIDs: symphonyStops,
            arrivals: [],
            alerts: [activeAlert],
            timestamp: fetchedAt.addingTimeInterval(-30),
            in: defaults
        )

        let rawArrivals: [Arrival] = [
            // Train 1 (2 Line NB): arrives at +45s, departs at +70s
            Arrival(
                tripID: "trip-nb-1",
                routeShortName: "2 Line",
                tripHeadsign: "Lynnwood City Center",
                stopID: symphony.northboundStop.stopID,
                numberOfStopsAway: 1,
                scheduledArrivalTimeMs: fetchedMs + 45_000,
                predictedArrivalTimeMs: fetchedMs + 45_000,
                predictedDepartureTimeMs: fetchedMs + 70_000,
                status: "On time"
            ),
            // Train 2 (1 Line NB): arrives at +120s, frozen t=0 snapshot has numberOfStopsAway = 2
            Arrival(
                tripID: "trip-nb-2",
                routeShortName: "1 Line",
                tripHeadsign: "Lynnwood City Center",
                stopID: symphony.northboundStop.stopID,
                numberOfStopsAway: 2,
                scheduledArrivalTimeMs: fetchedMs + 120_000,
                predictedArrivalTimeMs: fetchedMs + 120_000,
                predictedDepartureTimeMs: fetchedMs + 145_000,
                status: "On time",
                tripStatus: TripStatus(
                    activeTripID: "trip-nb-2",
                    closestStopID: idChinatown.northboundStop.stopID,
                    nextStopID: pioneerSq.northboundStop.stopID,
                    lastUpdateTimeMs: fetchedMs,
                    phase: "IN_PROGRESS"
                )
            ),
            // Train 3 (1 Line NB): arrives at +360s (6m)
            Arrival(
                tripID: "trip-nb-3",
                routeShortName: "1 Line",
                tripHeadsign: "Lynnwood City Center",
                stopID: symphony.northboundStop.stopID,
                scheduledArrivalTimeMs: fetchedMs + 360_000,
                predictedArrivalTimeMs: fetchedMs + 360_000,
                status: "On time"
            ),
            // Train 4 (2 Line NB): arrives at +540s (9m) — promotes into top 3 once Train 1 departs
            Arrival(
                tripID: "trip-nb-4",
                routeShortName: "2 Line",
                tripHeadsign: "Lynnwood City Center",
                stopID: symphony.northboundStop.stopID,
                scheduledArrivalTimeMs: fetchedMs + 540_000,
                predictedArrivalTimeMs: fetchedMs + 540_000,
                status: "On time"
            ),
            // Train 5 (1 Line NB): arrives at +720s (12m)
            Arrival(
                tripID: "trip-nb-5",
                routeShortName: "1 Line",
                tripHeadsign: "Lynnwood City Center",
                stopID: symphony.northboundStop.stopID,
                scheduledArrivalTimeMs: fetchedMs + 720_000,
                predictedArrivalTimeMs: fetchedMs + 720_000,
                status: "On time"
            ),
        ]

        // Widget background refresh saves `.allRail` arrivals while preserving cached service alerts
        SharedStore.saveStationArrivalsCache(
            stopIDs: symphonyStops,
            arrivals: rawArrivals,
            preserveExistingAlerts: true,
            timestamp: fetchedAt,
            in: defaults
        )

        let sharedLoaded = try XCTUnwrap(
            SharedStore.loadStationArrivalsCache(
                forStopIDs: symphonyStops,
                maxAge: TabbedMeridianWidgetConfig.sharedFreshCacheTTL,
                now: fetchedAt.addingTimeInterval(40),
                in: defaults
            )
        )
        XCTAssertEqual(sharedLoaded.alerts.map(\.id), ["alert-symphony-1"])
        XCTAssertEqual(sharedLoaded.arrivals.count, 5)

        // Small widget with Home filter = `1 Line` sees only 1 Line trains; when Home filter = `All`, it matches Multi-Station widget identically.
        let smallLine1AtT0 = TabbedMeridianWidgetConfig.visibleArrivalsForSlice(
            from: sharedLoaded.arrivals,
            method: .line1,
            sliceDate: fetchedAt,
            fetchedAt: fetchedAt
        )
        XCTAssertEqual(smallLine1AtT0.map(\.tripID), ["trip-nb-2", "trip-nb-3", "trip-nb-5"])

        let allRailAtT0 = TabbedMeridianWidgetConfig.visibleArrivalsForSlice(
            from: sharedLoaded.arrivals,
            method: .allRail,
            sliceDate: fetchedAt,
            fetchedAt: fetchedAt
        )
        XCTAssertEqual(allRailAtT0.map(\.tripID), ["trip-nb-1", "trip-nb-2", "trip-nb-3"])

        // 3. At t = +90s (past Train 1's +70s departure), Train 1 is pruned instead of sticking at "Now" and Train 4 promotes into slot #3.
        let sliceAt90s = fetchedAt.addingTimeInterval(90)
        let allRailAt90s = TabbedMeridianWidgetConfig.visibleArrivalsForSlice(
            from: sharedLoaded.arrivals,
            method: .allRail,
            sliceDate: sliceAt90s,
            fetchedAt: fetchedAt
        )
        XCTAssertEqual(allRailAt90s.map(\.tripID), ["trip-nb-2", "trip-nb-3", "trip-nb-4"])

        // 4. Future pre-baked slice countdowns progress down to 0 ("Now") even when t=0 had `numberOfStopsAway == 2`.
        let train2 = rawArrivals[1]
        XCTAssertEqual(
            TabbedMeridianWidgetConfig.minutesUntilArrivalInWidget(train2, at: fetchedAt, fetchedAt: fetchedAt),
            2
        )
        XCTAssertEqual(
            TabbedMeridianWidgetConfig.minutesUntilArrivalInWidget(
                train2,
                at: fetchedAt.addingTimeInterval(60),
                fetchedAt: fetchedAt
            ),
            1
        )
        XCTAssertEqual(
            TabbedMeridianWidgetConfig.minutesUntilArrivalInWidget(
                train2,
                at: fetchedAt.addingTimeInterval(120),
                fetchedAt: fetchedAt
            ),
            0
        )

        // 5. Peer widget sync reload enforces cooldown fuse so cross-widget notifications never ping-pong loop.
        XCTAssertTrue(
            SharedStore.notifyPeerWidgetIfEligible(
                kind: TabbedMeridianWidgetConfig.widgetKind,
                minInterval: 20,
                now: fetchedAt,
                in: defaults
            )
        )
        XCTAssertFalse(
            SharedStore.notifyPeerWidgetIfEligible(
                kind: TabbedMeridianWidgetConfig.singleStationWidgetKind,
                minInterval: 20,
                now: fetchedAt.addingTimeInterval(5),
                in: defaults
            )
        )
        XCTAssertTrue(
            SharedStore.notifyPeerWidgetIfEligible(
                kind: TabbedMeridianWidgetConfig.singleStationWidgetKind,
                minInterval: 20,
                now: fetchedAt.addingTimeInterval(25),
                in: defaults
            )
        )
    }

    func testTransitAPIBypassCacheSetsReloadIgnoringLocalCacheDataPolicy() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        var observedCachePolicies: [URLRequest.CachePolicy] = []

        MockURLProtocol.requestHandler = { request in
            observedCachePolicies.append(request.cachePolicy)
            let response = HTTPURLResponse(
                url: request.url ?? URL(string: "https://example.com/get_arrivals")!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: nil
            )!
            let data = #"{"data":{"entry":{"arrivalsAndDepartures":[]}}}"#.data(using: .utf8)!
            return (response, data)
        }
        defer { MockURLProtocol.requestHandler = nil }

        let api = TransitAPI(
            session: session,
            configuration: TransitAPI.Configuration(
                proxyBaseURL: "https://example.com/get_arrivals",
                directAPIKey: nil
            )
        )

        _ = try await api.fetchArrivalsAndAlerts(stopID: "40_990003", method: .allRail)
        _ = try await api.fetchArrivalsAndAlerts(stopID: "40_990003", method: .allRail, bypassCache: true)
        _ = try await api.fetchArrivals(stopID: "40_990003", method: .allRail, bypassCache: true)

        XCTAssertEqual(
            observedCachePolicies,
            [.useProtocolCachePolicy, .reloadIgnoringLocalCacheData, .reloadIgnoringLocalCacheData]
        )
    }

    @MainActor
    func testHomeTabLandingPagePullToRefreshTriggersCallback() async throws {
        var pullRefreshCount = 0
        let refreshed = expectation(description: "Landing page pull-to-refresh triggered")

        let view = HomeTabView(
            selectedArrivalStopIDs: [],
            selectedStationPair: nil,
            selectedStationDisplayName: "",
            selectedStopID: "",
            selectedTransitMethodRawValue: .constant(TransitMethod.line1.rawValue),
            selectedMethod: .line1,
            arrivals: [],
            activeAlerts: [],
            groupedArrivalSections: [],
            isLoading: false,
            errorMessage: nil,
            isShowingStaleArrivals: false,
            lastUpdatedAt: nil,
            nearbyLinePreview: nil,
            nearbyLinePreviewMessage: nil,
            quickStartStations: Array(TransitStation.hubStationPairs.prefix(3)),
            isShowingNearestQuickStart: false,
            reloadKey: "",
            nearbyLineReloadKey: "test-landing",
            onLoadArrivals: { _ in },
            onPullToRefresh: {
                pullRefreshCount += 1
                refreshed.fulfill()
            },
            onRequestLocationAuthorization: {},
            onLoadNearbyLinePreview: {},
            onAdvanceDemoPreview: { _ in },
            onSelectStation: { _ in }
        )
        .environment(AuthManager())
        .environment(UserProfileSyncService())
        .environment(SubscriptionManager(startStoreKitListeners: false))

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        let host = UIHostingController(rootView: view)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        let scrollView = try await waitForRefreshableScrollView(in: window)
        XCTAssertTrue(scrollView.alwaysBounceVertical, "Landing page ScrollView should always bounce vertically for pull-to-refresh")
        let refreshControl = try XCTUnwrap(scrollView.refreshControl)

        refreshControl.beginRefreshing()
        refreshControl.sendActions(for: .valueChanged)

        await fulfillment(of: [refreshed], timeout: 3.0)
        XCTAssertEqual(pullRefreshCount, 1)
    }

    @MainActor
    func testHomeTabArrivalsListPullToRefreshTriggersCallback() async throws {
        let station = try XCTUnwrap(TransitStation.line1StationPairs.first)
        let nowMs = Int64(Date().timeIntervalSince1970 * 1_000)
        let sampleArrival = Arrival(
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            scheduledArrivalTimeMs: nowMs + 300_000,
            predictedArrivalTimeMs: nowMs + 300_000,
            status: "default"
        )
        var pullRefreshCount = 0
        let refreshed = expectation(description: "Arrivals list pull-to-refresh triggered")

        let view = HomeTabView(
            selectedArrivalStopIDs: [station.northboundStop.stopID, station.southboundStop.stopID],
            selectedStationPair: station,
            selectedStationDisplayName: station.name,
            selectedStopID: station.southboundStop.stopID,
            selectedTransitMethodRawValue: .constant(TransitMethod.line1.rawValue),
            selectedMethod: .line1,
            arrivals: [sampleArrival],
            activeAlerts: [],
            groupedArrivalSections: [
                ArrivalSection(title: "To Lynnwood", direction: .primary, arrivals: [sampleArrival])
            ],
            isLoading: false,
            errorMessage: nil,
            isShowingStaleArrivals: false,
            lastUpdatedAt: Date(),
            nearbyLinePreview: nil,
            nearbyLinePreviewMessage: nil,
            quickStartStations: [station],
            isShowingNearestQuickStart: false,
            reloadKey: "\(station.northboundStop.stopID),\(station.southboundStop.stopID)",
            nearbyLineReloadKey: "test-station",
            onLoadArrivals: { _ in },
            onPullToRefresh: {
                pullRefreshCount += 1
                refreshed.fulfill()
            },
            onRequestLocationAuthorization: {},
            onLoadNearbyLinePreview: {},
            onAdvanceDemoPreview: { _ in },
            onSelectStation: { _ in }
        )
        .environment(AuthManager())
        .environment(UserProfileSyncService())
        .environment(SubscriptionManager(startStoreKitListeners: false))

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        let host = UIHostingController(rootView: view)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }

        let scrollView = try await waitForRefreshableScrollView(in: window)
        let refreshControl = try XCTUnwrap(scrollView.refreshControl)

        refreshControl.beginRefreshing()
        refreshControl.sendActions(for: .valueChanged)

        await fulfillment(of: [refreshed], timeout: 3.0)
        XCTAssertEqual(pullRefreshCount, 1)
    }

    private func waitForRefreshableScrollView(in rootView: UIView, timeout: TimeInterval = 3.0) async throws -> UIScrollView {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            rootView.setNeedsLayout()
            rootView.layoutIfNeeded()
            if let found = findRefreshableScrollView(in: rootView) {
                return found
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTFail("Expected a UIScrollView with a UIRefreshControl attached inside HomeTabView")
        throw NSError(domain: "SoundlyTests", code: 1)
    }

    private func findRefreshableScrollView(in view: UIView) -> UIScrollView? {
        if let scrollView = view as? UIScrollView, scrollView.refreshControl != nil {
            return scrollView
        }
        for subview in view.subviews {
            if let found = findRefreshableScrollView(in: subview) {
                return found
            }
        }
        return nil
    }

    // MARK: - Guest Mode Session, Persistence & Account Upgrade Migration Tests

    @MainActor
    func testGuestSessionPersistsAcrossLaunchesAndMigratesIntoNewAccount() throws {
        let suiteName = "SoundlyTests.GuestMigration.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("SoundlyGuestStats-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        // 1. Fresh launch starts signed out; tapping "Continue without Account" enters `.guest`.
        let auth = AuthManager(defaults: defaults, launchArguments: [])
        XCTAssertEqual(auth.sessionState, .signedOut)
        XCTAssertFalse(auth.isGuest)
        XCTAssertNil(auth.activeLocalScopeUID)

        auth.continueAsGuest()
        XCTAssertEqual(auth.sessionState, .guest)
        XCTAssertTrue(auth.isGuest)
        XCTAssertTrue(auth.hasActiveSession)
        XCTAssertFalse(auth.isAuthenticated)
        XCTAssertEqual(auth.activeLocalScopeUID, SharedStore.guestSessionUID)
        XCTAssertTrue(SharedStore.isGuestSessionActive(in: defaults))

        // 2. Guest selects a station, saves a route, and logs an on-device Ride Stats trip.
        defaults.set("roosevelt", forKey: SharedStore.selectedStationIDKey)
        defaults.set("Roosevelt", forKey: SharedStore.selectedStopNameKey)
        defaults.set("kilometers", forKey: SharedStore.distanceUnitKey)
        SharedStore.persistActiveSessionToUserScope(uid: SharedStore.guestSessionUID, in: defaults)

        let guestStats = RideStatsStore(
            baseDirectory: tempRoot,
            initialUID: SharedStore.guestSessionUID,
            defaults: defaults
        )
        guestStats.setTrackingEnabled(true)
        _ = guestStats.logManualTrip(
            originStationID: "Roosevelt Station",
            destinationStationID: "Westlake Station",
            preferredMethod: .line1
        )
        XCTAssertEqual(guestStats.totalTrips, 1)

        // 3. Simulated app relaunch automatically restores `.guest` and the guest's saved station.
        let relaunchedAuth = AuthManager(defaults: defaults, launchArguments: [])
        XCTAssertEqual(relaunchedAuth.sessionState, .guest)
        XCTAssertEqual(defaults.string(forKey: SharedStore.selectedStationIDKey), "roosevelt")
        XCTAssertEqual(defaults.string(forKey: SharedStore.distanceUnitKey), "kilometers")

        // `-SoundlyForceAuthGate` overrides restored guest mode for deterministic UI tests while keeping cache intact.
        let forcedGateAuth = AuthManager(defaults: defaults, launchArguments: ["-SoundlyForceAuthGate"])
        XCTAssertEqual(forcedGateAuth.sessionState, .signedOut)

        // Re-enter guest mode and confirm cached station & preferences are still intact.
        forcedGateAuth.continueAsGuest()
        XCTAssertEqual(defaults.string(forKey: SharedStore.selectedStationIDKey), "roosevelt")

        // 4. Upgrading from Guest Mode to a brand-new UID migrates preferences and Ride Stats cleanly.
        let migrated = SharedStore.migrateGuestScopeToSignedInUserIfUninitialized(
            targetUID: "new-apple-uid",
            in: defaults
        )
        XCTAssertTrue(migrated)
        RideStatsStore.migrateGuestStatsIfNeeded(toUID: "new-apple-uid", baseDirectory: tempRoot)
        SharedStore.deactivateGuestSession(preserveGuestCache: false, in: defaults)
        SharedStore.activateUserSession(uid: "new-apple-uid", in: defaults)

        XCTAssertFalse(SharedStore.isGuestSessionActive(in: defaults))
        XCTAssertEqual(defaults.string(forKey: SharedStore.selectedStationIDKey), "roosevelt")
        XCTAssertEqual(defaults.string(forKey: SharedStore.distanceUnitKey), "kilometers")

        let upgradedStats = RideStatsStore(
            baseDirectory: tempRoot,
            initialUID: "new-apple-uid",
            defaults: defaults
        )
        XCTAssertTrue(upgradedStats.isTrackingEnabled)
        XCTAssertEqual(upgradedStats.totalTrips, 1)

        // An already-initialized account is never overwritten by guest state.
        SharedStore.activateGuestSession(in: defaults)
        defaults.set("capitol-hill", forKey: SharedStore.selectedStationIDKey)
        SharedStore.persistActiveSessionToUserScope(uid: SharedStore.guestSessionUID, in: defaults)
        XCTAssertFalse(
            SharedStore.migrateGuestScopeToSignedInUserIfUninitialized(
                targetUID: "new-apple-uid",
                in: defaults
            )
        )
        SharedStore.activateUserSession(uid: "new-apple-uid", in: defaults)
        XCTAssertEqual(defaults.string(forKey: SharedStore.selectedStationIDKey), "roosevelt")
    }

    @MainActor
    func testExitGuestSessionCanPreserveOrClearGuestData() throws {
        let suiteName = "SoundlyTests.GuestClear.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let auth = AuthManager(defaults: defaults, launchArguments: [])
        auth.continueAsGuest()
        defaults.set("westlake", forKey: SharedStore.selectedStationIDKey)
        SharedStore.persistActiveSessionToUserScope(uid: SharedStore.guestSessionUID, in: defaults)

        // Soft exit returns to sign-in screen while keeping guest cache if they re-enter guest mode.
        auth.exitGuestSession(clearGuestData: false)
        XCTAssertEqual(auth.sessionState, .signedOut)
        XCTAssertNil(defaults.string(forKey: SharedStore.selectedStationIDKey))

        auth.continueAsGuest()
        XCTAssertEqual(defaults.string(forKey: SharedStore.selectedStationIDKey), "westlake")

        // Full clear purges guest cache permanently.
        auth.exitGuestSession(clearGuestData: true)
        XCTAssertEqual(auth.sessionState, .signedOut)
        auth.continueAsGuest()
        XCTAssertNil(defaults.string(forKey: SharedStore.selectedStationIDKey))
    }

    func testGuestProPurchaseClaimsToFirstSignedInAccountAndDoesNotLeakToOtherAccounts() throws {
        let suiteName = "SoundlyTests.GuestProClaim.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let guestOriginalID: UInt64 = 2_000_000_987_654

        // 1. Unclaimed guest purchase (`appAccountToken == nil`) is active in Guest Mode.
        XCTAssertTrue(
            SubscriptionManager.canAccessTransaction(
                originalID: guestOriginalID,
                transactionToken: nil,
                activeFirebaseUID: nil,
                expectedAccountToken: nil,
                in: defaults
            )
        )
        XCTAssertNil(SharedStore.claimedOwnerUID(forOriginalTransactionID: guestOriginalID, in: defaults))

        // 2. First signed-in account ("account-a") claims the guest purchase and keeps Pro.
        let tokenA = ProAccessRules.appAccountToken(forFirebaseUID: "account-a")
        XCTAssertTrue(
            SubscriptionManager.canAccessTransaction(
                originalID: guestOriginalID,
                transactionToken: nil,
                activeFirebaseUID: "account-a",
                expectedAccountToken: tokenA,
                in: defaults
            )
        )
        XCTAssertEqual(
            SharedStore.claimedOwnerUID(forOriginalTransactionID: guestOriginalID, in: defaults),
            "account-a"
        )

        // 3. Switching to a second free account ("account-b") on the same iPhone stays Free.
        let tokenB = ProAccessRules.appAccountToken(forFirebaseUID: "account-b")
        XCTAssertFalse(
            SubscriptionManager.canAccessTransaction(
                originalID: guestOriginalID,
                transactionToken: nil,
                activeFirebaseUID: "account-b",
                expectedAccountToken: tokenB,
                in: defaults
            )
        )

        // 4. Returning to Guest Mode after Account A claimed the purchase also stays Free.
        XCTAssertFalse(
            SubscriptionManager.canAccessTransaction(
                originalID: guestOriginalID,
                transactionToken: nil,
                activeFirebaseUID: nil,
                expectedAccountToken: nil,
                in: defaults
            )
        )

        // 5. Signing back into Account A restores Pro access.
        XCTAssertTrue(
            SubscriptionManager.canAccessTransaction(
                originalID: guestOriginalID,
                transactionToken: nil,
                activeFirebaseUID: "account-a",
                expectedAccountToken: tokenA,
                in: defaults
            )
        )

        // 6. Signed-in purchases stamped with `appAccountToken` also never leak into Guest Mode.
        let signedOriginalID: UInt64 = 2_000_000_111_222
        XCTAssertFalse(
            SubscriptionManager.canAccessTransaction(
                originalID: signedOriginalID,
                transactionToken: tokenA,
                activeFirebaseUID: nil,
                expectedAccountToken: nil,
                in: defaults
            )
        )

        // 7. Deleting Account A releases the claim so an active Apple ID purchase is not permanently orphaned.
        SharedStore.purgeUserScope(uid: "account-a", in: defaults)
        XCTAssertNil(SharedStore.claimedOwnerUID(forOriginalTransactionID: guestOriginalID, in: defaults))
        XCTAssertTrue(
            SubscriptionManager.canAccessTransaction(
                originalID: guestOriginalID,
                transactionToken: nil,
                activeFirebaseUID: nil,
                expectedAccountToken: nil,
                in: defaults
            )
        )
    }

    func testSharedCorridorSavedRouteIncludesBothLine1AndLine2ArrivalsAndActualWatchedLine() throws {
        let nowMs = Int64(Date.now.timeIntervalSince1970 * 1_000)

        let line2SouthboundSoon = Arrival(
            tripID: "trip-2line-sb",
            routeShortName: "2 Line",
            tripHeadsign: "Downtown Redmond",
            stopID: "40_990003",
            scheduledArrivalTimeMs: nowMs + 3 * 60_000,
            predictedArrivalTimeMs: nowMs + 3 * 60_000,
            status: "On time"
        )
        let line1SouthboundNext = Arrival(
            tripID: "trip-1line-sb",
            routeShortName: "1 Line",
            tripHeadsign: "Federal Way Downtown",
            stopID: "40_990003",
            scheduledArrivalTimeMs: nowMs + 7 * 60_000,
            predictedArrivalTimeMs: nowMs + 7 * 60_000,
            status: "On time"
        )
        let line1NorthboundOpposite = Arrival(
            tripID: "trip-1line-nb",
            routeShortName: "1 Line",
            tripHeadsign: "Lynnwood City Center",
            stopID: "40_990004",
            scheduledArrivalTimeMs: nowMs + 2 * 60_000,
            predictedArrivalTimeMs: nowMs + 2 * 60_000,
            status: "On time"
        )
        let platformBoard = [line1NorthboundOpposite, line2SouthboundSoon, line1SouthboundNext]

        // 1. Roosevelt -> Symphony is on the shared 1 & 2 Line corridor: both 1 Line and 2 Line southbound trains match,
        // even when the route was originally saved with `.line1` selected.
        let sharedRoute = SavedRoute(
            id: "shared-roosevelt-symphony",
            transitMethod: .line1,
            originStationID: "Roosevelt Station",
            destinationStationID: "Symphony Station"
        )
        XCTAssertTrue(sharedRoute.isSharedCorridor)
        XCTAssertEqual(sharedRoute.effectiveArrivalMethod, .allRail)

        let sharedPlan = try XCTUnwrap(sharedRoute.plan)
        XCTAssertEqual(sharedPlan.direction, .secondary)
        XCTAssertEqual(sharedPlan.directionTitle, "Toward Federal Way / Redmond")
        XCTAssertEqual(sharedPlan.rideMinutes, 12)

        let sharedMatches = sharedPlan.matchingArrivals(from: platformBoard)
        XCTAssertEqual(sharedMatches.map(\.tripID), ["trip-2line-sb", "trip-1line-sb"])

        // Reversed shared route (Symphony -> Roosevelt) is also shared and northbound.
        let reversedSharedPlan = try XCTUnwrap(sharedRoute.reversedDirection().plan)
        XCTAssertTrue(sharedRoute.reversedDirection().isSharedCorridor)
        XCTAssertEqual(reversedSharedPlan.direction, .primary)
        XCTAssertEqual(reversedSharedPlan.directionTitle, "Toward Lynnwood")
        XCTAssertEqual(reversedSharedPlan.matchingArrivals(from: platformBoard).map(\.tripID), ["trip-1line-nb"])

        // 2. Non-shared routes strictly keep single-line filtering so riders never board a diverging train.
        let airportRoute = SavedRoute(
            transitMethod: .line1,
            originStationID: "Roosevelt Station",
            destinationStationID: "SeaTac/Airport Station"
        )
        XCTAssertFalse(airportRoute.isSharedCorridor)
        XCTAssertEqual(airportRoute.effectiveArrivalMethod, .line1)
        let airportPlan = try XCTUnwrap(airportRoute.plan)
        XCTAssertEqual(airportPlan.directionTitle, "Toward Federal Way")
        XCTAssertEqual(airportPlan.matchingArrivals(from: platformBoard).map(\.tripID), ["trip-1line-sb"])

        let bellevueRoute = SavedRoute(
            transitMethod: .line2,
            originStationID: "Roosevelt Station",
            destinationStationID: "Bellevue Downtown"
        )
        XCTAssertFalse(bellevueRoute.isSharedCorridor)
        XCTAssertEqual(bellevueRoute.effectiveArrivalMethod, .line2)
        let bellevuePlan = try XCTUnwrap(bellevueRoute.plan)
        XCTAssertEqual(bellevuePlan.directionTitle, "Toward Downtown Redmond")
        XCTAssertEqual(bellevuePlan.matchingArrivals(from: platformBoard).map(\.tripID), ["trip-2line-sb"])

        // 3. Watching a 2 Line train on a shared route saved as `.line1` records `"2 Line"` as the active watch line.
        let store = TripWatchStore(performSystemSideEffects: false, persistArrivalFeedbackState: false)
        store.toggleSavedRouteWatch(
            arrival: line2SouthboundSoon,
            route: sharedRoute,
            rideMinutes: sharedPlan.rideMinutes,
            isPro: true
        )
        XCTAssertTrue(store.isWatchingSavedRouteArrival(line2SouthboundSoon, route: sharedRoute))
        XCTAssertEqual(store.activeWatch?.lineLabel, "2 Line")
    }

    func testSavedRoutePinAndReorderPreservesGroupingAndLegacyDecoding() throws {
        // 1. Legacy JSON without `isPinned` decodes cleanly with `isPinned == false`.
        let legacyJSON = """
        [{"id":"legacy-1","transitMethod":"1 Line","originStationID":"Roosevelt Station","destinationStationID":"Westlake Station"}]
        """
        let decodedLegacy = SavedRoute.decodeList(from: legacyJSON)
        XCTAssertEqual(decodedLegacy.count, 1)
        XCTAssertFalse(decodedLegacy[0].isPinned)

        // 2. Pinning moves route to top of pinned group; unpinning returns it to top of unpinned group.
        let r1 = SavedRoute(id: "r1", transitMethod: .line1, originStationID: "Roosevelt Station", destinationStationID: "Westlake Station")
        let r2 = SavedRoute(id: "r2", transitMethod: .line1, originStationID: "Northgate Station", destinationStationID: "UW Station")
        let r3 = SavedRoute(id: "r3", transitMethod: .line2, originStationID: "Westlake Station", destinationStationID: "Bellevue Downtown")

        var routes = [r1, r2, r3]
        routes = SavedRoute.togglingPin(routeID: "r3", in: routes)
        XCTAssertEqual(routes.map(\.id), ["r3", "r1", "r2"])
        XCTAssertTrue(routes[0].isPinned)

        routes = SavedRoute.togglingPin(routeID: "r2", in: routes)
        XCTAssertEqual(routes.map(\.id), ["r2", "r3", "r1"])
        XCTAssertEqual(routes.map(\.isPinned), [true, true, false])

        // 3. Reordering within pinned group works, and dragging across the pin boundary clamps within the route's group.
        routes = SavedRoute.reordering(movingID: "r2", over: "r3", in: routes)
        XCTAssertEqual(routes.map(\.id), ["r3", "r2", "r1"])

        // Attempting to drag pinned r3 below unpinned r1 clamps to end of pinned group (index 1).
        routes = SavedRoute.reordering(movingID: "r3", over: "r1", in: routes)
        XCTAssertEqual(routes.map(\.id), ["r2", "r3", "r1"])
        XCTAssertEqual(routes.map(\.isPinned), [true, true, false])

        // Attempting to drag unpinned r1 above pinned r2 keeps r1 in unpinned group.
        routes = SavedRoute.reordering(movingID: "r1", over: "r2", in: routes)
        XCTAssertEqual(routes.map(\.id), ["r2", "r3", "r1"])

        // 4. Reversing direction preserves `isPinned`.
        XCTAssertTrue(routes[0].reversedDirection().isPinned)

        // 5. Unpinning moves route to top of unpinned section.
        routes = SavedRoute.togglingPin(routeID: "r2", in: routes)
        XCTAssertEqual(routes.map(\.id), ["r3", "r2", "r1"])
        XCTAssertEqual(routes.map(\.isPinned), [true, false, false])

        // 6. Nearest-origin sorting floats routes departing from the closest station without mutating stored order.
        let westlakeCoord = try XCTUnwrap(TransitStation.stationPair(id: "Westlake Station")?.centerCoordinate)
        let nearWestlake = CLLocation(latitude: westlakeCoord.latitude, longitude: westlakeCoord.longitude)
        let nearestOrdered = SavedRoute.sortedByNearestOrigin([r1, r2, r3], to: nearWestlake)
        XCTAssertEqual(nearestOrdered.first?.id, "r3")
        XCTAssertEqual(
            SavedRoute.nearestOriginStationID(in: [r1, r2, r3], to: nearWestlake),
            "Westlake Station"
        )
        XCTAssertEqual(SavedRoute.sortedByNearestOrigin([r1, r2, r3], to: nil).map(\.id), ["r1", "r2", "r3"])
    }

    func testSavedRouteReorderGeometryHandlesVariableHeightsMidpointsPinBoundsAndAtomicCommit() {
        let baseOrder = ["p1", "p2", "u1", "u2", "u3"]
        let heights: [String: CGFloat] = [
            "p1": 120,
            "p2": 140,
            "u1": 130,
            "u2": 190, // e.g., expanded Plan drawer
            "u3": 120,
        ]
        let spacing: CGFloat = 13

        let tops = SavedRouteReorderGeometry.topOffsets(order: baseOrder, heights: heights, spacing: spacing)
        XCTAssertEqual(tops["p1"]!, 0, accuracy: 0.01)
        XCTAssertEqual(tops["p2"]!, 133, accuracy: 0.01)
        XCTAssertEqual(tops["u1"]!, 286, accuracy: 0.01)
        XCTAssertEqual(tops["u2"]!, 429, accuracy: 0.01)
        XCTAssertEqual(tops["u3"]!, 632, accuracy: 0.01)

        // Dragging u3 (top=632, mid=692) upward by -200 -> mid=492, which crosses u2's mid (429 + 95 = 524)
        // so u3 moves above u2 into index 3, while staying below u1 (mid = 286 + 65 = 351).
        let afterFirstCross = SavedRouteReorderGeometry.updatedOrder(
            draggedID: "u3",
            dragOffsetY: -200,
            baseOrder: baseOrder,
            currentProposedOrder: baseOrder,
            pinnedCount: 2,
            heights: heights,
            spacing: spacing
        )
        XCTAssertEqual(afterFirstCross, ["p1", "p2", "u1", "u3", "u2"])

        // Dragging u3 far upward (-600) must cross u1 into index 2, but NEVER cross into pinned indices 0..1.
        let clampedAtPinBoundary = SavedRouteReorderGeometry.updatedOrder(
            draggedID: "u3",
            dragOffsetY: -600,
            baseOrder: baseOrder,
            currentProposedOrder: afterFirstCross,
            pinnedCount: 2,
            heights: heights,
            spacing: spacing
        )
        XCTAssertEqual(clampedAtPinBoundary, ["p1", "p2", "u3", "u1", "u2"])

        // Rubber-band resistance softens pull past the pin boundary instead of letting u3 fly over p1.
        let rubberOffset = SavedRouteReorderGeometry.rubberBandedOffsetY(
            rawOffsetY: -600,
            draggedID: "u3",
            baseOrder: baseOrder,
            pinnedCount: 2,
            heights: heights,
            spacing: spacing
        )
        // Minimum unpinned topY is u1's top (286), so exact boundary offset is 286 - 632 = -346.
        // Rubber-band allows at most -34pt overshoot beyond -346.
        XCTAssertLessThan(rubberOffset, -346)
        XCTAssertGreaterThan(rubberOffset, -380)

        // Atomic commit applies ordered IDs cleanly while preserving pinned-first invariant.
        let routes = [
            SavedRoute(id: "p1", transitMethod: .line1, originStationID: "Roosevelt Station", destinationStationID: "Westlake Station", isPinned: true),
            SavedRoute(id: "p2", transitMethod: .line1, originStationID: "Northgate Station", destinationStationID: "UW Station", isPinned: true),
            SavedRoute(id: "u1", transitMethod: .line1, originStationID: "Capitol Hill Station", destinationStationID: "SeaTac/Airport Station"),
            SavedRoute(id: "u2", transitMethod: .line2, originStationID: "Westlake Station", destinationStationID: "Bellevue Downtown"),
            SavedRoute(id: "u3", transitMethod: .line1, originStationID: "UW Station", destinationStationID: "Westlake Station"),
        ]
        let committed = SavedRoute.applyingActiveOrder(clampedAtPinBoundary, to: routes)
        XCTAssertEqual(committed.map(\.id), ["p1", "p2", "u3", "u1", "u2"])
    }

    func testDeveloperReplyMessageParsingBuildGatingAndDismissLifecycle() throws {
        let suiteName = "DeveloperReplyTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // 1. Reject missing or blank required fields.
        XCTAssertNil(DeveloperReplyMessage.from(id: "bad-1", firestoreData: ["title": "  ", "body": "Hi"]))
        XCTAssertNil(DeveloperReplyMessage.from(id: "bad-2", firestoreData: ["title": "Hi", "body": ""]))

        // 2. Parse valid message with defaults & optional fields.
        let t1 = Date(timeIntervalSince1970: 1_760_000_000)
        let t2 = Date(timeIntervalSince1970: 1_760_000_500)
        let msgBuild14 = try XCTUnwrap(
            DeveloperReplyMessage.from(
                id: "msg-14",
                firestoreData: [
                    "title": "Clear & Tinted Widget Fixed!",
                    "body": "Thanks for reporting this — fixed in Build 14.",
                    "badge": "FIXED IN BUILD 14",
                    "quotedFeedback": "The widget under clear or tinted...",
                    "minBuildNumber": 14,
                    "createdAt": t2,
                ]
            )
        )
        XCTAssertEqual(msgBuild14.senderLabel, DeveloperReplyMessage.defaultSenderLabel)
        XCTAssertEqual(msgBuild14.badge, "FIXED IN BUILD 14")
        XCTAssertEqual(msgBuild14.minBuildNumber, 14)

        let msgAnyBuild = try XCTUnwrap(
            DeveloperReplyMessage.from(
                id: "msg-any",
                firestoreData: [
                    "title": "Thanks for testing!",
                    "body": "We appreciate your feedback.",
                    "createdAt": t1,
                ]
            )
        )

        let alreadyReadRemote = try XCTUnwrap(
            DeveloperReplyMessage.from(
                id: "msg-read",
                firestoreData: [
                    "title": "Old Note",
                    "body": "Already read.",
                    "createdAt": t2,
                    "readAt": t2,
                ]
            )
        )

        let service = FeedbackService(defaults: defaults, observeSystemEvents: false)

        // 3. On Build 13, msgBuild14 is gated out; msgAnyBuild surfaces; alreadyReadRemote is ignored.
        service.applyIncomingDeveloperReplies([msgBuild14, msgAnyBuild, alreadyReadRemote], forUID: "u-test", currentBuildNumber: 13)
        XCTAssertEqual(service.activeDeveloperReply?.id, "msg-any")

        // 4. On Build 14, newest eligible message (msgBuild14) surfaces; dismissing it persists local read state
        //    and advances cleanly to the remaining unread message.
        service.stopListeningForDeveloperReplies()
        service.applyIncomingDeveloperReplies([msgBuild14, msgAnyBuild, alreadyReadRemote], forUID: "u-test", currentBuildNumber: 14)
        XCTAssertEqual(service.activeDeveloperReply?.id, "msg-14")

        service.dismissDeveloperReply(msgBuild14, forUID: "u-test")
        XCTAssertTrue(service.locallyReadDeveloperReplyIDs(forUID: "u-test").contains("msg-14"))
        XCTAssertEqual(service.activeDeveloperReply?.id, "msg-any")

        // 5. Dismissing the last unread message clears activeDeveloperReply; re-receiving same snapshot never re-shows them.
        service.dismissDeveloperReply(msgAnyBuild, forUID: "u-test")
        XCTAssertNil(service.activeDeveloperReply)

        service.applyIncomingDeveloperReplies([msgBuild14, msgAnyBuild, alreadyReadRemote], forUID: "u-test", currentBuildNumber: 14)
        XCTAssertNil(service.activeDeveloperReply)
    }

    func testSavedRouteInferredTransitMethodFromStops() {
        let westlake = TransitStation.stationPair(id: "Westlake Station")
        let northgate = TransitStation.stationPair(id: "Northgate Station")
        let seatac = TransitStation.stationPair(id: "SeaTac/Airport Station")
        let bellevue = TransitStation.stationPair(id: "Bellevue Downtown")

        // Shared corridor (both on 1 & 2 Line) infers .line1 (with isSharedCorridor == true)
        XCTAssertEqual(SavedRoute.inferredTransitMethod(origin: northgate, destination: westlake), .line1)
        // 1 Line branch
        XCTAssertEqual(SavedRoute.inferredTransitMethod(origin: westlake, destination: seatac), .line1)
        // 2 Line branch
        XCTAssertEqual(SavedRoute.inferredTransitMethod(origin: westlake, destination: bellevue), .line2)
        // Cross-branch (1 Line south + 2 Line Eastside) returns nil
        XCTAssertNil(SavedRoute.inferredTransitMethod(origin: seatac, destination: bellevue))
        // Identical stop returns nil
        XCTAssertNil(SavedRoute.inferredTransitMethod(origin: westlake, destination: westlake))
    }

    func testStationPickerResolvedHomeMethodAndAllFilter() throws {
        XCTAssertEqual(TransitMethod.stationPickerMethods, [.allRail, .line1, .line2])

        let westlake = try XCTUnwrap(TransitStation.stationPair(id: "Westlake Station"))
        let seatac = try XCTUnwrap(TransitStation.stationPair(id: "SeaTac/Airport Station"))
        let bellevue = try XCTUnwrap(TransitStation.stationPair(id: "Bellevue Downtown"))

        // Single-line stations always resolve to their serving line regardless of picker filter
        XCTAssertEqual(TransitMethod.resolvedHomeMethod(for: seatac, pickerFilter: .allRail), .line1)
        XCTAssertEqual(TransitMethod.resolvedHomeMethod(for: seatac, pickerFilter: .line2), .line1)
        XCTAssertEqual(TransitMethod.resolvedHomeMethod(for: bellevue, pickerFilter: .allRail), .line2)
        XCTAssertEqual(TransitMethod.resolvedHomeMethod(for: bellevue, pickerFilter: .line1), .line2)

        // Shared 1 & 2 Line stations preserve the user's selected picker filter (All, 1 Line, or 2 Line)
        XCTAssertEqual(TransitMethod.resolvedHomeMethod(for: westlake, pickerFilter: .allRail), .allRail)
        XCTAssertEqual(TransitMethod.resolvedHomeMethod(for: westlake, pickerFilter: .line1), .line1)
        XCTAssertEqual(TransitMethod.resolvedHomeMethod(for: westlake, pickerFilter: .line2), .line2)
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

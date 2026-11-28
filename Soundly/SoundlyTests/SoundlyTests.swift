//
//  SoundlyTests.swift
//  SoundlyTests
//
//  Created by Marcus Curry on 3/18/26.
//

import XCTest
@testable import Soundly
import CoreLocation
import UIKit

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
        defaults.set(false, forKey: SharedStore.hapticsEnabledKey)
        defaults.set(999, forKey: SharedStore.autoRefreshIntervalKey)
        defaults.set(-5, forKey: SharedStore.liveActivityDismissDelayKey)
        defaults.set("not-json", forKey: SharedStore.savedRoutesKey)

        let snapshot = UserPreferencesSnapshot.from(defaults: defaults)
        XCTAssertEqual(snapshot.selectedStationID, "Roosevelt Station")
        XCTAssertEqual(snapshot.selectedTransitMethod, TransitMethod.line1.rawValue)
        XCTAssertEqual(snapshot.appTheme, AppTheme.system.rawValue)
        XCTAssertEqual(snapshot.distanceUnit, "miles")
        XCTAssertFalse(snapshot.hapticsEnabled)
        XCTAssertEqual(snapshot.autoRefreshInterval, 30)
        XCTAssertEqual(snapshot.liveActivityDismissDelay, 120)
        XCTAssertEqual(snapshot.savedRoutesJson, "[]")

        let targetSuite = "SoundlyTests.TargetPreferences.\(UUID().uuidString)"
        let targetDefaults = try XCTUnwrap(UserDefaults(suiteName: targetSuite))
        defer { targetDefaults.removePersistentDomain(forName: targetSuite) }

        snapshot.apply(to: targetDefaults)
        XCTAssertEqual(targetDefaults.string(forKey: SharedStore.selectedStationIDKey), "Roosevelt Station")
        XCTAssertFalse(targetDefaults.bool(forKey: SharedStore.hapticsEnabledKey))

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
    }

    func testProAppAccountTokenIsDeterministicUUIDAndDeepLinkMatches() throws {
        let tokenA = try XCTUnwrap(ProAccessRules.appAccountToken(forFirebaseUID: "firebase-user-123"))
        let tokenB = try XCTUnwrap(ProAccessRules.appAccountToken(forFirebaseUID: "firebase-user-123"))
        let tokenOther = try XCTUnwrap(ProAccessRules.appAccountToken(forFirebaseUID: "firebase-user-999"))

        XCTAssertEqual(tokenA, tokenB)
        XCTAssertNotEqual(tokenA, tokenOther)
        XCTAssertNil(ProAccessRules.appAccountToken(forFirebaseUID: "   "))

        XCTAssertTrue(ProDeepLink.isPaywallURL(ProDeepLink.paywallURL))
        XCTAssertFalse(ProDeepLink.isPaywallURL(URL(string: "https://soundly.rozar.net")!))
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

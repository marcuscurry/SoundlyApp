//
//  MarketingScreenshotTests.swift
//  SoundlyUITests
//
//  Captures real app screens for marketing (Soundly/Marketing/app-screens).
//  Run: xcodebuild test -scheme Soundly -only-testing:SoundlyUITests/MarketingScreenshotTests
//

import XCTest

final class MarketingScreenshotTests: XCTestCase {

    private let outDir = "/tmp/soundly_shots"

    override func setUpWithError() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["SOUNDLY_CAPTURE_MARKETING"] == "1",
            "Set SOUNDLY_CAPTURE_MARKETING=1 to run live marketing screenshot capture."
        )
        continueAfterFailure = true
        try? FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
    }

    private func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        try? s.pngRepresentation.write(to: URL(fileURLWithPath: "\(outDir)/\(name).png"))
        let a = XCTAttachment(screenshot: s); a.name = name; a.lifetime = .keepAlways; add(a)
    }

    private func dump(_ app: XCUIApplication, _ name: String) {
        try? app.debugDescription.write(toFile: "\(outDir)/\(name).txt", atomically: true, encoding: .utf8)
    }

    @MainActor
    func testCaptureMarketingScreens() throws {
        let app = XCUIApplication()
        app.launch()

        let guest = app.buttons["Continue without Account"]
        if guest.waitForExistence(timeout: 8) { guest.tap() }
        sleep(6) // let live arrivals load
        shot("01_home"); dump(app, "01_home")

        // Visit every tab in the tab bar
        let tabs = app.tabBars.buttons
        for i in 0..<tabs.count {
            let tab = tabs.element(boundBy: i)
            let label = tab.label.replacingOccurrences(of: " ", with: "_")
            tab.tap(); sleep(3)
            shot(String(format: "02_tab%02d_%@", i, label)); dump(app, "02_tab\(i)_\(label)")
        }
        if tabs.count > 0 { tabs.element(boundBy: 0).tap(); sleep(2) }

        // Scroll the home screen for more arrivals
        app.swipeUp(); sleep(2); shot("03_home_scrolled")
        app.swipeDown(); sleep(1)
    }

    /// Picks a station, captures live arrivals, then tries to start a Live Activity
    /// and capture it on the Lock Screen / Dynamic Island.
    @MainActor
    func testCaptureStationAndLiveActivity() throws {
        let app = XCUIApplication()
        app.launch()
        let guest = app.buttons["Continue without Account"]
        if guest.waitForExistence(timeout: 6) { guest.tap() }
        sleep(2)
        let skip = app.buttons["Skip quick-start guide"]
        if skip.waitForExistence(timeout: 3) { skip.tap(); sleep(1) }

        let station = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'University of Washington Station'")).firstMatch
        if !station.waitForExistence(timeout: 4) { app.swipeUp(); sleep(1) }
        if station.exists { station.tap() }
        sleep(8) // live arrivals
        shot("10_station"); dump(app, "10_station")
        app.swipeUp(); sleep(2); shot("11_station_scrolled"); dump(app, "11_station_scrolled")
        app.swipeUp(); sleep(2); shot("12_station_scrolled2"); dump(app, "12_station_scrolled2")
        app.swipeDown(); app.swipeDown(); app.swipeDown(); sleep(2)

        // Try to start a Live Activity / watch a train
        let candidates = ["Watch", "Live Activity", "Start Live Activity", "Watch this train", "Track"]
        var started = false
        for c in candidates where !started {
            let b = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", c)).firstMatch
            if b.exists && b.isHittable { b.tap(); started = true; sleep(3); shot("13_after_watch_tap"); dump(app, "13_after_watch_tap") }
        }
        // Allow any permission / confirmation alerts
        for label in ["Allow", "Start", "Watch", "OK"] {
            let a = app.buttons[label]; if a.exists && a.isHittable { a.tap(); sleep(2) }
        }
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for label in ["Allow", "Allow While Using App"] {
            let a = springboard.buttons[label]; if a.exists { a.tap(); sleep(2) }
        }
        sleep(2); shot("14_in_app_after")

        // Home screen -> Dynamic Island compact
        XCUIDevice.shared.press(.home); sleep(3); shot("15_home_dynamic_island")
    }

    /// Captures real Saved Routes list + interactive Link Map Carousel with seeded routes.
    @MainActor
    func testCaptureSavedRoutesAndMap() throws {
        let app = XCUIApplication()
        app.launch()
        let guest = app.buttons["Continue without Account"]
        if guest.waitForExistence(timeout: 6) { guest.tap() }
        sleep(2)

        let savedTab = app.tabBars.buttons["Saved Routes"]
        if savedTab.waitForExistence(timeout: 6) { savedTab.tap() }
        sleep(6) // let live route estimates load
        shot("20_saved_routes_list")

        let mapBtn = app.buttons["Open map carousel"]
        if mapBtn.waitForExistence(timeout: 6) {
            mapBtn.tap()
            sleep(6) // let MapKit tiles + corridor polyline settle
            shot("21_saved_routes_map_1")

            // Swipe the bottom carousel card to the second saved route
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.82, dy: 0.78))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.78))
            start.press(forDuration: 0.05, thenDragTo: end)
            sleep(4)
            shot("22_saved_routes_map_2")
        }
    }

    /// Starts a real Live Activity from a Saved Route Watch chip, then captures
    /// the compact Dynamic Island, expanded Dynamic Island, and Lock Screen Live Activity banner.
    @MainActor
    func testCaptureLiveActivityAndDynamicIsland() throws {
        let app = XCUIApplication()
        app.launch()
        let guest = app.buttons["Continue without Account"]
        if guest.waitForExistence(timeout: 5) { guest.tap() }
        sleep(2)

        let savedTab = app.tabBars.buttons["Saved Routes"]
        if savedTab.waitForExistence(timeout: 6) { savedTab.tap() }
        sleep(5)

        let watchBtn = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Watch '")).firstMatch
        XCTAssertTrue(watchBtn.waitForExistence(timeout: 8), "Expected a Watch train chip on Saved Routes")
        watchBtn.tap()
        sleep(2)

        // Allow notifications if prompted
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for label in ["Allow", "Allow While Using App"] {
            let alertBtn = springboard.buttons[label]
            if alertBtn.waitForExistence(timeout: 2) { alertBtn.tap(); sleep(1) }
        }
        sleep(2)
        shot("30_watching_in_app")

        // Go to Home Screen -> compact Dynamic Island
        XCUIDevice.shared.press(.home)
        sleep(3)
        shot("31_dynamic_island_compact")

        // Long-press Dynamic Island -> expanded Dynamic Island
        let island = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.025))
        island.press(forDuration: 0.8)
        sleep(2)
        shot("32_dynamic_island_expanded")

        // Tap outside to collapse Dynamic Island
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)).tap()
        sleep(1)

        // Pull down Notification Center / Lock Screen to reveal full Live Activity banner
        let topDragStart = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.01))
        let topDragEnd = springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.85))
        topDragStart.press(forDuration: 0.05, thenDragTo: topDragEnd)
        sleep(2)
        shot("33_lock_screen_live_activity")
    }
}

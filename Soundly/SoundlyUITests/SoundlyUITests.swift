//
//  SoundlyUITests.swift
//  SoundlyUITests
//
//  Created by Marcus Curry on 3/18/26.
//

import XCTest

final class SoundlyUITests: XCTestCase {

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.

        // In UI tests it is usually best to stop immediately when a failure occurs.
        continueAfterFailure = false

        // In UI tests it’s important to set the initial state - such as interface orientation - required for your tests before they run. The setUp method is a good place to do this.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    @MainActor
    func testAuthGateSmokeFlow() throws {
        let app = XCUIApplication()
        app.launchArguments.append("-SoundlyForceAuthGate")
        app.launch()

        XCTAssertTrue(app.staticTexts["SOUNDLY"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.textFields["Email"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.secureTextFields["Password"].exists)
        XCTAssertTrue(app.buttons["Continue with Apple"].exists)
        XCTAssertTrue(app.buttons["Continue with Google"].exists)
        XCTAssertTrue(app.buttons["Continue without Account"].exists)
        XCTAssertTrue(app.buttons["Forgot password?"].exists)

        // Toggle to Create Account mode and confirm sign-up fields appear.
        let createAccountToggle = app.buttons["Create Account"].firstMatch
        XCTAssertTrue(createAccountToggle.waitForExistence(timeout: 5))
        createAccountToggle.tap()
        XCTAssertTrue(app.textFields["Name (optional)"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.secureTextFields["Confirm password"].exists)

        // Toggle back to Sign In mode and confirm sign-up-only field disappears.
        app.buttons["Sign In"].firstMatch.tap()
        XCTAssertFalse(app.textFields["Name (optional)"].waitForExistence(timeout: 2))

        // Open and dismiss Password Reset sheet.
        app.buttons["Forgot password?"].tap()
        XCTAssertTrue(app.navigationBars["Reset Password"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Send Reset Link"].exists)
        app.buttons["Done"].tap()
        XCTAssertTrue(app.staticTexts["SOUNDLY"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testSavedRoutesHoldDragReorderAndSwipeActions() throws {
        let app = XCUIApplication()
        app.launchArguments.append("-SoundlyForceAuthGate")
        app.launch()

        // Enter Guest Mode so we have a clean local session without requiring cloud auth.
        let guestButton = app.buttons["Continue without Account"]
        XCTAssertTrue(guestButton.waitForExistence(timeout: 12))
        guestButton.tap()

        // Switch to Saved Routes tab.
        let savedRoutesTab = app.tabBars.buttons["Saved Routes"]
        XCTAssertTrue(savedRoutesTab.waitForExistence(timeout: 12))
        savedRoutesTab.tap()

        // Ensure at least 3 saved routes exist so we can verify real hold-to-lift drag reordering.
        let routeNames = ["Alpha Route", "Beta Route", "Gamma Route"]
        for name in routeNames {
            if app.staticTexts[name].exists { continue }
            let addFirst = app.buttons["Add Your First Route"]
            let addAnother = app.buttons["saved-routes-add-button"]
            if addFirst.waitForExistence(timeout: 2) {
                addFirst.tap()
            } else {
                var found = addAnother.waitForExistence(timeout: 2) && addAnother.isHittable
                for _ in 0..<3 where !found {
                    app.swipeUp()
                    found = addAnother.waitForExistence(timeout: 2) && addAnother.isHittable
                }
                XCTAssertTrue(addAnother.exists, "Expected Add New Route footer card to exist")
                addAnother.tap()
            }

            let nameField = app.textFields.firstMatch
            XCTAssertTrue(nameField.waitForExistence(timeout: 5))
            nameField.tap()
            nameField.typeText(name)

            let saveButton = app.buttons["Save"]
            XCTAssertTrue(saveButton.waitForExistence(timeout: 5))
            saveButton.tap()
            XCTAssertTrue(app.staticTexts[name].waitForExistence(timeout: 6))
        }

        // Dismiss any onboarding guide bubble so all 3 cards sit cleanly above the tab bar.
        if app.buttons["Skip guide"].exists {
            app.buttons["Skip guide"].tap()
        } else if app.buttons["Got it"].exists {
            app.buttons["Got it"].tap()
        }
        for _ in 0..<3 where !app.staticTexts["Alpha Route"].isHittable {
            app.swipeDown()
        }

        let alpha = app.staticTexts["Alpha Route"].firstMatch
        let beta = app.staticTexts["Beta Route"].firstMatch
        let gamma = app.staticTexts["Gamma Route"].firstMatch
        XCTAssertTrue(alpha.waitForExistence(timeout: 5))
        XCTAssertTrue(beta.waitForExistence(timeout: 5))
        XCTAssertTrue(gamma.waitForExistence(timeout: 5))

        // Capture initial screenshot for visual inspection.
        let beforeAttach = XCTAttachment(screenshot: app.screenshot())
        beforeAttach.name = "01_SavedRoutes_BeforeReorder"
        beforeAttach.lifetime = .keepAlways
        add(beforeAttach)

        // Sort routes dynamically by current screen Y so the test works cleanly across repeated runs.
        let orderedPairs: [(name: String, element: XCUIElement)] = [
            ("Alpha Route", alpha),
            ("Beta Route", beta),
            ("Gamma Route", gamma),
        ].sorted { $0.element.frame.minY < $1.element.frame.minY }

        let topItem = orderedPairs[0]
        let middleItem = orderedPairs[1]
        let bottomItem = orderedPairs[2]

        // Hold the bottom card (~0.40s to trigger 0.22s lift) and drag smoothly above the top card.
        let bottomCenter = bottomItem.element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let aboveTop = topItem.element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15))
        bottomCenter.press(forDuration: 0.40, thenDragTo: aboveTop, withVelocity: .slow, thenHoldForDuration: 0.05)

        // Wait briefly for the 0.29s drop-settle glide and atomic commit.
        Thread.sleep(forTimeInterval: 0.8)

        let afterReorderAttach = XCTAttachment(screenshot: app.screenshot())
        afterReorderAttach.name = "02_SavedRoutes_AfterReorder"
        afterReorderAttach.lifetime = .keepAlways
        add(afterReorderAttach)

        XCTAssertLessThan(
            bottomItem.element.frame.minY,
            topItem.element.frame.minY,
            "\(bottomItem.name) should now be positioned above \(topItem.name) after hold-and-drag reorder"
        )

        // Swipe right across the full card width on the middle card to full-swipe Pin it to the top.
        let screenWidth = app.frame.width
        let windowRoot = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
        let pinTargetY = middleItem.element.frame.midY
        let pinSwipeStart = windowRoot.withOffset(CGVector(dx: screenWidth * 0.14, dy: pinTargetY))
        let pinSwipeEnd = windowRoot.withOffset(CGVector(dx: screenWidth * 0.86, dy: pinTargetY))
        pinSwipeStart.press(forDuration: 0.04, thenDragTo: pinSwipeEnd, withVelocity: .default, thenHoldForDuration: 0)
        Thread.sleep(forTimeInterval: 0.65)

        let afterPinAttach = XCTAttachment(screenshot: app.screenshot())
        afterPinAttach.name = "03_SavedRoutes_AfterSwipePin"
        afterPinAttach.lifetime = .keepAlways
        add(afterPinAttach)

        XCTAssertLessThan(
            middleItem.element.frame.minY,
            bottomItem.element.frame.minY,
            "Pinned \(middleItem.name) should move to the very top above \(bottomItem.name)"
        )

        // Unpin it again via swipe right so repeated test runs stay clean in the unpinned group.
        let unpinY = middleItem.element.frame.midY
        windowRoot.withOffset(CGVector(dx: screenWidth * 0.14, dy: unpinY))
            .press(forDuration: 0.04, thenDragTo: windowRoot.withOffset(CGVector(dx: screenWidth * 0.86, dy: unpinY)), withVelocity: .default, thenHoldForDuration: 0)
        Thread.sleep(forTimeInterval: 0.5)

        // Swipe left across topItem's card to reveal red Delete pill, tap it, and confirm alert appears (then cancel).
        let deleteTargetY = topItem.element.frame.midY
        let deleteSwipeStart = windowRoot.withOffset(CGVector(dx: screenWidth * 0.86, dy: deleteTargetY))
        let deleteSwipeEnd = windowRoot.withOffset(CGVector(dx: screenWidth * 0.42, dy: deleteTargetY))
        deleteSwipeStart.press(forDuration: 0.04, thenDragTo: deleteSwipeEnd, withVelocity: .default, thenHoldForDuration: 0)
        Thread.sleep(forTimeInterval: 0.45)

        let afterSwipeDeleteAttach = XCTAttachment(screenshot: app.screenshot())
        afterSwipeDeleteAttach.name = "04_SavedRoutes_SwipeDeleteRevealed"
        afterSwipeDeleteAttach.lifetime = .keepAlways
        add(afterSwipeDeleteAttach)

        let deleteButton = app.buttons["Delete \(topItem.name)"].firstMatch
        XCTAssertTrue(deleteButton.waitForExistence(timeout: 3))
        deleteButton.tap()

        let alert = app.alerts["Delete Route?"]
        XCTAssertTrue(alert.waitForExistence(timeout: 3))
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(topItem.element.exists, "Canceling delete confirmation should keep \(topItem.name)")

        // Verify Nearest toggle is accessible and toggles cleanly without crashing.
        let nearestButton = app.buttons["saved-routes-nearest-toggle"]
        XCTAssertTrue(nearestButton.waitForExistence(timeout: 3))
        nearestButton.tap()
        Thread.sleep(forTimeInterval: 0.3)
        nearestButton.tap()
    }

    @MainActor
    func testLaunchPerformance() throws {
        // This measures how long it takes to launch your application.
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            XCUIApplication().launch()
        }
    }
}

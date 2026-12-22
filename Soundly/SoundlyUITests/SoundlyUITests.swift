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
    func testLaunchPerformance() throws {
        // This measures how long it takes to launch your application.
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            XCUIApplication().launch()
        }
    }
}

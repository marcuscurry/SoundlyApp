//
//  SubscriptionManagerStoreKitTests.swift
//  SoundlyTests
//
//  End-to-end StoreKit 2 tests for Soundly Pro using a local `SKTestSession`
//  backed by `SoundlyPro.storekit`. Covers purchase, renewal, restore, and
//  expiry → free-tier downgrade without touching the App Store.
//

import StoreKit
import StoreKitTest
import XCTest
@testable import Soundly

@MainActor
final class SubscriptionManagerStoreKitTests: XCTestCase {
    private let uid = "storekit-test-user"
    private var session: SKTestSession!
    private var defaults: UserDefaults!
    private var defaultsSuiteName: String!
    private var manager: SubscriptionManager!

    // MARK: - Lifecycle

    override func setUp() async throws {
        try await super.setUp()

        session = try SKTestSession(contentsOf: Self.storeKitConfigurationURL())
        session.resetToDefaultState()
        session.clearTransactions()
        session.disableDialogs = true
        session.askToBuyEnabled = false
        session.timeRate = .realTime

        defaultsSuiteName = "SubscriptionManagerStoreKitTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: defaultsSuiteName)

        // Isolated defaults + no launch args (so -SoundlyForcePro/-Free can't leak in) + no background
        // listeners (so every refresh in these tests is explicit and deterministic).
        manager = SubscriptionManager(defaults: defaults, launchArguments: [], startStoreKitListeners: false)
        await signIn(uid)
        // The test session's configuration is applied asynchronously; retry until all StoreKit products load.
        let expectedProductIDs = Set(SoundlyProProductID.allIDs)
        _ = await waitUntil(timeout: 5) {
            await self.manager.loadProductsIfNeeded(force: true)
            return Set(self.manager.products.map(\.id)) == expectedProductIDs
        }
        XCTAssertEqual(
            Set(manager.products.map(\.id)),
            Set(SoundlyProProductID.allIDs),
            "SoundlyPro.storekit should expose every SoundlyProProductID"
        )
    }

    override func tearDown() async throws {
        session?.clearTransactions()
        session = nil
        manager = nil
        if let defaultsSuiteName {
            defaults?.removePersistentDomain(forName: defaultsSuiteName)
        }
        defaults = nil
        try await super.tearDown()
    }

    // MARK: - Purchase

    func testStartsOnFreeTierWithNoTransactions() async {
        await manager.refreshEntitlements()

        XCTAssertFalse(manager.isPro)
        XCTAssertEqual(manager.activePlan, .free)
        XCTAssertNil(manager.expirationDate)
        XCTAssertFalse(ProAccessRules.isProEnabled(in: defaults))
    }

    func testPurchaseMonthlyUnlocksPro() async {
        let outcome = await manager.purchase(productID: .monthly, firebaseUID: uid)

        XCTAssertEqual(outcome, .purchased(.monthly))
        XCTAssertTrue(manager.isPro)
        XCTAssertEqual(manager.activePlan, .monthly)
        XCTAssertNotNil(manager.expirationDate)
        XCTAssertTrue(manager.hasActiveAutoRenewingSubscription)
        XCTAssertEqual(manager.statusMessage, "Welcome to Soundly Pro!")
        XCTAssertTrue(ProAccessRules.isProEnabled(in: defaults), "Widgets/feature gates read this flag")
    }

    func testPurchaseAnnualStartsFreeTrialAndConsumesEligibility() async {
        XCTAssertNotNil(
            manager.eligibleFreeTrialDuration(for: .annual),
            "New users should be offered the 1-month Commuter trial"
        )

        let outcome = await manager.purchase(productID: .annual, firebaseUID: uid)

        XCTAssertEqual(outcome, .purchased(.annual))
        XCTAssertEqual(manager.activePlan, .annual)
        XCTAssertNil(
            manager.eligibleFreeTrialDuration(for: .annual),
            "Trial eligibility must be consumed after the first annual purchase"
        )

        let latest = await latestVerifiedTransaction(for: .annual)
        if #available(iOS 17.2, *) {
            XCTAssertEqual(latest?.offer?.type, .introductory, "First annual period should be the free trial")
        }
    }

    func testPurchaseLifetimeWhileSubscribedPromptsToCancelRecurring() async {
        _ = await manager.purchase(productID: .monthly, firebaseUID: uid)
        XCTAssertTrue(manager.hasActiveAutoRenewingSubscription)

        let outcome = await manager.purchase(productID: .lifetime, firebaseUID: uid)

        XCTAssertEqual(outcome, .purchased(.lifetime))
        XCTAssertEqual(manager.activePlan, .lifetime)
        XCTAssertNil(manager.expirationDate, "Lifetime has no expiration")
        XCTAssertTrue(manager.shouldPromptCancelRecurringAfterLifetime)
    }

    func testLifetimeWithoutPriorSubscriptionDoesNotPrompt() async {
        let outcome = await manager.purchase(productID: .lifetime, firebaseUID: uid)

        XCTAssertEqual(outcome, .purchased(.lifetime))
        XCTAssertFalse(manager.shouldPromptCancelRecurringAfterLifetime)
    }

    // MARK: - Renewal

    func testForcedRenewalKeepsMonthlyProActive() async throws {
        _ = await manager.purchase(productID: .monthly, firebaseUID: uid)
        let originalTransaction = await latestVerifiedTransaction(for: .monthly)
        let originalExpiration = try XCTUnwrap(manager.expirationDate)

        try session.forceRenewalOfSubscription(productIdentifier: SoundlyProProductID.monthly.rawValue)

        let renewed = await waitUntil {
            await self.latestVerifiedTransaction(for: .monthly)?.id != originalTransaction?.id
        }
        XCTAssertTrue(renewed, "Expected a new renewal transaction")

        await manager.refreshEntitlements()
        XCTAssertTrue(manager.isPro)
        XCTAssertEqual(manager.activePlan, .monthly)
        XCTAssertTrue(manager.hasActiveAutoRenewingSubscription)
        let renewedExpiration = try XCTUnwrap(manager.expirationDate)
        XCTAssertGreaterThanOrEqual(renewedExpiration, originalExpiration)
    }

    func testAnnualTrialConvertsToPaidOnRenewal() async throws {
        _ = await manager.purchase(productID: .annual, firebaseUID: uid)
        let trialTransaction = await latestVerifiedTransaction(for: .annual)

        try session.forceRenewalOfSubscription(productIdentifier: SoundlyProProductID.annual.rawValue)

        let renewed = await waitUntil {
            await self.latestVerifiedTransaction(for: .annual)?.id != trialTransaction?.id
        }
        XCTAssertTrue(renewed, "Expected the trial to renew into a paid period")

        await manager.refreshEntitlements()
        XCTAssertEqual(manager.activePlan, .annual)
        if #available(iOS 17.2, *) {
            let paid = await latestVerifiedTransaction(for: .annual)
            XCTAssertNil(paid?.offer, "Renewal after the trial should be a regular paid period")
        }
    }

    func testBillingRetryOnRenewalIsSurfaced() async throws {
        _ = await manager.purchase(productID: .monthly, firebaseUID: uid)
        session.shouldEnterBillingRetryOnRenewal = true

        try session.forceRenewalOfSubscription(productIdentifier: SoundlyProProductID.monthly.rawValue)

        let inRetry = await waitUntil {
            await self.manager.refreshEntitlements()
            return self.manager.isInBillingRetry
        }
        XCTAssertTrue(inRetry, "Settings/paywall billing-retry banner depends on this flag")
    }

    // MARK: - Restore

    func testRestoreAfterSignOutAndSignInRestoresPro() async {
        _ = await manager.purchase(productID: .annual, firebaseUID: uid)
        XCTAssertTrue(ProAccessRules.isProEnabled(in: defaults))

        // Signing out wipes the persisted Pro flag that widgets/feature gates read.
        manager.setActiveUser(uid: nil)
        XCTAssertFalse(ProAccessRules.isProEnabled(in: defaults))

        await signIn(uid)
        await manager.restorePurchases()

        XCTAssertTrue(manager.isPro)
        XCTAssertEqual(manager.activePlan, .annual)
        XCTAssertEqual(manager.statusMessage, "Restored \(ProPlanKind.annual.displayName).")
        XCTAssertNil(manager.errorMessage)
        XCTAssertTrue(ProAccessRules.isProEnabled(in: defaults))
    }

    func testRestoreLifetimeTransactionMadeOutsideTheApp() async throws {
        // Simulates a purchase that happened on another device / before reinstall.
        _ = try await session.buyProduct(
            identifier: SoundlyProProductID.lifetime.rawValue,
            options: [.appAccountToken(try XCTUnwrap(ProAccessRules.appAccountToken(forFirebaseUID: uid)))]
        )

        await manager.restorePurchases()

        XCTAssertEqual(manager.activePlan, .lifetime)
        XCTAssertEqual(manager.statusMessage, "Restored \(ProPlanKind.lifetime.displayName).")
    }

    func testRestoreWithNoPurchasesShowsError() async {
        await manager.restorePurchases()

        XCTAssertFalse(manager.isPro)
        XCTAssertNil(manager.statusMessage)
        XCTAssertEqual(manager.errorMessage, "No active Soundly Pro purchases were found for this Apple Account.")
    }

    func testPurchaseTaggedToAnotherAccountDoesNotUnlockPro() async throws {
        _ = try await session.buyProduct(
            identifier: SoundlyProProductID.lifetime.rawValue,
            options: [.appAccountToken(try XCTUnwrap(ProAccessRules.appAccountToken(forFirebaseUID: "someone-else")))]
        )

        await manager.restorePurchases()

        XCTAssertFalse(manager.isPro, "Entitlements tagged to another Soundly account must not leak")
        XCTAssertNotNil(manager.errorMessage)
    }

    // MARK: - Expiry → free-tier downgrade

    func testDisablingAutoRenewKeepsProActiveUntilExpiry() async throws {
        _ = await manager.purchase(productID: .monthly, firebaseUID: uid)
        XCTAssertTrue(manager.hasActiveAutoRenewingSubscription)

        let transaction = try XCTUnwrap(session.allTransactions().last)
        try session.disableAutoRenewForTransaction(identifier: transaction.identifier)

        let autoRenewDisabled = await waitUntil {
            await self.manager.refreshEntitlements()
            return !self.manager.hasActiveAutoRenewingSubscription
        }
        XCTAssertTrue(autoRenewDisabled)
        XCTAssertTrue(manager.isPro, "Cancelling auto-renew must keep Pro active until period expiry")
    }

    func testMonthlyExpiryDowngradesToFreeTier() async throws {
        _ = await manager.purchase(productID: .monthly, firebaseUID: uid)
        XCTAssertTrue(manager.isPro)

        try session.expireSubscription(productIdentifier: SoundlyProProductID.monthly.rawValue)

        let downgraded = await waitUntil {
            // SKTestSession.expireSubscription mutates Octane's store without always invalidating
            // storekitd's in-memory TransactionQuery cache; AppStore.sync() forces a fresh read.
            try? await AppStore.sync()
            await self.manager.refreshEntitlements()
            return !self.manager.isPro
        }
        XCTAssertTrue(downgraded, "Expired subscription should drop the user to the free tier")
        XCTAssertEqual(manager.activePlan, .free)
        XCTAssertNil(manager.expirationDate)
        XCTAssertFalse(manager.hasActiveAutoRenewingSubscription)
        assertFreeTierGates()
    }

    func testAnnualExpiryAfterTrialDowngradesToFreeTier() async throws {
        _ = await manager.purchase(productID: .annual, firebaseUID: uid)

        try session.expireSubscription(productIdentifier: SoundlyProProductID.annual.rawValue)

        let downgraded = await waitUntil {
            try? await AppStore.sync()
            await self.manager.refreshEntitlements()
            return !self.manager.isPro
        }
        XCTAssertTrue(downgraded)
        XCTAssertNil(manager.eligibleFreeTrialDuration(for: .annual), "Expired trial users don't get a second trial")
        assertFreeTierGates()
    }

    func testRefundRevokesPro() async throws {
        _ = await manager.purchase(productID: .lifetime, firebaseUID: uid)
        let transaction = try XCTUnwrap(session.allTransactions().last)

        try session.refundTransaction(identifier: transaction.identifier)

        let revoked = await waitUntil {
            await self.manager.refreshEntitlements()
            return !self.manager.isPro
        }
        XCTAssertTrue(revoked)
        assertFreeTierGates()
    }

    func testLifetimeSurvivesSubscriptionExpiry() async throws {
        _ = await manager.purchase(productID: .monthly, firebaseUID: uid)
        _ = await manager.purchase(productID: .lifetime, firebaseUID: uid)

        try session.expireSubscription(productIdentifier: SoundlyProProductID.monthly.rawValue)
        try? await AppStore.sync()
        await manager.refreshEntitlements()

        XCTAssertTrue(manager.isPro)
        XCTAssertEqual(manager.activePlan, .lifetime)
    }

    // MARK: - Offer Code Redemption

    func testRequestOfferCodeRedemptionDismissesActivePaywallBeforePresentingSheet() async {
        // Direct invocation from Settings (no paywall sheet open) presents immediately
        manager.requestOfferCodeRedemption(sheetDismissDelayNanoseconds: 0)
        XCTAssertTrue(manager.isPresentingOfferCodeRedemption)
        manager.isPresentingOfferCodeRedemption = false

        // Invocation while paywall sheet is presented dismisses paywall first to avoid modal collision
        manager.presentPaywall(trigger: .settingsBanner)
        XCTAssertEqual(manager.presentedPaywallTrigger, .settingsBanner)

        manager.requestOfferCodeRedemption(sheetDismissDelayNanoseconds: 40_000_000)
        XCTAssertNil(manager.presentedPaywallTrigger, "Paywall sheet must dismiss before system redeem sheet opens")
        XCTAssertFalse(manager.isPresentingOfferCodeRedemption)

        let presented = await waitUntil(timeout: 2) {
            self.manager.isPresentingOfferCodeRedemption
        }
        XCTAssertTrue(presented)
    }

    func testOfferCodeRedemptionUnlocksProClearsForceFreeOverrideAndSurfacesStatus() async throws {
        #if DEBUG
        manager.debugOverride = .forceFree
        XCTAssertFalse(manager.isPro)
        #endif

        manager.requestOfferCodeRedemption(sheetDismissDelayNanoseconds: 0)
        manager.isPresentingOfferCodeRedemption = false

        // Simulate Apple's out-of-process offer-code grant (arrives without appAccountToken, just like system sheet)
        _ = try await session.buyProduct(identifier: SoundlyProProductID.annual.rawValue)

        await manager.handleOfferCodeRedemptionCompletion(.success(()), followUpDelaysNanoseconds: [])

        #if DEBUG
        XCTAssertEqual(manager.debugOverride, .storeKit, "Real redemption must clear DBG: FREE override")
        #endif
        XCTAssertTrue(manager.isPro)
        XCTAssertEqual(manager.activePlan, .annual)
        XCTAssertEqual(manager.statusMessage, "Offer code redeemed — Welcome to Soundly Pro!")
        XCTAssertNil(manager.errorMessage)
        XCTAssertTrue(ProAccessRules.isProEnabled(in: defaults))
    }

    func testOfferCodeRedemptionFailureSurfacesErrorWhileIgnoringCancellation() async {
        await manager.handleOfferCodeRedemptionCompletion(.failure(StoreKitError.userCancelled), followUpDelaysNanoseconds: [])
        XCTAssertNil(manager.errorMessage, "User cancellation must not display an error banner")

        let dummyError = NSError(domain: "TestStoreKitError", code: 42, userInfo: [NSLocalizedDescriptionKey: "Network offline"])
        await manager.handleOfferCodeRedemptionCompletion(.failure(dummyError), followUpDelaysNanoseconds: [])
        XCTAssertNotNil(manager.errorMessage)
    }

    // MARK: - Helpers

    private func signIn(_ uid: String) async {
        manager.setActiveUser(uid: uid)
        // setActiveUser kicks off its own refresh Task; run one explicitly so state is settled.
        await manager.refreshEntitlements()
    }

    /// Everything that should snap back to the free tier once Pro is gone.
    private func assertFreeTierGates(file: StaticString = #filePath, line: UInt = #line) {
        let isPro = manager.isPro
        XCTAssertFalse(ProAccessRules.isProEnabled(in: defaults), "Widgets would still show Pro", file: file, line: line)
        XCTAssertFalse(
            ProAccessRules.canAddSavedRoute(currentCount: ProAccessRules.freeSavedRouteLimit, isPro: isPro),
            file: file, line: line
        )
        XCTAssertFalse(ProAccessRules.isRefreshIntervalAllowed(5, isPro: isPro), "Turbo Refresh should lock", file: file, line: line)
        XCTAssertEqual(
            ProAccessRules.effectiveAutoRefreshInterval(5, isPro: isPro),
            ProAccessRules.fallbackRefreshInterval,
            file: file, line: line
        )
        XCTAssertEqual(ProAccessRules.effectiveAppTheme(AppTheme.dark.rawValue, isPro: isPro), .system, file: file, line: line)
        XCTAssertEqual(ProAccessRules.effectiveRouteSymbol(nil, isPro: isPro), .default, file: file, line: line)
    }

    private func latestVerifiedTransaction(for id: SoundlyProProductID) async -> Transaction? {
        guard case .verified(let transaction)? = await Transaction.latest(for: id.rawValue) else { return nil }
        return transaction
    }

    /// StoreKitTest applies renewals/expirations asynchronously; poll briefly instead of sleeping blindly.
    private func waitUntil(
        timeout: TimeInterval = 10,
        _ condition: @MainActor () async -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return await condition()
    }

    /// Prefer a copy bundled into the test target; otherwise read the repo's single source of truth
    /// (`<repo>/SoundlyPro.storekit`) directly, which works for simulator runs locally and in CI.
    private static func storeKitConfigurationURL() throws -> URL {
        let sourceURL: URL
        if let bundled = Bundle(for: SubscriptionManagerStoreKitTests.self)
            .url(forResource: "SoundlyPro", withExtension: "storekit") {
            sourceURL = bundled
        } else {
            let repoCopy = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent() // SoundlyTests/
                .deletingLastPathComponent() // repo root
                .appendingPathComponent("SoundlyPro.storekit")
            guard FileManager.default.fileExists(atPath: repoCopy.path) else {
                throw XCTSkip("SoundlyPro.storekit not found in test bundle or at \(repoCopy.path)")
            }
            sourceURL = repoCopy
        }
        let staged = FileManager.default.temporaryDirectory.appendingPathComponent("SoundlyPro.storekit")
        try? FileManager.default.removeItem(at: staged)
        try FileManager.default.copyItem(at: sourceURL, to: staged)
        return staged
    }
}

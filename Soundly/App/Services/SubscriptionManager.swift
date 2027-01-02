import Foundation
import Observation
import StoreKit
#if canImport(WidgetKit)
import WidgetKit
#endif

enum ProPurchaseOutcome: Equatable {
    case purchased(ProPlanKind)
    case pending
    case cancelled
    case failed(String)
}

@MainActor
@Observable
final class SubscriptionManager {
    private(set) var products: [Product] = []
    private(set) var introOfferEligibilityByProductID: [String: Bool] = [:]
    private(set) var storeKitPlan: ProPlanKind = .free
    private(set) var hasActiveAutoRenewingSubscription = false
    private(set) var hasEntitlementLinkedToAnotherAccount = false
    private(set) var isInBillingRetry = false
    private(set) var gracePeriodExpirationDate: Date?
    private(set) var expirationDate: Date?
    private(set) var isLoadingProducts = false
    private(set) var isPurchasing = false
    private(set) var statusMessage: String?
    private(set) var errorMessage: String?

    /// Set to true right after a user with an active auto-renewing Monthly/Annual plan purchases Lifetime,
    /// so the UI prompts them to turn off auto-renew in Apple Subscriptions and avoid double-billing.
    var shouldPromptCancelRecurringAfterLifetime = false

    /// Controls global paywall presentation (e.g. from `soundly://pro` widget deep links).
    var presentedPaywallTrigger: PaywallEntryTrigger?

    /// Controls root-level App Store offer-code redemption sheet presentation so it never collides
    /// with an already-presented SwiftUI paywall `.sheet`.
    var isPresentingOfferCodeRedemption = false

    @ObservationIgnored private var wasProBeforeOfferCodeSheet = false
    @ObservationIgnored private var pendingOfferCodePresentTask: Task<Void, Never>?

    #if DEBUG
    var debugOverride: DebugProOverride {
        didSet {
            defaults.set(debugOverride.rawValue, forKey: SharedStore.debugProOverrideKey)
            handleEffectiveEntitlementChange()
        }
    }

    var showDebugTierPill: Bool {
        didSet {
            defaults.set(showDebugTierPill, forKey: SharedStore.showDebugTierPillKey)
        }
    }
    #endif

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var updatesTask: Task<Void, Never>?
    @ObservationIgnored private var lastEffectiveIsPro: Bool
    @ObservationIgnored private(set) var activeFirebaseUID: String?

    init(
        defaults: UserDefaults? = nil,
        launchArguments: [String] = ProcessInfo.processInfo.arguments,
        startStoreKitListeners: Bool = true
    ) {
        let resolvedDefaults = defaults ?? SharedStore.defaults
        self.defaults = resolvedDefaults

        #if DEBUG
        let storedOverride = resolvedDefaults.string(forKey: SharedStore.debugProOverrideKey) ?? ""
        var initialOverride = DebugProOverride(rawValue: storedOverride) ?? .storeKit
        if launchArguments.contains("-SoundlyForcePro") {
            initialOverride = .forcePro
            resolvedDefaults.set(initialOverride.rawValue, forKey: SharedStore.debugProOverrideKey)
        } else if launchArguments.contains("-SoundlyForceFree") {
            initialOverride = .forceFree
            resolvedDefaults.set(initialOverride.rawValue, forKey: SharedStore.debugProOverrideKey)
        }
        self.debugOverride = initialOverride

        if let explicitPillPref = resolvedDefaults.object(forKey: SharedStore.showDebugTierPillKey) as? Bool,
           launchArguments.contains("-SoundlyDebugMode") {
            self.showDebugTierPill = explicitPillPref
        } else {
            self.showDebugTierPill = launchArguments.contains("-SoundlyDebugMode")
        }
        #endif

        self.lastEffectiveIsPro = ProAccessRules.isProEnabled(in: resolvedDefaults)

        guard startStoreKitListeners && ProAccessRules.isPaywallEnabled else { return }

        // Start listening to StoreKit 2 transaction updates immediately on launch so external
        // Offer Code / Promo Code redemptions (`apps.apple.com/redeem`) and Ask-to-Buy approvals
        // unlock Pro as soon as the app opens.
        self.updatesTask = Task { [weak self] in
            await self?.observeTransactionUpdates()
        }

        Task { [weak self] in
            await self?.bootstrap()
        }
    }

    func stopObservingUpdates() {
        updatesTask?.cancel()
        updatesTask = nil
        pendingOfferCodePresentTask?.cancel()
        pendingOfferCodePresentTask = nil
    }

    nonisolated deinit {}

    var isPublicBetaProGrantActive: Bool {
        #if DEBUG
        if debugOverride == .forceFree {
            return false
        }
        #endif
        return ProAccessRules.isPublicBetaProUnlocked
            && ProAccessRules.isPublicBetaProActive
            && !storeKitPlan.isPro
    }

    var isPro: Bool {
        #if DEBUG
        switch debugOverride {
        case .forceFree:
            return false
        case .forcePro:
            return true
        case .storeKit:
            break
        }
        #endif
        if ProAccessRules.isPublicBetaProActive {
            return true
        }
        return storeKitPlan.isPro
    }

    var activePlan: ProPlanKind {
        #if DEBUG
        switch debugOverride {
        case .forceFree:
            return .free
        case .forcePro:
            return storeKitPlan.isPro ? storeKitPlan : .annual
        case .storeKit:
            break
        }
        #endif
        if storeKitPlan.isPro {
            return storeKitPlan
        }
        if ProAccessRules.isPublicBetaProActive {
            return .annual
        }
        return .free
    }

    var activePlanDisplayName: String {
        if isPublicBetaProGrantActive {
            return "Soundly Pro · Public Beta"
        }
        return activePlan.displayName
    }

    var activePlanShortBadgeTitle: String {
        if isPublicBetaProGrantActive {
            return "PRO · PUBLIC BETA"
        }
        return activePlan.shortBadgeTitle
    }

    func product(for id: SoundlyProProductID) -> Product? {
        products.first { $0.id == id.rawValue }
    }

    func eligibleFreeTrialDuration(for id: SoundlyProProductID) -> (value: Int, unit: TrialDurationUnit)? {
        guard introOfferEligibilityByProductID[id.rawValue] == true,
              let storeProduct = product(for: id),
              let intro = storeProduct.subscription?.introductoryOffer,
              intro.paymentMode == .freeTrial else {
            return nil
        }

        let totalValue = max(1, intro.period.value * max(1, intro.periodCount))
        let unit: TrialDurationUnit
        switch intro.period.unit {
        case .day:
            unit = .day
        case .week:
            unit = .week
        case .month:
            unit = .month
        case .year:
            unit = .year
        @unknown default:
            unit = .month
        }
        return (totalValue, unit)
    }

    func clearMessages() {
        statusMessage = nil
        errorMessage = nil
    }

    func presentPaywall(trigger: PaywallEntryTrigger) {
        let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        guard ProAccessRules.isPaywallEnabled || isRunningTests else { return }
        clearMessages()
        AppAnalytics.logPaywallViewed(trigger: trigger.rawValue)
        presentedPaywallTrigger = trigger
    }

    #if DEBUG
    func toggleDebugProTier() {
        HapticFeedback.playImpact(style: .medium)
        debugOverride = isPro ? .forceFree : .forcePro
    }
    #endif

    func bootstrap() async {
        await loadProductsIfNeeded()
        await refreshEntitlements()
    }

    func loadProductsIfNeeded(force: Bool = false) async {
        guard force || products.isEmpty else { return }
        guard !isLoadingProducts else { return }
        isLoadingProducts = true
        defer { isLoadingProducts = false }

        do {
            let fetched = try await Product.products(for: SoundlyProProductID.allIDs)
            products = fetched.sorted { lhs, rhs in
                let leftRank = SoundlyProProductID(rawValue: lhs.id)?.sortRank ?? 99
                let rightRank = SoundlyProProductID(rawValue: rhs.id)?.sortRank ?? 99
                return leftRank < rightRank
            }
            await refreshIntroOfferEligibility()
        } catch {
            // Keep silent during background bootstrap; surface only when user interacts if still empty.
            if force {
                errorMessage = "Couldn't load App Store plans right now. Check your connection and try again."
            }
        }
    }

    func purchase(productID: SoundlyProProductID, firebaseUID: String?) async -> ProPurchaseOutcome {
        if products.isEmpty {
            await loadProductsIfNeeded(force: true)
        }
        guard let storeProduct = product(for: productID) else {
            let message = "This plan isn't available from the App Store right now. Please try again in a moment."
            errorMessage = message
            return .failed(message)
        }
        return await purchase(storeProduct, firebaseUID: firebaseUID)
    }

    func purchase(_ product: Product, firebaseUID: String?) async -> ProPurchaseOutcome {
        guard !isPurchasing else { return .cancelled }
        isPurchasing = true
        clearMessages()
        defer { isPurchasing = false }

        let hadAutoRenewingPlanBeforePurchase = hasActiveAutoRenewingSubscription

        var options: Set<Product.PurchaseOption> = []
        if let token = ProAccessRules.appAccountToken(forFirebaseUID: firebaseUID) {
            options.insert(.appAccountToken(token))
        }

        do {
            let result = try await product.purchase(options: options)
            switch result {
            case .success(let verification):
                guard case .verified(let transaction) = verification else {
                    let message = "The App Store couldn't verify this purchase."
                    errorMessage = message
                    return .failed(message)
                }

                await transaction.finish()
                #if DEBUG
                if debugOverride == .forceFree {
                    debugOverride = .storeKit
                }
                #endif
                await refreshEntitlements()

                if !storeKitPlan.isPro && hasEntitlementLinkedToAnotherAccount {
                    let message = "This Apple Account's Soundly Pro plan is linked to another Soundly account. Sign in to that account to access Pro."
                    errorMessage = message
                    HapticFeedback.playNotification(type: .warning)
                    return .failed(message)
                }

                let unlockedPlan = SoundlyProProductID(rawValue: product.id)?.planKind ?? storeKitPlan
                if unlockedPlan == .lifetime && hadAutoRenewingPlanBeforePurchase {
                    shouldPromptCancelRecurringAfterLifetime = true
                }

                HapticFeedback.playNotification(type: .success)
                AppAnalytics.logProPurchaseCompleted(productID: product.id)
                statusMessage = "Welcome to Soundly Pro!"
                return .purchased(unlockedPlan)

            case .pending:
                statusMessage = "Purchase is pending approval. Soundly Pro will unlock automatically once approved."
                return .pending

            case .userCancelled:
                return .cancelled

            @unknown default:
                return .cancelled
            }
        } catch {
            let message = "Purchase couldn't be completed: \(error.localizedDescription)"
            errorMessage = message
            return .failed(message)
        }
    }

    func restorePurchases() async {
        guard !isPurchasing else { return }
        isPurchasing = true
        clearMessages()
        defer { isPurchasing = false }

        do {
            try await AppStore.sync()
            await refreshEntitlements()
            if storeKitPlan.isPro {
                #if DEBUG
                if debugOverride == .forceFree {
                    debugOverride = .storeKit
                }
                #endif
                HapticFeedback.playNotification(type: .success)
                AppAnalytics.logProRestored(plan: storeKitPlan.rawValue)
                statusMessage = "Restored \(storeKitPlan.displayName)."
            } else if hasEntitlementLinkedToAnotherAccount {
                errorMessage = "This Apple Account's Soundly Pro plan is linked to another Soundly account. Sign in to that account to access Pro."
            } else {
                errorMessage = "No active Soundly Pro purchases were found for this Apple Account."
            }
        } catch {
            errorMessage = "Couldn't restore purchases: \(error.localizedDescription)"
        }
    }

    /// Dismisses any active paywall sheet first (avoiding UIKit's nested modal presentation conflict)
    /// and presents Apple's native StoreKit Offer Code Redemption sheet on the root window scene.
    func requestOfferCodeRedemption(sheetDismissDelayNanoseconds: UInt64 = 360_000_000) {
        pendingOfferCodePresentTask?.cancel()
        pendingOfferCodePresentTask = nil
        clearMessages()
        wasProBeforeOfferCodeSheet = storeKitPlan.isPro

        if presentedPaywallTrigger != nil {
            presentedPaywallTrigger = nil
            pendingOfferCodePresentTask = Task { @MainActor [weak self] in
                if sheetDismissDelayNanoseconds > 0 {
                    try? await Task.sleep(nanoseconds: sheetDismissDelayNanoseconds)
                }
                guard !Task.isCancelled, let self else { return }
                self.isPresentingOfferCodeRedemption = true
            }
        } else {
            isPresentingOfferCodeRedemption = true
        }
    }

    /// Handles completion of SwiftUI's `.offerCodeRedemption` sheet, polling entitlements briefly to catch
    /// asynchronous `storekitd` grant propagation and surfacing clear success or error feedback.
    func handleOfferCodeRedemptionCompletion(
        _ result: Result<Void, any Error>,
        followUpDelaysNanoseconds: [UInt64] = [450_000_000, 1_100_000_000]
    ) async {
        switch result {
        case .failure(let error):
            if Self.isOfferCodeUserCancellation(error) {
                return
            }
            errorMessage = "Couldn't open Offer Code redemption right now (\(error.localizedDescription)). You can also redeem codes in the App Store app."

        case .success:
            await refreshEntitlements()
            if !storeKitPlan.isPro {
                for delay in followUpDelaysNanoseconds where delay > 0 {
                    try? await Task.sleep(nanoseconds: delay)
                    guard !Task.isCancelled else { return }
                    await refreshEntitlements()
                    if storeKitPlan.isPro {
                        break
                    }
                }
            }

            if storeKitPlan.isPro {
                #if DEBUG
                if debugOverride == .forceFree {
                    debugOverride = .storeKit
                }
                #endif
                if !wasProBeforeOfferCodeSheet {
                    wasProBeforeOfferCodeSheet = true
                    HapticFeedback.playNotification(type: .success)
                    AppAnalytics.logProPurchaseCompleted(productID: "offer_code_\(storeKitPlan.rawValue)")
                    statusMessage = "Offer code redeemed — Welcome to Soundly Pro!"
                }
            }
        }
    }

    private static func isOfferCodeUserCancellation(_ error: any Error) -> Bool {
        if let skError = error as? StoreKitError, case .userCancelled = skError {
            return true
        }
        let nsError = error as NSError
        if nsError.domain == SKErrorDomain && nsError.code == SKError.paymentCancelled.rawValue {
            return true
        }
        return false
    }

    func setActiveUser(uid: String?) {
        let trimmed = uid?.trimmingCharacters(in: .whitespacesAndNewlines)
        let isGuestScope = (trimmed == SharedStore.guestSessionUID)
        let normalizedFirebaseUID = (trimmed?.isEmpty == false && !isGuestScope) ? trimmed : nil
        let hasActiveLocalSession = (trimmed?.isEmpty == false) || SharedStore.hasActiveSignedInUser(in: defaults)

        let firebaseUIDChanged = activeFirebaseUID != normalizedFirebaseUID
        activeFirebaseUID = normalizedFirebaseUID

        if !hasActiveLocalSession {
            clearMessages()
            presentedPaywallTrigger = nil
            storeKitPlan = .free
            hasActiveAutoRenewingSubscription = false
            hasEntitlementLinkedToAnotherAccount = false
            isInBillingRetry = false
            gracePeriodExpirationDate = nil
            expirationDate = nil
            defaults.removeObject(forKey: SharedStore.isProUnlockedKey)
            handleEffectiveEntitlementChange()
        } else if firebaseUIDChanged || isGuestScope {
            if firebaseUIDChanged {
                clearMessages()
                storeKitPlan = .free
                hasActiveAutoRenewingSubscription = false
                hasEntitlementLinkedToAnotherAccount = false
                isInBillingRetry = false
                gracePeriodExpirationDate = nil
                expirationDate = nil
            }
            let isRunningTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            if ProAccessRules.isPaywallEnabled || isRunningTests {
                Task { [weak self] in
                    await self?.refreshEntitlements()
                }
            }
        }
    }

    func refreshEntitlements() async {
        var hasLifetime = false
        var bestSubscriptionPlan: ProPlanKind = .free
        var latestExpiration: Date?
        var sawOtherAccountEntitlement = false
        let now = Date()
        let expectedAccountToken = ProAccessRules.appAccountToken(forFirebaseUID: activeFirebaseUID)

        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result else { continue }
            guard transaction.revocationDate == nil else { continue }
            guard let knownProduct = SoundlyProProductID(rawValue: transaction.productID) else { continue }

            let isActiveTransaction: Bool = {
                switch knownProduct {
                case .lifetime:
                    return true
                case .annual, .monthly:
                    if let exp = transaction.expirationDate, exp <= now { return false }
                    return true
                }
            }()
            guard isActiveTransaction else { continue }

            guard evaluateOwnershipAndClaimIfEligible(
                originalID: transaction.originalID,
                transactionToken: transaction.appAccountToken,
                expectedAccountToken: expectedAccountToken
            ) else {
                sawOtherAccountEntitlement = true
                continue
            }

            switch knownProduct {
            case .lifetime:
                hasLifetime = true
            case .annual:
                bestSubscriptionPlan = .annual
                if let exp = transaction.expirationDate, latestExpiration == nil || exp > latestExpiration! {
                    latestExpiration = exp
                }
            case .monthly:
                if bestSubscriptionPlan != .annual {
                    bestSubscriptionPlan = .monthly
                }
                if let exp = transaction.expirationDate, latestExpiration == nil || exp > latestExpiration! {
                    latestExpiration = exp
                }
            }
        }

        // Inspect subscription renewal state for billing retry / grace period banners and double-billing guard,
        // scoped to subscriptions belonging to the current session.
        var autoRenewActive = false
        var billingRetry = false
        var graceExpiration: Date?

        if let subProduct = products.first(where: { $0.subscription != nil }),
           let statuses = try? await subProduct.subscription?.status {
            for status in statuses {
                if case .verified(let statusTx) = status.transaction {
                    let belongsToActive = evaluateOwnershipAndClaimIfEligible(
                        originalID: statusTx.originalID,
                        transactionToken: statusTx.appAccountToken,
                        expectedAccountToken: expectedAccountToken
                    )
                    if !belongsToActive { continue }
                }
                if case .verified(let renewalInfo) = status.renewalInfo {
                    if renewalInfo.willAutoRenew && (status.state == .subscribed || status.state == .inGracePeriod) {
                        autoRenewActive = true
                    }
                    if let graceDate = renewalInfo.gracePeriodExpirationDate, graceDate > now {
                        graceExpiration = graceDate
                    }
                }
                if status.state == .inBillingRetryPeriod {
                    billingRetry = true
                }
            }
        }

        let resolvedPlan: ProPlanKind = hasLifetime ? .lifetime : bestSubscriptionPlan
        storeKitPlan = resolvedPlan
        hasEntitlementLinkedToAnotherAccount = !resolvedPlan.isPro && sawOtherAccountEntitlement
        expirationDate = hasLifetime ? nil : latestExpiration
        hasActiveAutoRenewingSubscription = autoRenewActive
        isInBillingRetry = billingRetry
        gracePeriodExpirationDate = graceExpiration

        if SharedStore.hasActiveSignedInUser(in: defaults) || activeFirebaseUID != nil {
            defaults.set(resolvedPlan.isPro, forKey: SharedStore.isProUnlockedKey)
        } else {
            defaults.removeObject(forKey: SharedStore.isProUnlockedKey)
        }
        handleEffectiveEntitlementChange()
        await refreshIntroOfferEligibility()
    }

    /// Evaluates whether a verified StoreKit transaction belongs to the current signed-in user or guest session,
    /// binding untagged (Guest) purchases to the first signed-in Firebase UID that claims them.
    nonisolated static func canAccessTransaction(
        originalID: UInt64,
        transactionToken: UUID?,
        activeFirebaseUID: String?,
        expectedAccountToken: UUID?,
        in defaults: UserDefaults
    ) -> Bool {
        // 1. Purchase made while signed in (`appAccountToken` stamped on Apple receipt):
        //    strictly belongs only to that matching Firebase UID (never leaks to other accounts or Guest Mode).
        if let txToken = transactionToken {
            guard let expectedAccountToken else { return false }
            return txToken == expectedAccountToken
        }

        // 2. Purchase made while in Guest Mode (`appAccountToken == nil`):
        //    stays accessible in Guest Mode until claimed by the first signed-in Soundly account,
        //    after which only that claimed UID can access it (released if that account is deleted).
        let normalizedUID = activeFirebaseUID?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let activeUID = normalizedUID, !activeUID.isEmpty, activeUID != SharedStore.guestSessionUID {
            let owner = SharedStore.claimOriginalTransactionIDIfUnclaimed(
                originalID,
                forUID: activeUID,
                in: defaults
            )
            return owner == activeUID
        } else {
            return SharedStore.claimedOwnerUID(forOriginalTransactionID: originalID, in: defaults) == nil
        }
    }

    private func evaluateOwnershipAndClaimIfEligible(
        originalID: UInt64,
        transactionToken: UUID?,
        expectedAccountToken: UUID?
    ) -> Bool {
        Self.canAccessTransaction(
            originalID: originalID,
            transactionToken: transactionToken,
            activeFirebaseUID: activeFirebaseUID,
            expectedAccountToken: expectedAccountToken,
            in: defaults
        )
    }

    func refreshIntroOfferEligibility() async {
        guard !products.isEmpty else { return }
        var updated: [String: Bool] = [:]
        for storeProduct in products {
            if let subscription = storeProduct.subscription,
               let intro = subscription.introductoryOffer,
               intro.paymentMode == .freeTrial {
                updated[storeProduct.id] = await subscription.isEligibleForIntroOffer
            } else {
                updated[storeProduct.id] = false
            }
        }
        introOfferEligibilityByProductID = updated
    }

    private func handleEffectiveEntitlementChange() {
        let currentEffective = ProAccessRules.isProEnabled(in: defaults)
        let changed = currentEffective != lastEffectiveIsPro
        lastEffectiveIsPro = currentEffective

        // Live Activities are free, so an entitlement refresh (which runs on every foreground)
        // must never end a running countdown.

        if changed {
            SharedStore.reloadAllTransitWidgets()
        }
    }

    private func observeTransactionUpdates() async {
        for await result in Transaction.updates {
            if case .verified(let transaction) = result {
                await transaction.finish()
            }
            await refreshEntitlements()
        }
    }
}


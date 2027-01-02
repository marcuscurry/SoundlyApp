import CryptoKit
import Foundation

enum SoundlyProProductID: String, CaseIterable, Identifiable, Sendable {
    case annual = "net.rozar.soundly.pro.annual"
    case monthly = "net.rozar.soundly.pro.monthly"
    case lifetime = "net.rozar.soundly.pro.emerald"

    nonisolated var id: String { rawValue }

    nonisolated static var allIDs: [String] {
        allCases.map(\.rawValue)
    }

    nonisolated var planKind: ProPlanKind {
        switch self {
        case .monthly:
            return .monthly
        case .annual:
            return .annual
        case .lifetime:
            return .lifetime
        }
    }

    nonisolated var displayTitle: String {
        switch self {
        case .annual:
            return "Commuter"
        case .monthly:
            return "Explorer"
        case .lifetime:
            return "Emerald"
        }
    }

    nonisolated var fallbackPriceText: String {
        switch self {
        case .annual:
            return "$9.99"
        case .monthly:
            return "$0.99"
        case .lifetime:
            return "$39.99"
        }
    }

    nonisolated var periodSuffix: String {
        switch self {
        case .annual:
            return "/ year"
        case .monthly:
            return "/ month"
        case .lifetime:
            return "one-time"
        }
    }

    nonisolated var subtitleText: String {
        switch self {
        case .annual:
            return "$0.83/mo · Less than a third of a Link ride"
        case .monthly:
            return "Flexible month-to-month access"
        case .lifetime:
            return "Pay once, keep Soundly Pro forever"
        }
    }

    nonisolated var badgeText: String? {
        switch self {
        case .annual:
            return "BEST VALUE · 2 MONTHS FREE"
        case .monthly:
            return nil
        case .lifetime:
            return "LIFETIME"
        }
    }

    nonisolated var sortRank: Int {
        switch self {
        case .annual:
            return 0
        case .monthly:
            return 1
        case .lifetime:
            return 2
        }
    }
}

enum ProPlanKind: String, Codable, Equatable, Sendable {
    case free
    case monthly
    case annual
    case lifetime

    nonisolated var isPro: Bool {
        self != .free
    }

    nonisolated var isAutoRenewingSubscription: Bool {
        switch self {
        case .monthly, .annual:
            return true
        case .free, .lifetime:
            return false
        }
    }

    nonisolated var displayName: String {
        switch self {
        case .free:
            return "Soundly Umbrella (Free)"
        case .monthly:
            return "Soundly Pro: Explorer"
        case .annual:
            return "Soundly Pro: Commuter"
        case .lifetime:
            return "Soundly Pro: Emerald"
        }
    }

    nonisolated var shortBadgeTitle: String {
        switch self {
        case .free:
            return "UMBRELLA"
        case .monthly:
            return "PRO · EXPLORER"
        case .annual:
            return "PRO · COMMUTER"
        case .lifetime:
            return "PRO · EMERALD"
        }
    }
}

enum DebugProOverride: String, CaseIterable, Identifiable, Sendable {
    case storeKit = "storeKit"
    case forceFree = "forceFree"
    case forcePro = "forcePro"

    nonisolated var id: String { rawValue }

    nonisolated var title: String {
        switch self {
        case .storeKit:
            return "StoreKit"
        case .forceFree:
            return "Force Free"
        case .forcePro:
            return "Force Pro"
        }
    }
}

enum PaywallEntryTrigger: String, Identifiable, Equatable, Sendable {
    case liveActivity
    case savedRoutesLimit
    case customRouteIcons
    case turboRefresh
    case appearance
    case rideStats
    case widgetDeepLink
    case settingsBanner
    case accountBadge

    nonisolated var id: String { rawValue }

    nonisolated var systemImage: String {
        switch self {
        case .liveActivity:
            return "bell.badge.fill"
        case .savedRoutesLimit:
            return "point.topleft.down.curvedto.point.bottomright.up"
        case .customRouteIcons:
            return "sparkles"
        case .turboRefresh:
            return "bolt.clock.fill"
        case .appearance:
            return "circle.lefthalf.filled"
        case .rideStats:
            return "chart.bar.xaxis"
        case .widgetDeepLink:
            return "square.grid.2x2.fill"
        case .settingsBanner, .accountBadge:
            return "tram.fill"
        }
    }

    nonisolated var heroTitle: String {
        switch self {
        case .liveActivity:
            return "Live Activity Controls"
        case .savedRoutesLimit:
            return "Save Up to 10 Link Routes"
        case .customRouteIcons:
            return "Custom Route Icons & Emojis"
        case .turboRefresh:
            return "5s Turbo Refresh"
        case .appearance:
            return "Custom Light & Dark Themes"
        case .rideStats:
            return "Station Leaderboard & Trip Log"
        case .widgetDeepLink:
            return "Home Screen Transit Widgets"
        case .settingsBanner, .accountBadge:
            return "Upgrade to Soundly Pro"
        }
    }

    nonisolated var heroSubtitle: String {
        switch self {
        case .liveActivity:
            return "Live Activities and Dynamic Island countdowns are free. Go Pro to fine-tune how they behave and unlock commuter perks."
        case .savedRoutesLimit:
            return "Free includes 2 saved routes. Go Pro to pin up to 10 trips—airport runs, Eastside transfers, and weekend stops."
        case .customRouteIcons:
            return "Personalize every saved route card with preset badges or your own custom emojis."
        case .turboRefresh:
            return "Keep platform countdowns hyper-current when sprinting for a departing train."
        case .appearance:
            return "Lock Soundly into crisp Light or OLED-friendly Dark mode independent of your system setting."
        case .rideStats:
            return "Unlock per-station visit, board, and deboard breakdowns plus your full on-device Link ride history."
        case .widgetDeepLink:
            return "Check northbound and southbound trains or switch across up to 3 stations live from your Home Screen."
        case .settingsBanner, .accountBadge:
            return "Built for daily Puget Sound commuters—unlock widgets, up to 10 saved routes, Turbo Refresh, and rider stats."
        }
    }
}

enum ProDeepLink {
    nonisolated static let paywallURL = URL(string: "soundly://pro")!
    nonisolated static let homeURL = URL(string: "soundly://home")!

    nonisolated static func isPaywallURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "soundly" && url.host?.lowercased() == "pro"
    }

    nonisolated static func isHomeURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "soundly" && url.host?.lowercased() == "home"
    }

    nonisolated static func stationURL(stationID: String) -> URL? {
        let trimmed = stationID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = "soundly"
        components.host = "station"
        components.queryItems = [URLQueryItem(name: "id", value: trimmed)]
        return components.url
    }

    nonisolated static func stationID(from url: URL) -> String? {
        guard url.scheme?.lowercased() == "soundly",
              url.host?.lowercased() == "station",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let rawID = components.queryItems?.first(where: { $0.name == "id" })?.value else {
            return nil
        }
        let trimmed = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

enum TrialDurationUnit: String, Sendable {
    case day
    case week
    case month
    case year
}

enum ProAccessRules {
    /// Master switch for Soundly Pro monetization and paywall UI.
    /// When `false`, every feature is unlocked for all riders and all paywall, upgrade,
    /// Pro badge, and billing/purchase surfaces are hidden until further notice.
    /// Flip to `true` (and set `isPublicBetaProUnlocked = false`) to re-enable StoreKit monetization.
    nonisolated static let isPaywallEnabled = false

    /// Set to `true` for public TestFlight beta builds to unlock all Soundly Pro features
    /// for every beta tester without requiring StoreKit Sandbox sign-in.
    /// IMPORTANT: Flip back to `false` before archiving the App Store Release build so
    /// App Store Review and production users see the StoreKit paywall normally.
    nonisolated static let isPublicBetaProUnlocked = true

    /// Effective public-beta / paywall-disabled Pro unlock state. Automatically disabled while running XCTest
    /// so unit and StoreKit tests continue verifying Free vs. Pro gating deterministically.
    nonisolated static var isPublicBetaProActive: Bool {
        isPublicBetaProActive(
            flagEnabled: !isPaywallEnabled || isPublicBetaProUnlocked,
            isRunningTests: ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        )
    }

    nonisolated static func isPublicBetaProActive(
        flagEnabled: Bool = isPublicBetaProUnlocked,
        isRunningTests: Bool
    ) -> Bool {
        flagEnabled && !isRunningTests
    }

    nonisolated static let freeSavedRouteLimit = 2
    nonisolated static let proSavedRouteLimit = 10
    nonisolated static let freeAllowedRefreshIntervals: Set<Int> = [0, 30, 60]
    nonisolated static let fallbackRefreshInterval = 30
    nonisolated private static let appAccountNamespace = "net.rozar.soundly.firebase-uid.v1:"

    nonisolated static func hyphenatedTrialTitle(value: Int, unit: TrialDurationUnit) -> String {
        let clamped = max(1, value)
        switch unit {
        case .day:
            return "\(clamped)-Day"
        case .week:
            return "\(clamped)-Week"
        case .month:
            return "\(clamped)-Month"
        case .year:
            return "\(clamped)-Year"
        }
    }

    nonisolated static func proseTrialPhrase(value: Int, unit: TrialDurationUnit) -> String {
        let clamped = max(1, value)
        let singular: String
        let plural: String
        switch unit {
        case .day:
            singular = "day"
            plural = "days"
        case .week:
            singular = "week"
            plural = "weeks"
        case .month:
            singular = "month"
            plural = "months"
        case .year:
            singular = "year"
            plural = "years"
        }
        return "\(clamped) \(clamped == 1 ? singular : plural)"
    }

    nonisolated static func primaryPurchaseButtonTitle(
        productID: SoundlyProProductID,
        priceText: String,
        isCurrentPlan: Bool,
        eligibleTrialTitle: String?
    ) -> String {
        if isCurrentPlan {
            return "Current Plan"
        }
        if let eligibleTrialTitle, !eligibleTrialTitle.isEmpty {
            return "Start \(eligibleTrialTitle) Free Trial"
        }
        return "Continue · \(priceText) \(productID.periodSuffix)"
    }

    nonisolated static func trialDisclosureText(
        productID: SoundlyProProductID,
        priceText: String,
        isCurrentPlan: Bool,
        eligibleTrialProse: String?
    ) -> String? {
        guard !isCurrentPlan, let eligibleTrialProse, !eligibleTrialProse.isEmpty else {
            return nil
        }
        return "\(eligibleTrialProse) free, then \(priceText) \(productID.periodSuffix) · Cancel anytime"
    }

    nonisolated static func isProEnabled(in defaults: UserDefaults = SharedStore.defaults) -> Bool {
        #if DEBUG
        if let rawOverride = defaults.string(forKey: SharedStore.debugProOverrideKey),
           let override = DebugProOverride(rawValue: rawOverride) {
            switch override {
            case .forceFree:
                return false
            case .forcePro:
                return true
            case .storeKit:
                break
            }
        }
        #endif
        if isPublicBetaProActive {
            return true
        }
        return defaults.bool(forKey: SharedStore.isProUnlockedKey)
    }

    nonisolated static func canAddSavedRoute(currentCount: Int, isPro: Bool) -> Bool {
        let limit = isPro ? proSavedRouteLimit : freeSavedRouteLimit
        return currentCount < limit
    }

    nonisolated static func partitionedRoutes(
        _ routes: [SavedRoute],
        isPro: Bool
    ) -> (active: [SavedRoute], locked: [SavedRoute]) {
        if isPro {
            return (Array(routes.prefix(proSavedRouteLimit)), [])
        }
        guard routes.count > freeSavedRouteLimit else {
            return (routes, [])
        }
        let active = Array(routes.prefix(freeSavedRouteLimit))
        let locked = Array(routes.dropFirst(freeSavedRouteLimit))
        return (active, locked)
    }

    nonisolated static func effectiveRouteSymbol(
        _ symbol: SavedRouteSymbol?,
        isPro: Bool
    ) -> SavedRouteSymbol {
        guard isPro else { return .default }
        return symbol ?? .default
    }

    nonisolated static func isRefreshIntervalAllowed(_ interval: Int, isPro: Bool) -> Bool {
        if isPro {
            return [0, 5, 10, 30, 60].contains(interval)
        }
        return freeAllowedRefreshIntervals.contains(interval)
    }

    nonisolated static func effectiveAutoRefreshInterval(_ storedInterval: Int, isPro: Bool) -> Int {
        if isPro {
            return [0, 5, 10, 30, 60].contains(storedInterval) ? storedInterval : fallbackRefreshInterval
        }
        return freeAllowedRefreshIntervals.contains(storedInterval) ? storedInterval : fallbackRefreshInterval
    }

    nonisolated static func effectiveAppTheme(_ storedRawValue: String, isPro: Bool) -> AppTheme {
        guard isPro else { return .system }
        return AppTheme(rawValue: storedRawValue) ?? .system
    }

    /// Deterministically maps a Firebase UID to an RFC 4122-shaped UUID so StoreKit 2 `appAccountToken`
    /// links App Store Server Notifications directly back to the Soundly user account.
    nonisolated static func appAccountToken(forFirebaseUID uid: String?) -> UUID? {
        guard let uid = uid?.trimmingCharacters(in: .whitespacesAndNewlines), !uid.isEmpty else {
            return nil
        }
        let digest = Array(SHA256.hash(data: Data((appAccountNamespace + uid).utf8)))
        var bytes: uuid_t = (
            digest[0], digest[1], digest[2], digest[3],
            digest[4], digest[5],
            (digest[6] & 0x0F) | 0x50, // Version 5 indicator
            digest[7],
            (digest[8] & 0x3F) | 0x80, // RFC 4122 variant
            digest[9], digest[10], digest[11], digest[12], digest[13], digest[14], digest[15]
        )
        return withUnsafeBytes(of: &bytes) { rawBuffer in
            rawBuffer.load(as: UUID.self)
        }
    }
}


import CryptoKit
import Foundation

enum SoundlyProProductID: String, CaseIterable, Identifiable, Sendable {
    case annual = "net.rozar.soundly.pro.annual"
    case monthly = "net.rozar.soundly.pro.monthly"
    case lifetime = "net.rozar.soundly.pro.lifetime"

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
            return "Annual"
        case .monthly:
            return "Monthly"
        case .lifetime:
            return "Commuter Unlock"
        }
    }

    nonisolated var fallbackPriceText: String {
        switch self {
        case .annual:
            return "$14.99"
        case .monthly:
            return "$2.99"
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
            return "$1.25/mo · Less than half a Link ride"
        case .monthly:
            return "Flexible month-to-month access"
        case .lifetime:
            return "Pay once, keep Soundly Pro forever"
        }
    }

    nonisolated var badgeText: String? {
        switch self {
        case .annual:
            return "BEST VALUE · SAVE 58%"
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
            return "Free Plan"
        case .monthly:
            return "Soundly Pro · Monthly"
        case .annual:
            return "Soundly Pro · Annual"
        case .lifetime:
            return "Soundly Pro · Lifetime"
        }
    }

    nonisolated var shortBadgeTitle: String {
        switch self {
        case .free:
            return "FREE"
        case .monthly, .annual:
            return "PRO"
        case .lifetime:
            return "PRO LIFETIME"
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
    case manualStopID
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
        case .manualStopID:
            return "number.circle.fill"
        case .widgetDeepLink:
            return "square.grid.2x2.fill"
        case .settingsBanner, .accountBadge:
            return "tram.fill"
        }
    }

    nonisolated var heroTitle: String {
        switch self {
        case .liveActivity:
            return "Live Activities & Dynamic Island"
        case .savedRoutesLimit:
            return "Save Unlimited Link Routes"
        case .customRouteIcons:
            return "Custom Route Icons & Emojis"
        case .turboRefresh:
            return "5s & 10s Turbo Refresh"
        case .appearance:
            return "Custom Light & Dark Themes"
        case .manualStopID:
            return "Advanced OneBusAway Stop IDs"
        case .widgetDeepLink:
            return "Home Screen Transit Widgets"
        case .settingsBanner, .accountBadge:
            return "Upgrade to Soundly Pro"
        }
    }

    nonisolated var heroSubtitle: String {
        switch self {
        case .liveActivity:
            return "Pin real-time Link countdowns directly to your Lock Screen and Dynamic Island until you board."
        case .savedRoutesLimit:
            return "Free includes 2 saved routes. Go Pro to pin every trip—airport runs, Eastside transfers, and weekend stops."
        case .customRouteIcons:
            return "Personalize every saved route card with preset badges or your own custom emojis."
        case .turboRefresh:
            return "Keep platform countdowns hyper-current when sprinting for a departing train."
        case .appearance:
            return "Lock Soundly into crisp Light or OLED-friendly Dark mode independent of your system setting."
        case .manualStopID:
            return "Track custom OneBusAway stop IDs alongside bundled 1 Line and 2 Line stations."
        case .widgetDeepLink:
            return "Check northbound and southbound trains right from your Home Screen without opening the app."
        case .settingsBanner, .accountBadge:
            return "Built for daily Puget Sound commuters—unlock widgets, Dynamic Island countdowns, unlimited routes, and faster refreshes."
        }
    }
}

enum ProDeepLink {
    nonisolated static let paywallURL = URL(string: "soundly://pro")!

    nonisolated static func isPaywallURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "soundly" && url.host?.lowercased() == "pro"
    }
}

enum ProAccessRules {
    nonisolated static let freeSavedRouteLimit = 2
    nonisolated static let freeAllowedRefreshIntervals: Set<Int> = [0, 30, 60]
    nonisolated static let fallbackRefreshInterval = 30
    nonisolated private static let appAccountNamespace = "net.rozar.soundly.firebase-uid.v1:"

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
        return defaults.bool(forKey: SharedStore.isProUnlockedKey)
    }

    nonisolated static func canAddSavedRoute(currentCount: Int, isPro: Bool) -> Bool {
        isPro || currentCount < freeSavedRouteLimit
    }

    nonisolated static func partitionedRoutes(
        _ routes: [SavedRoute],
        isPro: Bool
    ) -> (active: [SavedRoute], locked: [SavedRoute]) {
        guard !isPro, routes.count > freeSavedRouteLimit else {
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


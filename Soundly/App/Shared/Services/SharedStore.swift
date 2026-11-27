import Foundation

enum SharedStore {
    nonisolated static let appGroupIdentifier = "group.net.rozar.soundly"
    nonisolated static let selectedStopIDKey = "selectedStopID"
    nonisolated static let selectedStopNameKey = "selectedStopName"
    nonisolated static let selectedStationIDKey = "selectedStationID"
    nonisolated static let selectedNorthboundStopIDKey = "selectedNorthboundStopID"
    nonisolated static let selectedSouthboundStopIDKey = "selectedSouthboundStopID"
    nonisolated static let selectedTransitMethodKey = "selectedTransitMethod"
    nonisolated static let savedRoutesKey = "savedRoutes"
    nonisolated static let appThemeKey = "appTheme"
    nonisolated static let hapticsEnabledKey = "hapticsEnabled"
    nonisolated static let distanceUnitKey = "distanceUnit"
    nonisolated static let autoRefreshIntervalKey = "autoRefreshInterval"
    nonisolated static let liveActivityDismissDelayKey = "liveActivityDismissDelay"
    nonisolated static let profileAvatarBase64Key = "profileAvatarBase64"
    nonisolated static let isProUnlockedKey = "isProUnlocked"
    nonisolated static let debugProOverrideKey = "debugProOverride"
    nonisolated static let showDebugTierPillKey = "showDebugTierPill"

    nonisolated static var defaults: UserDefaults {
        UserDefaults(suiteName: appGroupIdentifier) ?? .standard
    }

    nonisolated static func resetUserSessionData(in defaults: UserDefaults = SharedStore.defaults) {
        let keysToRemove = [
            selectedStopIDKey,
            selectedStopNameKey,
            selectedStationIDKey,
            selectedNorthboundStopIDKey,
            selectedSouthboundStopIDKey,
            selectedTransitMethodKey,
            savedRoutesKey,
            appThemeKey,
            hapticsEnabledKey,
            distanceUnitKey,
            autoRefreshIntervalKey,
            liveActivityDismissDelayKey,
            profileAvatarBase64Key,
        ]
        for key in keysToRemove {
            defaults.removeObject(forKey: key)
        }
    }
}

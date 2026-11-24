import Foundation

enum SharedStore {
    static let appGroupIdentifier = "group.net.rozar.soundly"
    static let selectedStopIDKey = "selectedStopID"
    static let selectedStopNameKey = "selectedStopName"
    static let selectedStationIDKey = "selectedStationID"
    static let selectedNorthboundStopIDKey = "selectedNorthboundStopID"
    static let selectedSouthboundStopIDKey = "selectedSouthboundStopID"
    static let selectedTransitMethodKey = "selectedTransitMethod"
    static let savedRoutesKey = "savedRoutes"
    static let appThemeKey = "appTheme"
    static let hapticsEnabledKey = "hapticsEnabled"
    static let distanceUnitKey = "distanceUnit"
    static let autoRefreshIntervalKey = "autoRefreshInterval"
    static let liveActivityDismissDelayKey = "liveActivityDismissDelay"
    static let profileAvatarBase64Key = "profileAvatarBase64"

    static var defaults: UserDefaults {
        UserDefaults(suiteName: appGroupIdentifier) ?? .standard
    }

    static func resetUserSessionData(in defaults: UserDefaults = SharedStore.defaults) {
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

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

    static var defaults: UserDefaults {
        UserDefaults(suiteName: appGroupIdentifier) ?? .standard
    }
}

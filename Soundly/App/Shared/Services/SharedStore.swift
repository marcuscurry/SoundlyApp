import Foundation
#if canImport(WidgetKit)
import WidgetKit
#endif

struct SharedStationArrivalsCache: Codable {
    let stopKey: String
    let arrivals: [Arrival]
    let alerts: [TransitAlert]
    let timestamp: Date
}

enum SharedStore {
    nonisolated static let appGroupIdentifier = "group.net.rozar.soundly"
    nonisolated static let activeSignedInUIDKey = "activeSignedInUID"
    nonisolated static let latestStationArrivalsCacheKey = "latestStationArrivalsCache_v1"
    nonisolated static let multiStationArrivalsCacheKey = "multiStationArrivalsCache_v1"
    nonisolated static let tabbedMeridianActiveMapKey = "tabbedMeridianActiveBySignature_v1"
    nonisolated static let lastPeerWidgetSyncReloadAtKey = "lastPeerWidgetSyncReloadAt_v1"
    nonisolated private static let maxMultiStationCacheEntries = 8

    // MARK: - Tier 1: Account-Owned Domain Data Keys (Strictly Scoped per UID)

    nonisolated static let selectedStopIDKey = "selectedStopID"
    nonisolated static let selectedStopNameKey = "selectedStopName"
    nonisolated static let selectedStationIDKey = "selectedStationID"
    nonisolated static let selectedNorthboundStopIDKey = "selectedNorthboundStopID"
    nonisolated static let selectedSouthboundStopIDKey = "selectedSouthboundStopID"
    nonisolated static let selectedTransitMethodKey = "selectedTransitMethod"
    nonisolated static let savedRoutesKey = "savedRoutes"
    nonisolated static let recentStationIDsKey = "recentStationIDs"
    nonisolated static let profileAvatarBase64Key = "profileAvatarBase64"
    nonisolated static let avatarPendingCloudUploadKey = "avatarPendingCloudUpload"
    nonisolated static let avatarPendingCloudDeleteKey = "avatarPendingCloudDelete"
    nonisolated static let isProUnlockedKey = "isProUnlocked"

    // MARK: - Tier 2: Synced User Preference Keys (Synced to users/{uid}, Reset on Sign-Out)

    nonisolated static let appThemeKey = "appTheme"
    nonisolated static let distanceUnitKey = "distanceUnit"
    nonisolated static let autoRefreshIntervalKey = "autoRefreshInterval"
    nonisolated static let liveActivityDismissDelayKey = "liveActivityDismissDelay"
    nonisolated static let departureAlertLeadMinutesKey = "departureAlertLeadMinutes"

    // MARK: - Tier 3: Device-Only Settings & Per-UID On-Device Ride Stats Keys

    nonisolated static let appIconKey = "selectedAppIcon"
    nonisolated static let widgetTrainStyleKey = "widgetTrainStyle"
    nonisolated static let hapticsEnabledKey = "hapticsEnabled"
    nonisolated static let rideStatsTrackingEnabledKey = "rideStatsTrackingEnabled"
    nonisolated static let rideStatsPromptedAlwaysKey = "rideStatsPromptedAlways"
    nonisolated static let dismissedOnboardingTipsKey = "dismissedOnboardingTips_v1"
    nonisolated static let hasSeenProWelcomePassKey = "hasSeenProWelcomePass_v1"
    nonisolated static let debugProOverrideKey = "debugProOverride"
    nonisolated static let showDebugTierPillKey = "showDebugTierPill"
    nonisolated static let shakeAndScreenshotFeedbackEnabledKey = "shakeAndScreenshotFeedbackEnabled"
    nonisolated static let persistedWatchedTrainSnapshotKey = "persistedWatchedTrainSnapshot_v1"
    nonisolated static let promptedWatchedTrainIDsKey = "promptedWatchedTrainIDs_v1"
    nonisolated static let commuteAlertsKey = "commuteAlerts_v1"

    nonisolated private static let userScopeInitializedSuffix = "initialized"

    nonisolated static let allowedDepartureLeadMinutes: [Int] = [2, 5, 10, 15]
    nonisolated static let defaultDepartureLeadMinutes = 5
    nonisolated static let maxRecentStations = 4
    nonisolated static let maxQuickSwitchStations = 6

    nonisolated private static let tier1And2StringKeys: [String] = [
        selectedStopIDKey,
        selectedStopNameKey,
        selectedStationIDKey,
        selectedNorthboundStopIDKey,
        selectedSouthboundStopIDKey,
        selectedTransitMethodKey,
        savedRoutesKey,
        appThemeKey,
        distanceUnitKey,
    ]

    nonisolated private static let tier2IntegerKeys: [String] = [
        autoRefreshIntervalKey,
        liveActivityDismissDelayKey,
        departureAlertLeadMinutesKey,
    ]

    /// Shared singleton App Group `UserDefaults` instance so SwiftUI `@AppStorage(store:)` maintains
    /// stable store identity across view re-renders instead of re-allocating per access.
    nonisolated(unsafe) static let defaults: UserDefaults = UserDefaults(suiteName: appGroupIdentifier) ?? .standard

    // MARK: - Per-UID Scope Addressing

    /// Converts any Firebase UID into an injective, filesystem- and `UserDefaults`-safe ASCII token.
    nonisolated static func sanitizedUserToken(_ uid: String) -> String {
        let trimmed = uid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "anonymous" }

        var output = ""
        output.reserveCapacity(trimmed.utf8.count)
        for byte in trimmed.utf8 {
            let isAlphaNumOrDash =
                (byte >= 0x30 && byte <= 0x39) ||
                (byte >= 0x41 && byte <= 0x5A) ||
                (byte >= 0x61 && byte <= 0x7A) ||
                byte == 0x2D
            if isAlphaNumOrDash {
                output.append(Character(UnicodeScalar(byte)))
            } else if byte == 0x5F {
                output.append("__")
            } else {
                output.append(String(format: "_%02X", byte))
            }
        }
        return output
    }

    nonisolated static func scopedKey(_ baseKey: String, forUID uid: String) -> String {
        "user.\(sanitizedUserToken(uid)).\(baseKey)"
    }

    nonisolated static func rideStatsTrackingEnabledKey(forUID uid: String) -> String {
        scopedKey(rideStatsTrackingEnabledKey, forUID: uid)
    }

    nonisolated static func activeSignedInUID(in defaults: UserDefaults = SharedStore.defaults) -> String? {
        guard let raw = defaults.string(forKey: activeSignedInUIDKey) else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    nonisolated static func hasActiveSignedInUser(in defaults: UserDefaults = SharedStore.defaults) -> Bool {
        activeSignedInUID(in: defaults) != nil
    }

    nonisolated static func hasInitializedUserScope(
        forUID uid: String,
        in defaults: UserDefaults = SharedStore.defaults
    ) -> Bool {
        let trimmed = uid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return defaults.bool(forKey: scopedKey(userScopeInitializedSuffix, forUID: trimmed))
    }

    // MARK: - 3-Tier Session Activation, Persistence & Sign-Out Isolation

    /// Saves the currently active Tier 1 (account data) and Tier 2 (synced preferences) working values
    /// into `user.<uid>.*` so each user's routes, station, and preferences stay isolated on this device.
    nonisolated static func persistActiveSessionToUserScope(
        uid: String,
        in defaults: UserDefaults = SharedStore.defaults
    ) {
        let trimmed = uid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        for key in tier1And2StringKeys {
            let scoped = scopedKey(key, forUID: trimmed)
            if let value = defaults.string(forKey: key) {
                defaults.set(value, forKey: scoped)
            } else {
                defaults.removeObject(forKey: scoped)
            }
        }

        for key in tier2IntegerKeys {
            let scoped = scopedKey(key, forUID: trimmed)
            if defaults.object(forKey: key) != nil {
                defaults.set(defaults.integer(forKey: key), forKey: scoped)
            } else {
                defaults.removeObject(forKey: scoped)
            }
        }

        let scopedRecents = scopedKey(recentStationIDsKey, forUID: trimmed)
        if let recents = defaults.stringArray(forKey: recentStationIDsKey) {
            defaults.set(recents, forKey: scopedRecents)
        } else {
            defaults.removeObject(forKey: scopedRecents)
        }

        defaults.set(true, forKey: scopedKey(userScopeInitializedSuffix, forUID: trimmed))
    }

    /// Activates `uid`'s isolated Tier 1 & Tier 2 local state while preserving Tier 3 device-only settings.
    /// Brand-new accounts on this device always start with clean defaults (`"[]"` routes, no station) rather
    /// than inheriting leftover machine state from another account.
    nonisolated static func activateUserSession(
        uid: String,
        in defaults: UserDefaults = SharedStore.defaults
    ) {
        let trimmed = uid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            deactivateUserSession(in: defaults)
            return
        }

        let previousUID = activeSignedInUID(in: defaults)
        if let previousUID, previousUID != trimmed {
            persistActiveSessionToUserScope(uid: previousUID, in: defaults)
        }

        if previousUID == trimmed && hasInitializedUserScope(forUID: trimmed, in: defaults) {
            persistActiveSessionToUserScope(uid: trimmed, in: defaults)
            return
        }

        clearActiveUserWorkingKeys(in: defaults)
        defaults.set(trimmed, forKey: activeSignedInUIDKey)

        if hasInitializedUserScope(forUID: trimmed, in: defaults) {
            for key in tier1And2StringKeys {
                if let stored = defaults.string(forKey: scopedKey(key, forUID: trimmed)) {
                    defaults.set(stored, forKey: key)
                }
            }
            for key in tier2IntegerKeys {
                let scoped = scopedKey(key, forUID: trimmed)
                if defaults.object(forKey: scoped) != nil {
                    defaults.set(defaults.integer(forKey: scoped), forKey: key)
                }
            }
            if let storedRecents = defaults.stringArray(forKey: scopedKey(recentStationIDsKey, forUID: trimmed)) {
                defaults.set(storedRecents, forKey: recentStationIDsKey)
            }
        } else {
            defaults.set("[]", forKey: savedRoutesKey)
            defaults.set("[]", forKey: scopedKey(savedRoutesKey, forUID: trimmed))
            defaults.set(true, forKey: scopedKey(userScopeInitializedSuffix, forUID: trimmed))
        }
    }

    /// Signs out the active user session: snapshots the outgoing user's Tier 1 & Tier 2 cache under their UID,
    /// wipes all active working/widget keys so the next user starts clean, and leaves Tier 3 device-only settings
    /// (`selectedAppIcon`, `widgetTrainStyle`, `hapticsEnabled`) untouched on the device.
    nonisolated static func deactivateUserSession(
        preserveOutgoingUserCache: Bool = true,
        in defaults: UserDefaults = SharedStore.defaults
    ) {
        if preserveOutgoingUserCache, let outgoingUID = activeSignedInUID(in: defaults) {
            persistActiveSessionToUserScope(uid: outgoingUID, in: defaults)
        }

        defaults.removeObject(forKey: activeSignedInUIDKey)
        defaults.removeObject(forKey: isProUnlockedKey)
        clearActiveUserWorkingKeys(in: defaults)
    }

    /// Permanently deletes all local Tier 1, Tier 2, and Ride Stats opt-in keys belonging to `uid` (used on Delete Account).
    nonisolated static func purgeUserScope(
        uid: String,
        in defaults: UserDefaults = SharedStore.defaults
    ) {
        let trimmed = uid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if activeSignedInUID(in: defaults) == trimmed {
            deactivateUserSession(preserveOutgoingUserCache: false, in: defaults)
        }

        let allScopedSuffixes =
            tier1And2StringKeys +
            tier2IntegerKeys +
            [
                recentStationIDsKey,
                rideStatsTrackingEnabledKey,
                dismissedOnboardingTipsKey,
                hasSeenProWelcomePassKey,
                profileAvatarBase64Key,
                avatarPendingCloudUploadKey,
                avatarPendingCloudDeleteKey,
                userScopeInitializedSuffix,
            ]
        for suffix in allScopedSuffixes {
            defaults.removeObject(forKey: scopedKey(suffix, forUID: trimmed))
        }
    }

    nonisolated private static func clearActiveUserWorkingKeys(in defaults: UserDefaults) {
        let activeWorkingKeys =
            tier1And2StringKeys +
            tier2IntegerKeys +
            [
                recentStationIDsKey,
                latestStationArrivalsCacheKey,
                multiStationArrivalsCacheKey,
                tabbedMeridianActiveMapKey,
                lastPeerWidgetSyncReloadAtKey,
                profileAvatarBase64Key,
                persistedWatchedTrainSnapshotKey,
                promptedWatchedTrainIDsKey,
            ]
        for key in activeWorkingKeys {
            defaults.removeObject(forKey: key)
        }
    }

    // MARK: - Effective Preference Resolvers

    /// Resolves the user's selected Home Screen widget train silhouette style, defaulting to Option 1 (`.aeroN700`).
    nonisolated static func effectiveWidgetTrainStyle(
        in defaults: UserDefaults = SharedStore.defaults
    ) -> WidgetTrainStyle {
        guard let raw = defaults.string(forKey: widgetTrainStyleKey),
              let style = WidgetTrainStyle(rawValue: raw) else {
            return .defaultStyle
        }
        return style
    }

    /// Resolves the user's selected app icon design, defaulting to `.pugetTeal` (Default).
    nonisolated static func effectiveAppIconOption(
        in defaults: UserDefaults = SharedStore.defaults
    ) -> AppIconOption {
        guard let raw = defaults.string(forKey: appIconKey),
              let option = AppIconOption(rawValue: raw) else {
            return .defaultOption
        }
        return option
    }

    /// Resolves the user's Live Activity dismiss delay while preserving `0` ("Immediate") when explicitly set,
    /// and defaulting to `120` seconds (2 minutes) only when no preference has been saved yet.
    nonisolated static func effectiveLiveActivityDismissDelaySeconds(
        in defaults: UserDefaults = SharedStore.defaults
    ) -> TimeInterval {
        guard defaults.object(forKey: liveActivityDismissDelayKey) != nil else {
            return 120
        }
        return TimeInterval(max(0, defaults.integer(forKey: liveActivityDismissDelayKey)))
    }

    /// Resolves the user's departure alert lead time in minutes, defaulting to `5` minutes when unset or invalid.
    nonisolated static func effectiveDepartureAlertLeadMinutes(
        in defaults: UserDefaults = SharedStore.defaults
    ) -> Int {
        guard defaults.object(forKey: departureAlertLeadMinutesKey) != nil else {
            return defaultDepartureLeadMinutes
        }
        let stored = defaults.integer(forKey: departureAlertLeadMinutesKey)
        return allowedDepartureLeadMinutes.contains(stored) ? stored : defaultDepartureLeadMinutes
    }

    nonisolated static func recentStationIDs(
        in defaults: UserDefaults = SharedStore.defaults
    ) -> [String] {
        let stored = defaults.stringArray(forKey: recentStationIDsKey) ?? []
        var unique: [String] = []
        for rawID in stored {
            let trimmed = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  TransitStation.stationPair(id: trimmed) != nil,
                  !unique.contains(trimmed) else {
                continue
            }
            unique.append(trimmed)
            if unique.count >= maxRecentStations {
                break
            }
        }
        return unique
    }

    nonisolated static func recordRecentStationID(
        _ stationID: String,
        in defaults: UserDefaults = SharedStore.defaults
    ) {
        let trimmed = stationID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, TransitStation.stationPair(id: trimmed) != nil else { return }

        var updated = recentStationIDs(in: defaults)
        updated.removeAll { $0 == trimmed }
        updated.insert(trimmed, at: 0)
        if updated.count > maxRecentStations {
            updated = Array(updated.prefix(maxRecentStations))
        }
        defaults.set(updated, forKey: recentStationIDsKey)
        if let activeUID = activeSignedInUID(in: defaults) {
            defaults.set(updated, forKey: scopedKey(recentStationIDsKey, forUID: activeUID))
        }
    }

    nonisolated static func quickSwitchStations(
        currentStationID: String?,
        savedRoutes: [SavedRoute] = [],
        in defaults: UserDefaults = SharedStore.defaults
    ) -> [TransitStationPair] {
        var candidateIDs = recentStationIDs(in: defaults)
        for route in savedRoutes {
            candidateIDs.append(route.originStationID)
            candidateIDs.append(route.destinationStationID)
        }

        var seen: Set<String> = []
        if let currentStationID, !currentStationID.isEmpty {
            seen.insert(currentStationID)
        }

        var result: [TransitStationPair] = []
        for id in candidateIDs {
            guard !seen.contains(id),
                  let pair = TransitStation.stationPair(id: id) else {
                continue
            }
            seen.insert(id)
            result.append(pair)
            if result.count >= maxQuickSwitchStations {
                break
            }
        }
        return result
    }

    nonisolated static func stationCacheStopKey(for stopIDs: [String]) -> String {
        stopIDs.filter { !$0.isEmpty }.sorted().joined(separator: ",")
    }

    static func saveStationArrivalsCache(
        stopIDs: [String],
        arrivals: [Arrival],
        alerts: [TransitAlert] = [],
        preserveExistingAlerts: Bool = false,
        timestamp: Date = .now,
        in defaults: UserDefaults = SharedStore.defaults
    ) {
        let stopKey = stationCacheStopKey(forStopIDs: stopIDs)
        guard !stopKey.isEmpty else { return }

        var map: [String: SharedStationArrivalsCache] = [:]
        if let existingData = defaults.data(forKey: multiStationArrivalsCacheKey),
           let existingMap = try? JSONDecoder().decode([String: SharedStationArrivalsCache].self, from: existingData) {
            map = existingMap
        }

        let effectiveAlerts: [TransitAlert]
        if preserveExistingAlerts && alerts.isEmpty {
            if let existing = map[stopKey], !existing.alerts.isEmpty {
                effectiveAlerts = existing.alerts.filter { $0.isActive(at: timestamp) }
            } else if let latestData = defaults.data(forKey: latestStationArrivalsCacheKey),
                      let latest = try? JSONDecoder().decode(SharedStationArrivalsCache.self, from: latestData),
                      latest.stopKey == stopKey {
                effectiveAlerts = latest.alerts.filter { $0.isActive(at: timestamp) }
            } else {
                effectiveAlerts = alerts
            }
        } else {
            effectiveAlerts = alerts
        }

        let payload = SharedStationArrivalsCache(
            stopKey: stopKey,
            arrivals: arrivals,
            alerts: effectiveAlerts,
            timestamp: timestamp
        )
        if let encoded = try? JSONEncoder().encode(payload) {
            defaults.set(encoded, forKey: latestStationArrivalsCacheKey)
        }

        map[stopKey] = payload

        if map.count > maxMultiStationCacheEntries {
            let kept = map
                .sorted { $0.value.timestamp > $1.value.timestamp }
                .prefix(maxMultiStationCacheEntries)
            map = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }

        if let encodedMap = try? JSONEncoder().encode(map) {
            defaults.set(encodedMap, forKey: multiStationArrivalsCacheKey)
        }
    }

    nonisolated private static func stationCacheStopKey(forStopIDs stopIDs: [String]) -> String {
        stationCacheStopKey(for: stopIDs)
    }

    static func loadStationArrivalsCache(
        forStopIDs stopIDs: [String],
        maxAge: TimeInterval? = nil,
        now: Date = .now,
        in defaults: UserDefaults = SharedStore.defaults
    ) -> SharedStationArrivalsCache? {
        let stopKey = stationCacheStopKey(for: stopIDs)
        guard !stopKey.isEmpty else {
            return nil
        }

        let decoded: SharedStationArrivalsCache
        if let data = defaults.data(forKey: latestStationArrivalsCacheKey),
           let latest = try? JSONDecoder().decode(SharedStationArrivalsCache.self, from: data),
           latest.stopKey == stopKey {
            decoded = latest
        } else if let mapData = defaults.data(forKey: multiStationArrivalsCacheKey),
                  let map = try? JSONDecoder().decode([String: SharedStationArrivalsCache].self, from: mapData),
                  let cached = map[stopKey] {
            decoded = cached
        } else {
            return nil
        }

        if let maxAge, now.timeIntervalSince(decoded.timestamp) > maxAge {
            return nil
        }

        let nowMs = Int64(now.timeIntervalSince1970 * 1_000)
        let futureArrivals = decoded.arrivals.filter {
            $0.shouldDisplayOnArrivalBoard(at: now)
                || nowMs <= max($0.effectiveDepartureTimeMs, $0.effectiveArrivalTimeMs + 15_000)
        }
        let activeAlerts = decoded.alerts.filter { $0.isActive(at: now) }
        return SharedStationArrivalsCache(
            stopKey: decoded.stopKey,
            arrivals: futureArrivals,
            alerts: activeAlerts,
            timestamp: decoded.timestamp
        )
    }

    /// Full reset of active transit, display, and device preferences (used by Reset Preferences and unit tests).
    /// For Sign-Out isolation (which preserves Tier 3 device settings), call `deactivateUserSession(in:)`.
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
            appIconKey,
            widgetTrainStyleKey,
            hapticsEnabledKey,
            distanceUnitKey,
            autoRefreshIntervalKey,
            liveActivityDismissDelayKey,
            departureAlertLeadMinutesKey,
            commuteAlertsKey,
            recentStationIDsKey,
            latestStationArrivalsCacheKey,
            multiStationArrivalsCacheKey,
            tabbedMeridianActiveMapKey,
            lastPeerWidgetSyncReloadAtKey,
            profileAvatarBase64Key,
        ]
        for key in keysToRemove {
            defaults.removeObject(forKey: key)
        }
    }

    /// Selects `station` in shared storage (used when tapping an active station on the Multi-Station widget).
    nonisolated static func activateDeepLinkedStation(
        _ station: TransitStationPair,
        in defaults: UserDefaults = SharedStore.defaults
    ) {
        let currentRawMethod = defaults.string(forKey: selectedTransitMethodKey) ?? TransitMethod.line1.rawValue
        let currentMethod = TransitMethod(rawValue: currentRawMethod) ?? .line1
        let resolvedMethod: TransitMethod
        if station.isOnLine2 && !station.isOnLine1 {
            resolvedMethod = .line2
        } else if station.isOnLine1 && !station.isOnLine2 {
            resolvedMethod = .line1
        } else {
            resolvedMethod = TransitMethod.productionMethods.contains(currentMethod) ? currentMethod : .line1
        }

        defaults.set(station.id, forKey: selectedStationIDKey)
        defaults.set(station.southboundStop.stopID, forKey: selectedStopIDKey)
        defaults.set(station.name, forKey: selectedStopNameKey)
        defaults.set(station.northboundStop.stopID, forKey: selectedNorthboundStopIDKey)
        defaults.set(station.southboundStop.stopID, forKey: selectedSouthboundStopIDKey)
        defaults.set(resolvedMethod.rawValue, forKey: selectedTransitMethodKey)
        recordRecentStationID(station.id, in: defaults)
        if let activeUID = activeSignedInUID(in: defaults) {
            persistActiveSessionToUserScope(uid: activeUID, in: defaults)
        }
    }

    /// Reloads both the single-station and multi-station Home Screen widgets.
    nonisolated static func reloadAllTransitWidgets() {
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadTimelines(ofKind: TabbedMeridianWidgetConfig.singleStationWidgetKind)
        WidgetCenter.shared.reloadTimelines(ofKind: TabbedMeridianWidgetConfig.widgetKind)
        #endif
    }

    /// Coalesced cross-widget sync notification with a hard cooldown fuse so peer widget timelines stay
    /// locked onto the same freshly fetched `SharedStationArrivalsCache` without ever ping-pong looping.
    @discardableResult
    nonisolated static func notifyPeerWidgetIfEligible(
        kind: String,
        minInterval: TimeInterval = 20,
        now: Date = .now,
        in defaults: UserDefaults = SharedStore.defaults
    ) -> Bool {
        let lastEpoch = defaults.double(forKey: lastPeerWidgetSyncReloadAtKey)
        let nowEpoch = now.timeIntervalSince1970
        if lastEpoch > 0 && (nowEpoch - lastEpoch) < minInterval {
            return false
        }
        defaults.set(nowEpoch, forKey: lastPeerWidgetSyncReloadAtKey)
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadTimelines(ofKind: kind)
        #endif
        return true
    }
}

import Foundation

enum TabbedMeridianWidgetConfig {
    nonisolated static let widgetKind = "MultiStationTransitWidget"
    nonisolated static let singleStationWidgetKind = "TransitWidget"
    nonisolated static let maxTabs = 3
    nonisolated static let noneStationID = "__none__"
    nonisolated private static let maxStoredTabSelections = 16

    /// Resolves 1...3 deduplicated `TransitStationPair` tabs from the widget's 3 optional configuration slots.
    /// - When all slots are `nil` (unconfigured widget just added from the gallery), returns up to 3 personalized default stations.
    /// - When one or more slots are configured, strips `"__none__"` and duplicates while preserving order, strictly capped at 3.
    nonisolated static func resolveTabs(
        configuredIDs: [String?],
        in defaults: UserDefaults = SharedStore.defaults
    ) -> [TransitStationPair] {
        let hasAnyExplicitSlot = configuredIDs.contains { $0 != nil }
        if !hasAnyExplicitSlot {
            return defaultTabs(in: defaults)
        }

        var seen: Set<String> = []
        var resolved: [TransitStationPair] = []

        for rawID in configuredIDs {
            guard let trimmed = rawID?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty,
                  trimmed != noneStationID,
                  let pair = TransitStation.stationPair(id: trimmed),
                  seen.insert(pair.id).inserted else {
                continue
            }
            resolved.append(pair)
            if resolved.count >= maxTabs {
                break
            }
        }

        if resolved.isEmpty {
            return Array(defaultTabs(in: defaults).prefix(1))
        }
        return resolved
    }

    /// Personalized fallback up to 3 unique stations: active Home station -> recent stations -> saved route endpoints -> major hubs.
    nonisolated static func defaultTabs(
        in defaults: UserDefaults = SharedStore.defaults
    ) -> [TransitStationPair] {
        var candidateIDs: [String] = []

        if let selectedStationID = defaults.string(forKey: SharedStore.selectedStationIDKey),
           !selectedStationID.isEmpty {
            candidateIDs.append(selectedStationID)
        } else if let selectedStopID = defaults.string(forKey: SharedStore.selectedStopIDKey),
                  !selectedStopID.isEmpty,
                  let pair = TransitStation.stationPair(containing: selectedStopID) {
            candidateIDs.append(pair.id)
        }

        candidateIDs.append(contentsOf: SharedStore.recentStationIDs(in: defaults))

        if let rawRoutes = defaults.string(forKey: SharedStore.savedRoutesKey) {
            for route in SavedRoute.decodeList(from: rawRoutes) {
                candidateIDs.append(route.originStationID)
                candidateIDs.append(route.destinationStationID)
            }
        }

        candidateIDs.append(contentsOf: [
            "Westlake Station",
            "Capitol Hill Station",
            "Bellevue Downtown",
            "University of Washington Station",
        ])

        var seen: Set<String> = []
        var tabs: [TransitStationPair] = []
        for rawID in candidateIDs {
            let trimmed = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let pair = TransitStation.stationPair(id: trimmed),
                  seen.insert(pair.id).inserted else {
                continue
            }
            tabs.append(pair)
            if tabs.count >= maxTabs {
                break
            }
        }
        return tabs
    }

    /// Stable signature for a widget instance's configured tab list so multiple widgets maintain independent active tabs.
    nonisolated static func configurationSignature(for tabs: [TransitStationPair]) -> String {
        tabs.prefix(maxTabs).map(\.id).joined(separator: "|")
    }

    /// Resolves the currently selected station tab for `tabs`, falling back to `tabs.first` if unset or removed during Edit Widget.
    nonisolated static func activeStation(
        for tabs: [TransitStationPair],
        in defaults: UserDefaults = SharedStore.defaults
    ) -> TransitStationPair? {
        let clampedTabs = Array(tabs.prefix(maxTabs))
        guard let first = clampedTabs.first else { return nil }
        guard clampedTabs.count > 1 else { return first }

        let signature = configurationSignature(for: clampedTabs)
        if let map = defaults.dictionary(forKey: SharedStore.tabbedMeridianActiveMapKey) as? [String: String],
           let storedStationID = map[signature],
           let match = clampedTabs.first(where: { $0.id == storedStationID }) {
            return match
        }
        return first
    }

    /// Resolves the stored active station ID for a configuration signature, or `nil` if no tab has been tapped yet.
    nonisolated static func storedActiveStationID(
        for configurationSignature: String,
        in defaults: UserDefaults = SharedStore.defaults
    ) -> String? {
        let trimmedSig = configurationSignature.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSig.isEmpty,
              let map = defaults.dictionary(forKey: SharedStore.tabbedMeridianActiveMapKey) as? [String: String],
              let stored = map[trimmedSig]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !stored.isEmpty else {
            return nil
        }
        return stored
    }

    /// Resolves the currently active station ID purely from `configurationSignature` + shared defaults
    /// (falling back to the first station in the signature when no tab has been explicitly tapped yet).
    nonisolated static func effectiveActiveStationID(
        for configurationSignature: String,
        in defaults: UserDefaults = SharedStore.defaults
    ) -> String? {
        if let stored = storedActiveStationID(for: configurationSignature, in: defaults) {
            return stored
        }
        return configurationSignature
            .split(separator: "|", maxSplits: 1, omittingEmptySubsequences: true)
            .first
            .map(String.init)
    }

    /// Persists the user's tapped tab selection for a specific widget tab-list signature.
    nonisolated static func setActiveStation(
        stationID: String,
        configurationSignature: String,
        in defaults: UserDefaults = SharedStore.defaults
    ) {
        let trimmedStation = stationID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSig = configurationSignature.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedStation.isEmpty, !trimmedSig.isEmpty else { return }

        var map = (defaults.dictionary(forKey: SharedStore.tabbedMeridianActiveMapKey) as? [String: String]) ?? [:]
        map[trimmedSig] = trimmedStation

        if map.count > maxStoredTabSelections {
            // Keep the newly updated signature plus deterministic slice of remaining keys
            var pruned: [String: String] = [trimmedSig: trimmedStation]
            for (key, val) in map where key != trimmedSig {
                pruned[key] = val
                if pruned.count >= maxStoredTabSelections {
                    break
                }
            }
            map = pruned
        }

        defaults.set(map, forKey: SharedStore.tabbedMeridianActiveMapKey)
    }

    // MARK: - Interactive Tab-Switch Fast-Path Coordination

    struct InteractiveTabSwitchMarker: Codable, Equatable {
        let stationID: String
        let timestamp: Date
    }

    /// Window during which a `timeline(for:in:)` call following `SelectTabbedMeridianStationIntent`
    /// is treated as an interactive tab switch and bypasses blocking multi-tab network fetches.
    nonisolated static let interactiveTabSwitchMarkerTTL: TimeInterval = 12

    /// Shorter network deadline used only when an interactively tapped tab has zero usable cache.
    nonisolated static let interactiveTabSwitchNetworkDeadline: TimeInterval = 4.5

    /// Minimum delay before asking WidgetKit for a background refresh after serving stale (>5m) cache on a tap.
    nonisolated static let staleTabRevalidateDelay: TimeInterval = 15

    /// Records that the user just interactively switched to `stationID` on the widget matching `configurationSignature`.
    nonisolated static func markInteractiveTabSwitch(
        stationID: String,
        configurationSignature: String,
        at now: Date = .now,
        in defaults: UserDefaults = SharedStore.defaults
    ) {
        let trimmedStation = stationID.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSig = configurationSignature.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedStation.isEmpty, !trimmedSig.isEmpty else { return }

        var map = loadInteractiveTabSwitchMap(in: defaults)
        map[trimmedSig] = InteractiveTabSwitchMarker(stationID: trimmedStation, timestamp: now)

        if map.count > maxStoredTabSelections {
            let kept = map
                .sorted { $0.value.timestamp > $1.value.timestamp }
                .prefix(maxStoredTabSelections)
            map = Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
        }

        if let encoded = try? JSONEncoder().encode(map) {
            defaults.set(encoded, forKey: SharedStore.tabbedMeridianTabSwitchMarkerKey)
        }
    }

    /// Returns `true` and consumes the marker if `configurationSignature` just switched to `activeStationID`
    /// within `maxAge` seconds. Preserves newer markers written by rapid subsequent taps.
    @discardableResult
    nonisolated static func consumeInteractiveTabSwitch(
        for configurationSignature: String,
        activeStationID: String,
        maxAge: TimeInterval = interactiveTabSwitchMarkerTTL,
        now: Date = .now,
        in defaults: UserDefaults = SharedStore.defaults
    ) -> Bool {
        let trimmedSig = configurationSignature.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSig.isEmpty else { return false }

        var map = loadInteractiveTabSwitchMap(in: defaults)
        guard let marker = map[trimmedSig] else { return false }

        let age = now.timeIntervalSince(marker.timestamp)
        if age > maxAge || age < -5 {
            map.removeValue(forKey: trimmedSig)
            saveInteractiveTabSwitchMap(map, in: defaults)
            return false
        }

        guard marker.stationID == activeStationID else {
            return false
        }

        map.removeValue(forKey: trimmedSig)
        saveInteractiveTabSwitchMap(map, in: defaults)
        return true
    }

    nonisolated private static func loadInteractiveTabSwitchMap(
        in defaults: UserDefaults
    ) -> [String: InteractiveTabSwitchMarker] {
        guard let data = defaults.data(forKey: SharedStore.tabbedMeridianTabSwitchMarkerKey),
              let map = try? JSONDecoder().decode([String: InteractiveTabSwitchMarker].self, from: data) else {
            return [:]
        }
        return map
    }

    nonisolated private static func saveInteractiveTabSwitchMap(
        _ map: [String: InteractiveTabSwitchMarker],
        in defaults: UserDefaults
    ) {
        if map.isEmpty {
            defaults.removeObject(forKey: SharedStore.tabbedMeridianTabSwitchMarkerKey)
        } else if let encoded = try? JSONEncoder().encode(map) {
            defaults.set(encoded, forKey: SharedStore.tabbedMeridianTabSwitchMarkerKey)
        }
    }

    /// Decision plan for `TabbedMeridianTimelineProvider.timeline(for:in:)`.
    enum TimelineFetchPlan: Equatable {
        /// Serve `activeStation` from cache immediately with zero network wait.
        /// `nextReloadInterval` is the `.after(...)` reload policy delay (while timeline entries still span a full countdown horizon).
        case serveCachedImmediately(nextReloadInterval: TimeInterval)
        /// Fetch only the active station's stops (fast path on cold cache miss during an interactive tap).
        case fetchActiveStationOnly
        /// Standard background/scheduled refresh: pre-warm all stale configured tabs together.
        case fetchStaleTabs
    }

    /// Determines whether `MultiStationTransitWidget` can swap tabs immediately from cache with zero network wait,
    /// fetch only the tapped station on a cold cache miss, or perform a full multi-tab background pre-warm.
    static func resolveTimelineFetchPlan(
        isInteractiveTabSwitch: Bool,
        activeStationCache: SharedStationArrivalsCache?,
        activeMethod: TransitMethod,
        hasAnyStaleTab: Bool,
        normalRefreshInterval: TimeInterval,
        staleFallbackMaxAge: TimeInterval,
        now: Date = .now
    ) -> TimelineFetchPlan {
        guard isInteractiveTabSwitch else {
            if !hasAnyStaleTab, let activeStationCache {
                let age = max(0, now.timeIntervalSince(activeStationCache.timestamp))
                let remaining = max(30, normalRefreshInterval - age)
                return .serveCachedImmediately(nextReloadInterval: remaining)
            }
            return .fetchStaleTabs
        }

        guard let cached = activeStationCache else {
            return .fetchActiveStationOnly
        }

        let age = max(0, now.timeIntervalSince(cached.timestamp))
        guard age <= staleFallbackMaxAge else {
            return .fetchActiveStationOnly
        }

        let visibleNow = visibleArrivalsForSlice(
            from: cached.arrivals,
            method: activeMethod,
            sliceDate: now,
            fetchedAt: cached.timestamp,
            perDirectionLimit: 3
        )
        let isNightClosed = visibleNow.isEmpty && activeMethod.isCurrentlyClosedForNight(at: now)
        let hasUsableContent = !visibleNow.isEmpty || isNightClosed || age <= sharedFreshCacheTTL

        guard hasUsableContent else {
            return .fetchActiveStationOnly
        }

        if age <= normalRefreshInterval {
            // Preserve the true 5-minute refresh cadence from when this station was actually fetched.
            let remaining = max(30, normalRefreshInterval - age)
            return .serveCachedImmediately(nextReloadInterval: remaining)
        }

        // Cache is older than one refresh cycle (5–20m) but still has valid upcoming trains:
        // swap tabs instantaneously and let WidgetKit revalidate in the background shortly afterward.
        return .serveCachedImmediately(nextReloadInterval: staleTabRevalidateDelay)
    }

    /// Compact, uniform-length station label tailored for 1, 2, or 3 pills across a `.systemMedium` widget header.
    nonisolated static func tabTitle(for stationName: String, tabCount: Int) -> String {
        let compact = TransitActivityAttributes.compactStationTitle(stationName)
        guard tabCount >= 3 else {
            return compact
        }

        switch compact {
        case "Mountlake Terrace":
            return "Mountlake"
        case "Tukwila Intl Blvd":
            return "Tukwila"
        case "Kent Des Moines":
            return "Kent DM"
        case "Marymoor Village":
            return "Marymoor"
        case "Overlake Village":
            return "Overlake"
        case "Spring District":
            return "Spring Dist"
        case "Pioneer Square":
            return "Pioneer Sq"
        case "South Bellevue":
            return "S Bellevue"
        case "Mercer Island":
            return "Mercer Is"
        case "Rainier Beach":
            return "Rainier Bch"
        default:
            return compact
        }
    }

    /// Effective transit method for a station tab on the Multi-Station Meridian widget (`.line1`, `.line2`, or `.allRail` for shared corridor stations).
    nonisolated static func effectiveMethod(for station: TransitStationPair) -> TransitMethod {
        if station.isOnLine1 && station.isOnLine2 {
            return .allRail
        }
        if station.isOnLine2 {
            return .line2
        }
        return .line1
    }

    // MARK: - Shared Single-Station & Multi-Station Timeline Synchronization

    /// Shared fresh-cache TTL (seconds) used by both `TransitWidget` and `MultiStationTransitWidget` so a network
    /// refresh or tab tap by either widget lets its peer adopt the identical snapshot without re-fetching.
    nonisolated static let sharedFreshCacheTTL: TimeInterval = 75

    /// Threshold (seconds) beyond `fetchedAt` after which a pre-scheduled WidgetKit timeline slice treats static
    /// `tripStatus` stage fields (`numberOfStopsAway`, `nextStopID`) as historical and counts down purely from `effectiveArrivalDate`.
    nonisolated static let liveTelemetrySnapshotWindowSeconds: TimeInterval = 35

    /// Resolves the canonical platform `stopID` list currently tracked by the single-station `TransitWidget`.
    nonisolated static func singleWidgetSelectedStopIDs(
        in defaults: UserDefaults = SharedStore.defaults
    ) -> [String] {
        let stopID = defaults.string(forKey: SharedStore.selectedStopIDKey) ?? ""
        let stationID = defaults.string(forKey: SharedStore.selectedStationIDKey) ?? ""
        let northboundStopID = defaults.string(forKey: SharedStore.selectedNorthboundStopIDKey) ?? ""
        let southboundStopID = defaults.string(forKey: SharedStore.selectedSouthboundStopIDKey) ?? ""

        if !northboundStopID.isEmpty || !southboundStopID.isEmpty {
            return [northboundStopID, southboundStopID].filter { !$0.isEmpty }
        }

        if let pair = TransitStation.stationPair(id: stationID) ?? TransitStation.stationPair(containing: stopID) {
            return [pair.northboundStop.stopID, pair.southboundStop.stopID].filter { !$0.isEmpty }
        }

        return stopID.isEmpty ? [] : [stopID]
    }

    /// Returns `true` when `station` is the same station currently displayed by the single-station `TransitWidget`.
    nonisolated static func matchesSingleWidgetStation(
        _ station: TransitStationPair,
        in defaults: UserDefaults = SharedStore.defaults
    ) -> Bool {
        let singleKey = SharedStore.stationCacheStopKey(for: singleWidgetSelectedStopIDs(in: defaults))
        guard !singleKey.isEmpty else { return false }
        let stationStops = [station.northboundStop.stopID, station.southboundStop.stopID].filter { !$0.isEmpty }
        return SharedStore.stationCacheStopKey(for: stationStops) == singleKey
    }

    /// Generates timeline slice timestamps starting immediately at `startDate`, followed by exact wall-clock
    /// `:00` and `:30` boundaries across `refreshInterval` so independent widgets always tick in lockstep.
    nonisolated static func alignedTimelineDates(
        from startDate: Date = .now,
        refreshInterval: TimeInterval,
        stepSeconds: TimeInterval = 30
    ) -> [Date] {
        let safeStep = max(15, stepSeconds)
        let endEpoch = startDate.timeIntervalSince1970 + max(safeStep, refreshInterval)
        var dates: [Date] = [startDate]

        // Snap the next slice to the next wall-clock `:00` / `:30` boundary at least 5s after `startDate`.
        let firstAlignedEpoch = ceil((startDate.timeIntervalSince1970 + 5.0) / safeStep) * safeStep
        var cursor = firstAlignedEpoch
        while cursor < endEpoch {
            dates.append(Date(timeIntervalSince1970: cursor))
            cursor += safeStep
        }
        return dates
    }

    /// Filters, prunes departed trains, deduplicates, and picks the top `perDirectionLimit` upcoming trains per
    /// direction for a specific WidgetKit timeline slice timestamp `sliceDate`.
    static func visibleArrivalsForSlice(
        from rawArrivals: [Arrival],
        method: TransitMethod,
        sliceDate: Date,
        fetchedAt: Date,
        perDirectionLimit: Int = 3
    ) -> [Arrival] {
        let useLiveTelemetryRules = sliceDate.timeIntervalSince(fetchedAt) <= liveTelemetrySnapshotWindowSeconds
        let sliceMs = Int64(sliceDate.timeIntervalSince1970 * 1_000)

        var seenKeys: Set<String> = []
        let activeSorted = rawArrivals
            .filter { method.matches(routeShortName: $0.routeLabel) }
            .filter { arrival in
                if useLiveTelemetryRules {
                    return arrival.shouldDisplayOnArrivalBoard(at: sliceDate)
                }
                // On pre-baked future timeline slices (+30s..+5m), `tripStatus` hasn't been re-polled,
                // so prune strictly once the train's platform departure / minimum 15s boarding window has passed.
                let departureCutoffMs = max(arrival.effectiveDepartureTimeMs, arrival.effectiveArrivalTimeMs + 15_000)
                return sliceMs <= departureCutoffMs
            }
            .sorted { $0.effectiveArrivalTimeMs < $1.effectiveArrivalTimeMs }
            .filter { arrival in
                let key: String
                if let tripID = arrival.tripID, !tripID.isEmpty {
                    key = "\(arrival.routeLabel)|\(tripID)|\(arrival.scheduledArrivalTimeMs)"
                } else {
                    key = "\(arrival.routeLabel)|\(arrival.tripHeadsign)|\(arrival.effectiveArrivalTimeMs)"
                }
                return seenKeys.insert(key).inserted
            }

        let primary = activeSorted.filter { $0.routeDirection == .primary }.prefix(perDirectionLimit)
        let secondary = activeSorted.filter { $0.routeDirection == .secondary }.prefix(perDirectionLimit)
        let unknown = activeSorted.filter { $0.routeDirection == .unknown }.prefix(perDirectionLimit)

        return (Array(primary) + Array(secondary) + Array(unknown))
            .sorted { $0.effectiveArrivalDate < $1.effectiveArrivalDate }
    }

    /// Computes countdown minutes for a widget timeline slice, avoiding stale frozen `numberOfStopsAway` stage
    /// floors once `entryDate` advances past the initial live-telemetry snapshot window.
    static func minutesUntilArrivalInWidget(
        _ arrival: Arrival,
        at entryDate: Date,
        fetchedAt: Date
    ) -> Int {
        if entryDate.timeIntervalSince(fetchedAt) <= liveTelemetrySnapshotWindowSeconds {
            return arrival.minutesUntilArrival(now: entryDate)
        }
        let remaining = arrival.effectiveArrivalDate.timeIntervalSince(entryDate)
        if remaining <= 15 {
            return 0
        }
        return max(1, Int((remaining / 60.0).rounded()))
    }
}

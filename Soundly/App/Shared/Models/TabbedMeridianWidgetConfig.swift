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
}

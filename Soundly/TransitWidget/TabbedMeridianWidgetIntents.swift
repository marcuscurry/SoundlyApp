import AppIntents
import Foundation
import WidgetKit

struct WidgetStationEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Link Station"
    static var defaultQuery = WidgetStationEntityQuery()

    let id: String
    let title: String
    let subtitle: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "\(title)",
            subtitle: "\(subtitle)"
        )
    }

    static let noneEntity = WidgetStationEntity(
        id: TabbedMeridianWidgetConfig.noneStationID,
        title: "None",
        subtitle: "Leave this tab slot unused"
    )

    static func entity(for pair: TransitStationPair) -> WidgetStationEntity {
        let lineSummary: String
        if pair.isOnLine1 && pair.isOnLine2 {
            lineSummary = "1 & 2 Line"
        } else if pair.isOnLine2 {
            lineSummary = "2 Line"
        } else {
            lineSummary = "1 Line"
        }
        return WidgetStationEntity(
            id: pair.id,
            title: pair.name,
            subtitle: "\(lineSummary) · \(pair.platformLayout.displayTitle)"
        )
    }
}

struct WidgetStationEntityQuery: EntityStringQuery {
    func entities(for identifiers: [WidgetStationEntity.ID]) async throws -> [WidgetStationEntity] {
        identifiers.compactMap { rawID in
            if rawID == TabbedMeridianWidgetConfig.noneStationID {
                return .noneEntity
            }
            guard let pair = TransitStation.stationPair(id: rawID) else {
                return nil
            }
            return WidgetStationEntity.entity(for: pair)
        }
    }

    func entities(matching string: String) async throws -> [WidgetStationEntity] {
        let query = string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let ordered = orderedStations()
        guard !query.isEmpty else {
            return [.noneEntity] + ordered.map(WidgetStationEntity.entity(for:))
        }

        var results: [WidgetStationEntity] = []
        if "none".contains(query) {
            results.append(.noneEntity)
        }

        for pair in ordered {
            let compact = TransitActivityAttributes.compactStationTitle(pair.name).lowercased()
            let matchesName = pair.name.lowercased().contains(query) || compact.contains(query)
            let matchesLine1 = (query.contains("1 line") || query == "1") && pair.isOnLine1
            let matchesLine2 = (query.contains("2 line") || query == "2") && pair.isOnLine2
            if matchesName || matchesLine1 || matchesLine2 {
                results.append(WidgetStationEntity.entity(for: pair))
            }
        }
        return results
    }

    func suggestedEntities() async throws -> [WidgetStationEntity] {
        [.noneEntity] + orderedStations().map(WidgetStationEntity.entity(for:))
    }

    /// Surfaces the user's active, recent, and saved-route stations first, followed by all Link stations.
    private func orderedStations() -> [TransitStationPair] {
        let prioritized = TabbedMeridianWidgetConfig.defaultTabs()
        var seen = Set(prioritized.map(\.id))
        var all = prioritized
        for pair in TransitStation.allStationPairs where seen.insert(pair.id).inserted {
            all.append(pair)
        }
        return all
    }
}

struct TabbedMeridianConfigurationIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Choose Stations"
    static var description = IntentDescription("Pick up to 3 Link stations to switch between on your Home Screen.")

    @Parameter(title: "Tab 1")
    var station1: WidgetStationEntity?

    @Parameter(title: "Tab 2")
    var station2: WidgetStationEntity?

    @Parameter(title: "Tab 3")
    var station3: WidgetStationEntity?

    init() {}

    var configuredStationIDs: [String?] {
        [station1?.id, station2?.id, station3?.id]
    }
}

struct SelectTabbedMeridianStationIntent: AppIntent {
    static var title: LocalizedStringResource = "Switch Station Tab"
    static var description = IntentDescription("Switches the active station tab in the Multi-Station Meridian widget.")
    static var isDiscoverable: Bool = false
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Station ID")
    var stationID: String

    @Parameter(title: "Configuration Signature")
    var configurationSignature: String

    init() {}

    init(stationID: String, configurationSignature: String) {
        self.stationID = stationID
        self.configurationSignature = configurationSignature
    }

    func perform() async throws -> some IntentResult {
        let defaults = SharedStore.defaults
        let previousActiveID = TabbedMeridianWidgetConfig.effectiveActiveStationID(
            for: configurationSignature,
            in: defaults
        )
        TabbedMeridianWidgetConfig.setActiveStation(
            stationID: stationID,
            configurationSignature: configurationSignature,
            in: defaults
        )
        if previousActiveID != stationID {
            TabbedMeridianWidgetConfig.markInteractiveTabSwitch(
                stationID: stationID,
                configurationSignature: configurationSignature,
                in: defaults
            )
        }
        return .result()
    }
}

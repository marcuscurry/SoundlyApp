//
//  StationPickerView.swift
//  Soundly
//
//  Created by Marcus Curry on 3/18/26.
//

import SwiftUI
#if canImport(WidgetKit)
import WidgetKit
#endif

struct StationPickerView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(UserProfileSyncService.self) private var profileSync
    private var tipStore = OnboardingTipStore.shared
    @AppStorage(SharedStore.selectedStopIDKey, store: SharedStore.defaults) private var selectedStopID = ""
    @AppStorage(SharedStore.selectedStopNameKey, store: SharedStore.defaults) private var selectedStopName = ""
    @AppStorage(SharedStore.selectedStationIDKey, store: SharedStore.defaults) private var selectedStationID = ""
    @AppStorage(SharedStore.selectedNorthboundStopIDKey, store: SharedStore.defaults) private var selectedNorthboundStopID = ""
    @AppStorage(SharedStore.selectedSouthboundStopIDKey, store: SharedStore.defaults) private var selectedSouthboundStopID = ""
    @AppStorage(SharedStore.selectedTransitMethodKey, store: SharedStore.defaults) private var selectedTransitMethodRawValue = TransitMethod.line1.rawValue

    @State private var stationListMethod: TransitMethod = .allRail
    @State private var searchText = ""

    private var trimmedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredStations: [TransitStationPair] {
        let stations = TransitStation.stationPairs(for: stationListMethod)
        guard !trimmedSearchText.isEmpty else {
            return stations
        }
        return stations.filter { $0.name.localizedCaseInsensitiveContains(trimmedSearchText) }
    }

    private var recentStations: [TransitStationPair] {
        guard trimmedSearchText.isEmpty else {
            return []
        }
        return SharedStore.recentStationIDs().compactMap { TransitStation.stationPair(id: $0) }
    }

    private var linePickerItems: [SlidingLiquidGlassPicker<TransitMethod>.Item] {
        [
            .init(title: "All", value: .allRail),
            .init(
                title: TransitMethod.line1.rawValue,
                value: .line1,
                tint: Color(red: 0.18, green: 0.62, blue: 0.16).opacity(0.28)
            ),
            .init(
                title: TransitMethod.line2.rawValue,
                value: .line2,
                tint: Color(red: 0.0, green: 0.56, blue: 0.84).opacity(0.28)
            ),
        ]
    }

    private var filterTintColor: Color {
        switch stationListMethod {
        case .line1:
            return Color(red: 0.18, green: 0.58, blue: 0.16)
        case .line2:
            return Color(red: 0.0, green: 0.52, blue: 0.78)
        case .allRail:
            return Color.accentColor
        }
    }

    private var filterBadgeTitle: String {
        stationListMethod == .allRail ? "All Stations" : stationListMethod.rawValue
    }

    private var searchPrompt: String {
        stationListMethod == .allRail
            ? "Search all Link stations"
            : "Search \(stationListMethod.rawValue) stations"
    }

    private func stationSubtitle(for station: TransitStationPair) -> String {
        if stationListMethod != .allRail {
            return "\(stationListMethod.primaryDirectionTitle) · \(stationListMethod.secondaryDirectionTitle)"
        }
        if station.isOnLine1 && station.isOnLine2 {
            return "\(TransitMethod.allRail.primaryDirectionTitle) · \(TransitMethod.allRail.secondaryDirectionTitle)"
        }
        if station.isOnLine2 {
            return "\(TransitMethod.line2.primaryDirectionTitle) · \(TransitMethod.line2.secondaryDirectionTitle)"
        }
        return "\(TransitMethod.line1.primaryDirectionTitle) · \(TransitMethod.line1.secondaryDirectionTitle)"
    }

    private func stationAccentColor(for station: TransitStationPair) -> Color {
        if station.isOnLine1 && station.isOnLine2 {
            return filterTintColor
        }
        return station.isOnLine2
            ? Color(red: 0.0, green: 0.52, blue: 0.78)
            : Color(red: 0.18, green: 0.58, blue: 0.16)
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                SlidingLiquidGlassPicker(
                    items: linePickerItems,
                    selection: $stationListMethod
                )

                if tipStore.shouldShowStationPickerTip && trimmedSearchText.isEmpty {
                    SoundlyGuideBubble(
                        title: "Recent Stops & Shared Corridor",
                        message: "Your recent stations appear first for 1-tap switching. On shared Lynnwood–Intl District stops, Soundly loads both 1 Line and 2 Line trains so you can filter instantly on Home.",
                        systemImage: "arrow.triangle.branch",
                        pointerEdge: .top,
                        pointerAlignment: .center,
                        onDismiss: {
                            tipStore.dismiss(.stationPickerRecentAndSharedCorridor)
                        }
                    )
                }

                if !recentStations.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Recent")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .textCase(.uppercase)
                            .padding(.horizontal, 4)

                        VStack(spacing: 0) {
                            ForEach(Array(recentStations.enumerated()), id: \.element.id) { index, station in
                                let selected = isSelected(station)
                                let accentColor = stationAccentColor(for: station)
                                Button {
                                    saveSelection(
                                        station,
                                        method: TransitMethod.resolvedHomeMethod(
                                            for: station,
                                            pickerFilter: stationListMethod
                                        )
                                    )
                                } label: {
                                    HStack(spacing: 14) {
                                        ZStack {
                                            Circle()
                                                .fill((selected ? accentColor : Color.secondary).opacity(0.14))
                                                .frame(width: 32, height: 32)
                                            Image(systemName: "clock.arrow.circlepath")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(selected ? accentColor : .secondary)
                                        }

                                        HStack(spacing: 6) {
                                            Text(station.name)
                                                .font(.body.weight(selected ? .semibold : .medium))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)

                                            lineBadge(for: station, accentColor: accentColor, alwaysShowSingleLine: true)
                                        }

                                        Spacer(minLength: 8)

                                        if selected {
                                            Image(systemName: "checkmark.circle.fill")
                                                .font(.title3)
                                                .foregroundStyle(accentColor)
                                        }
                                    }
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 12)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if index < recentStations.count - 1 {
                                    Divider().padding(.leading, 62)
                                }
                            }
                        }
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    }
                }

                HStack(spacing: 8) {
                    Text(filterBadgeTitle)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(filterTintColor, in: Capsule())

                    Text("\(filteredStations.count) \(filteredStations.count == 1 ? "station" : "stations")")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)

                    Spacer()
                }
                .padding(.horizontal, 4)

                if filteredStations.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "magnifyingglass")
                            .font(.title2)
                            .foregroundStyle(.secondary)
                        Text("No matching stations")
                            .font(.headline)
                        Text("Try searching for another Link stop.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 36)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(filteredStations.enumerated()), id: \.element.id) { index, station in
                            let selected = isSelected(station)
                            let accentColor = stationAccentColor(for: station)
                            Button {
                                saveSelection(
                                    station,
                                    method: TransitMethod.resolvedHomeMethod(
                                        for: station,
                                        pickerFilter: stationListMethod
                                    )
                                )
                            } label: {
                                HStack(spacing: 14) {
                                    ZStack {
                                        Circle()
                                            .fill((selected ? accentColor : Color.secondary).opacity(0.14))
                                            .frame(width: 32, height: 32)
                                        Image(systemName: "tram.fill")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(selected ? accentColor : .secondary)
                                    }

                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(station.name)
                                                .font(.body.weight(selected ? .semibold : .medium))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)

                                            lineBadge(
                                                for: station,
                                                accentColor: accentColor,
                                                alwaysShowSingleLine: stationListMethod == .allRail
                                            )
                                        }

                                        Text(stationSubtitle(for: station))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }

                                    Spacer(minLength: 8)

                                    if selected {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.title3)
                                            .foregroundStyle(accentColor)
                                    }
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if index < filteredStations.count - 1 {
                                Divider().padding(.leading, 62)
                            }
                        }
                    }
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Locations")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: searchPrompt)
        .onSubmit(of: .search) {
            guard !trimmedSearchText.isEmpty else { return }
            AppAnalytics.logStopSearch(
                queryLength: trimmedSearchText.count,
                resultCount: filteredStations.count,
                method: stationListMethod
            )
        }
    }

    @ViewBuilder
    private func lineBadge(
        for station: TransitStationPair,
        accentColor: Color,
        alwaysShowSingleLine: Bool
    ) -> some View {
        if station.isOnLine1 && station.isOnLine2 {
            SharedLinesBadge()
        } else if alwaysShowSingleLine {
            Text(station.isOnLine2 ? "2 Line" : "1 Line")
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .foregroundStyle(accentColor)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2)
                .background(accentColor.opacity(0.14), in: Capsule())
        }
    }

    private func saveSelection(_ station: TransitStationPair, method: TransitMethod) {
        HapticFeedback.playNotification(type: .success)
        selectedStationID = station.id
        selectedStopID = station.southboundStop.stopID
        selectedStopName = station.name
        selectedNorthboundStopID = station.northboundStop.stopID
        selectedSouthboundStopID = station.southboundStop.stopID
        selectedTransitMethodRawValue = method.rawValue
        SharedStore.recordRecentStationID(station.id)
        profileSync.noteLocalPreferenceMutation()
        AppAnalytics.logStationSelected(
            stationID: station.id,
            stationName: station.name,
            method: method,
            source: "picker"
        )
        AppAnalytics.logWidgetConfigured(stationName: station.name, method: method)
        reloadTransitWidget()
        dismiss()
    }

    private func isSelected(_ station: TransitStationPair) -> Bool {
        selectedStationID == station.id
            || TransitStation.stationPair(containing: selectedStopID)?.id == station.id
    }

    private func reloadTransitWidget() {
        SharedStore.reloadAllTransitWidgets()
    }
}

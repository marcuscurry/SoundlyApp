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

    @State private var stationListMethod: TransitMethod = .line1
    @State private var searchText = ""

    private var filteredStations: [TransitStationPair] {
        let stations = TransitStation.stationPairs(for: stationListMethod)
        if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return stations
        }
        return stations.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
    }

    private var recentStations: [TransitStationPair] {
        guard searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }
        return SharedStore.recentStationIDs().compactMap { TransitStation.stationPair(id: $0) }
    }

    var body: some View {
        List {
            Section("Line") {
                Picker("Line", selection: $stationListMethod) {
                    ForEach(TransitMethod.stationPickerMethods) { method in
                        Text(method.rawValue).tag(method)
                    }
                }
                .pickerStyle(.segmented)
            }

            if tipStore.shouldShowStationPickerTip && searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Section {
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
                    .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 4, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }

            if !recentStations.isEmpty {
                Section("Recent") {
                    ForEach(recentStations) { station in
                        Button {
                            let resolvedMethod = preferredMethod(for: station)
                            saveSelection(station, method: resolvedMethod)
                        } label: {
                            HStack {
                                Label(station.name, systemImage: "clock.arrow.circlepath")
                                Spacer()
                                if selectedStationID == station.id {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.tint)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Section(stationListMethod.stationListTitle) {
                ForEach(filteredStations) { station in
                    Button {
                        saveSelection(station, method: stationListMethod)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(station.name)
                                Text("\(stationListMethod.primaryDirectionTitle) / \(stationListMethod.secondaryDirectionTitle)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            if isSelected(station) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.tint)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .scrollIndicators(.hidden)
        .navigationTitle("Locations")
        .toolbar(.visible, for: .navigationBar)
        .searchable(text: $searchText, prompt: "Search stations")
        .onSubmit(of: .search) {
            let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            AppAnalytics.logStopSearch(
                queryLength: trimmed.count,
                resultCount: filteredStations.count,
                method: stationListMethod
            )
        }
        .onAppear {
            if let storedMethod = TransitMethod(rawValue: selectedTransitMethodRawValue),
               TransitMethod.stationPickerMethods.contains(storedMethod) {
                stationListMethod = storedMethod
            }
        }
    }

    private func preferredMethod(for station: TransitStationPair) -> TransitMethod {
        if station.isOnLine2 && !station.isOnLine1 {
            return .line2
        }
        if station.isOnLine1 && !station.isOnLine2 {
            return .line1
        }
        return stationListMethod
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
        let selectedMethod = TransitMethod(rawValue: selectedTransitMethodRawValue)
        return (selectedStationID == station.id || TransitStation.stationPair(containing: selectedStopID)?.id == station.id)
            && selectedMethod == stationListMethod
    }

    private func reloadTransitWidget() {
        SharedStore.reloadAllTransitWidgets()
    }
}

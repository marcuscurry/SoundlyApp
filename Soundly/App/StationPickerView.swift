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
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @AppStorage(SharedStore.selectedStopIDKey, store: SharedStore.defaults) private var selectedStopID = ""
    @AppStorage(SharedStore.selectedStopNameKey, store: SharedStore.defaults) private var selectedStopName = ""
    @AppStorage(SharedStore.selectedStationIDKey, store: SharedStore.defaults) private var selectedStationID = ""
    @AppStorage(SharedStore.selectedNorthboundStopIDKey, store: SharedStore.defaults) private var selectedNorthboundStopID = ""
    @AppStorage(SharedStore.selectedSouthboundStopIDKey, store: SharedStore.defaults) private var selectedSouthboundStopID = ""
    @AppStorage(SharedStore.selectedTransitMethodKey, store: SharedStore.defaults) private var selectedTransitMethodRawValue = TransitMethod.line1.rawValue

    @State private var customStopID = ""
    @State private var customStopName = ""
    @State private var stationListMethod: TransitMethod = .line1
    @State private var searchText = ""

    private var filteredStations: [TransitStationPair] {
        let stations = TransitStation.stationPairs(for: stationListMethod)
        if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return stations
        }
        return stations.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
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

            Section {
                if subscriptionManager.isPro {
                    stopIDField

                    TextField("Display name", text: $customStopName)

                    Button("Use Manual Stop") {
                        let trimmedStopID = customStopID.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmedStopID.isEmpty else { return }

                        let trimmedName = customStopName.trimmingCharacters(in: .whitespacesAndNewlines)
                        saveSelection(
                            stopID: trimmedStopID,
                            displayName: trimmedName.isEmpty ? "Custom Stop \(trimmedStopID)" : trimmedName,
                            method: stationListMethod
                        )
                    }
                    .disabled(customStopID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else {
                    Button {
                        HapticFeedback.playImpact(style: .light)
                        subscriptionManager.presentPaywall(trigger: .manualStopID)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "lock.fill")
                                .foregroundStyle(.tint)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Unlock Manual Stop IDs")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text("Track any custom OneBusAway stop ID with Soundly Pro.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            ProFeatureBadge()
                        }
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                }
            } header: {
                HStack(spacing: 6) {
                    Text("Advanced Stop ID")
                    if !subscriptionManager.isPro {
                        ProFeatureBadge()
                    }
                }
            }
        }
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

    private func saveSelection(stopID: String, displayName: String, method: TransitMethod) {
        HapticFeedback.playNotification(type: .success)
        selectedStopID = stopID
        selectedStopName = displayName
        selectedStationID = ""
        selectedNorthboundStopID = ""
        selectedSouthboundStopID = ""
        selectedTransitMethodRawValue = method.rawValue
        AppAnalytics.logStationSelected(
            stationID: stopID,
            stationName: displayName,
            method: method,
            source: "manual_stop"
        )
        AppAnalytics.logWidgetConfigured(stationName: displayName, method: method)
        reloadTransitWidget()
        dismiss()
    }

    private func saveSelection(_ station: TransitStationPair, method: TransitMethod) {
        HapticFeedback.playNotification(type: .success)
        selectedStationID = station.id
        selectedStopID = station.southboundStop.stopID
        selectedStopName = station.name
        selectedNorthboundStopID = station.northboundStop.stopID
        selectedSouthboundStopID = station.southboundStop.stopID
        selectedTransitMethodRawValue = method.rawValue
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
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadTimelines(ofKind: "TransitWidget")
        #endif
    }

    private var stopIDField: some View {
        #if os(iOS)
        return AnyView(
            TextField("Stop ID", text: $customStopID)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        )
        #else
        return AnyView(TextField("Stop ID", text: $customStopID))
        #endif
    }
}

import SwiftUI
import UIKit

// SettingsTabView contains preferences and read-only app info.
// It is intentionally much smaller than Home/Saved Routes because it does not fetch data.
struct SettingsTabView: View {
    // Binding lets this Picker update the same stored value used by Home and ContentView.
    @Binding var selectedTransitMethodRawValue: String

    // These values summarize the current station selection for display only.
    let selectedArrivalStopIDs: [String]
    let selectedStationPair: TransitStationPair?
    let selectedStationDisplayName: String
    let selectedStopID: String

    @State private var isRunningDiagnostics = false
    @State private var diagnosticResult: String?
    @State private var diagnosticSuccess = false

    @AppStorage(SharedStore.appThemeKey, store: SharedStore.defaults) private var appThemeRawValue = AppTheme.system.rawValue
    @AppStorage(SharedStore.hapticsEnabledKey, store: SharedStore.defaults) private var hapticsEnabled = true
    @AppStorage(SharedStore.distanceUnitKey, store: SharedStore.defaults) private var distanceUnit = "miles"
    @AppStorage(SharedStore.autoRefreshIntervalKey, store: SharedStore.defaults) private var autoRefreshInterval = 0
    @AppStorage(SharedStore.liveActivityDismissDelayKey, store: SharedStore.defaults) private var liveActivityDismissDelay = 120

    private func runDiagnostics() {
        isRunningDiagnostics = true
        diagnosticResult = "Testing connection..."
        
        Task {
            let api = TransitAPI()
            let testStop = selectedArrivalStopIDs.first ?? "40_990003"
            let method = TransitMethod(rawValue: selectedTransitMethodRawValue) ?? .line1
            do {
                _ = try await api.fetchArrivals(stopID: testStop, method: method)
                diagnosticSuccess = true
                diagnosticResult = "Success (API Connected)"
            } catch {
                diagnosticSuccess = false
                diagnosticResult = "Failed: \(error.localizedDescription)"
            }
            isRunningDiagnostics = false
        }
    }

    var body: some View {
        NavigationStack {
            // Form gives settings screens native iOS grouping, spacing, and row styling.
            Form {
                Section {
                    // Picker writes a raw string value because AppStorage stores simple types.
                    Picker("Transit Method", selection: $selectedTransitMethodRawValue) {
                        ForEach(TransitMethod.productionMethods) { method in
                            // `.tag` is the value assigned to selectedTransitMethodRawValue.
                            Text(method.rawValue).tag(method.rawValue)
                        }
                    }
                    .pickerStyle(.inline)
                } header: {
                    Text("Default Transit View")
                        .font(.title3.bold())
                        .foregroundStyle(.primary)
                        .textCase(nil)
                        .padding(.vertical, 6)
                }
                .listRowBackground(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(.thinMaterial)
                )
                .listRowSeparator(.hidden)

                Section {
                    Picker("Appearance", selection: $appThemeRawValue) {
                        ForEach(AppTheme.allCases) { theme in
                            Text(theme.rawValue).tag(theme.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                .listRowBackground(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(.thinMaterial)
                )
                .listRowSeparator(.hidden)
            
            // MARK: - Distance Unit
            Section {
                Picker("Distance Unit", selection: $distanceUnit) {
                    Text("Miles").tag("miles")
                    Text("Kilometers").tag("kilometers")
                }
                .pickerStyle(.menu)
            } header: {
                Label("Distance Unit", systemImage: "globe")
                    .font(.title3.bold())
                    .foregroundStyle(.primary)
                    .textCase(nil)
                    .padding(.vertical, 6)
            }
            .listRowBackground(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(.thinMaterial)
            )
            .listRowSeparator(.hidden)
            // MARK: - Haptics
            Section {
                Toggle(isOn: $hapticsEnabled) {
                    Text("Enable Haptic Feedback")
                }
            } header: {
                Label("Haptic Feedback", systemImage: "bell")
                    .font(.title3.bold())
                    .foregroundStyle(.primary)
                    .textCase(nil)
                    .padding(.vertical, 6)
            }
            .listRowBackground(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(.thinMaterial)
            )
            .listRowSeparator(.hidden)
            // MARK: - Auto Refresh Interval
            Section {
                Picker("Auto‑Refresh", selection: $autoRefreshInterval) {
                    Text("Off").tag(0)
                    Text("5 s").tag(5)
                    Text("10 s").tag(10)
                    Text("30 s").tag(30)
                    Text("60 s").tag(60)
                }
                .pickerStyle(.menu)
            } header: {
                Label("Live Arrivals Refresh Interval", systemImage: "clock")
                    .font(.title3.bold())
                    .foregroundStyle(.primary)
                    .textCase(nil)
                    .padding(.vertical, 6)
            }
            .listRowBackground(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(.thinMaterial)
            )
            .listRowSeparator(.hidden)
            // MARK: - Live Activity Dismiss Delay
            Section {
                Picker("Live Activity Dismiss", selection: $liveActivityDismissDelay) {
                    Text("Immediate").tag(0)
                    Text("1 min").tag(60)
                    Text("2 min").tag(120)
                    Text("5 min").tag(300)
                    Text("10 min").tag(600)
                }
                .pickerStyle(.menu)
            } header: {
                Label("Live Activity Auto‑Dismiss", systemImage: "timer")
                    .font(.title3.bold())
                    .foregroundStyle(.primary)
                    .textCase(nil)
                    .padding(.vertical, 6)
            }
            .listRowBackground(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(.thinMaterial)
            )
            .listRowSeparator(.hidden)
            // MARK: - Reset & Deep Link
            Section {
                Button("Reset All Settings") {
                    resetAllSettings()
                }
                .foregroundStyle(.red)
                
                Button("Open System Settings") {
                    openAppSettings()
                }
            } header: {
                Label("Utilities", systemImage: "gearshape")
                    .font(.title3.bold())
                    .foregroundStyle(.primary)
                    .textCase(nil)
                    .padding(.vertical, 6)
            }
            .listRowBackground(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(.thinMaterial)
            )
            .listRowSeparator(.hidden)

                Section {
                    DisclosureGroup {
                        if selectedArrivalStopIDs.isEmpty {
                            Text("No stop selected yet.")
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 4)
                        } else {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(selectedStationDisplayName)
                                    .font(.headline)
                                if selectedStationPair == nil {
                                    Text("Stop ID: \(selectedStopID)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    } label: {
                        Label("Selected Stop", systemImage: "mappin.and.ellipse")
                            .font(.title3.bold())
                            .foregroundStyle(.primary)
                            .textCase(nil)
                            .padding(.vertical, 6)
                    }
                }
                .listRowBackground(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(.thinMaterial)
                )
                .listRowSeparator(.hidden)

                Section {
                    Button(action: runDiagnostics) {
                        HStack {
                            Text("Test Transit Connection")
                                .font(.headline)
                            Spacer()
                            if isRunningDiagnostics {
                                ProgressView()
                            } else if let diagnosticResult {
                                Text(diagnosticResult)
                                    .font(.subheadline.bold())
                                    .foregroundStyle(diagnosticSuccess ? .green : .red)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    .disabled(isRunningDiagnostics)
                } header: {
                    Text("System Diagnostics")
                        .font(.title3.bold())
                        .foregroundStyle(.primary)
                        .textCase(nil)
                        .padding(.vertical, 6)
                }
                .listRowBackground(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(.thinMaterial)
                )
                .listRowSeparator(.hidden)

                Section {
                    Text(ReleaseInfo.privacySummary)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 6)
                } header: {
                    Text("About Soundly")
                        .font(.title3.bold())
                        .foregroundStyle(.primary)
                        .textCase(nil)
                        .padding(.vertical, 6)
                }
                .listRowBackground(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(.thinMaterial)
                )
                .listRowSeparator(.hidden)
            }
            .navigationTitle("Settings")
            .scrollContentBackground(.hidden)
            .background(Color.clear)
        }
    }

    // MARK: - Utility Functions
    private func resetAllSettings() {
        let defaults = SharedStore.defaults
        defaults.removeObject(forKey: SharedStore.appThemeKey)
        defaults.removeObject(forKey: SharedStore.hapticsEnabledKey)
        defaults.removeObject(forKey: SharedStore.distanceUnitKey)
        defaults.removeObject(forKey: SharedStore.autoRefreshIntervalKey)
        defaults.removeObject(forKey: SharedStore.liveActivityDismissDelayKey)
        defaults.removeObject(forKey: SharedStore.selectedTransitMethodKey)
        defaults.removeObject(forKey: SharedStore.selectedStopIDKey)
        defaults.removeObject(forKey: SharedStore.selectedStopNameKey)
        defaults.removeObject(forKey: SharedStore.selectedStationIDKey)
        defaults.removeObject(forKey: SharedStore.selectedNorthboundStopIDKey)
        defaults.removeObject(forKey: SharedStore.selectedSouthboundStopIDKey)
    }

    private func openAppSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        #if canImport(UIKit)
        UIApplication.shared.open(url)
        #endif
    }
}

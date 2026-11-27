import SwiftUI
import UIKit

struct SettingsTabView: View {
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @Binding var selectedTransitMethodRawValue: String

    let selectedArrivalStopIDs: [String]
    let selectedStationPair: TransitStationPair?
    let selectedStationDisplayName: String
    let selectedStopID: String

    @State private var isRunningDiagnostics = false
    @State private var diagnosticResult: String?
    @State private var diagnosticSuccess = false
    @State private var isShowingResetConfirmation = false

    @AppStorage(SharedStore.appThemeKey, store: SharedStore.defaults) private var appThemeRawValue = AppTheme.system.rawValue
    @AppStorage(SharedStore.hapticsEnabledKey, store: SharedStore.defaults) private var hapticsEnabled = true
    @AppStorage(SharedStore.distanceUnitKey, store: SharedStore.defaults) private var distanceUnit = "miles"
    @AppStorage(SharedStore.autoRefreshIntervalKey, store: SharedStore.defaults) private var autoRefreshInterval = 30
    @AppStorage(SharedStore.liveActivityDismissDelayKey, store: SharedStore.defaults) private var liveActivityDismissDelay = 120

    private var appearanceSelectionBinding: Binding<String> {
        Binding(
            get: {
                ProAccessRules.effectiveAppTheme(appThemeRawValue, isPro: subscriptionManager.isPro).rawValue
            },
            set: { newValue in
                if subscriptionManager.isPro || newValue == AppTheme.system.rawValue {
                    appThemeRawValue = newValue
                } else {
                    subscriptionManager.presentPaywall(trigger: .appearance)
                }
            }
        )
    }

    private var refreshSelectionBinding: Binding<Int> {
        Binding(
            get: {
                ProAccessRules.effectiveAutoRefreshInterval(autoRefreshInterval, isPro: subscriptionManager.isPro)
            },
            set: { newValue in
                if ProAccessRules.isRefreshIntervalAllowed(newValue, isPro: subscriptionManager.isPro) {
                    autoRefreshInterval = newValue
                } else {
                    HapticFeedback.playImpact(style: .light)
                    subscriptionManager.presentPaywall(trigger: .turboRefresh)
                }
            }
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                soundlyProBannerCard

                #if DEBUG
                debugDeveloperSection
                #endif

                appearanceAndLineHeroCard

                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader("Live Arrivals & Tracking")

                    VStack(spacing: 0) {
                        settingsMenuRow(
                            title: "Refresh Interval",
                            systemImage: "clock.arrow.circlepath",
                            tint: .blue
                        ) {
                            Picker("Auto-Refresh", selection: refreshSelectionBinding) {
                                Text("Off").tag(0)
                                Text(subscriptionManager.isPro ? "5s" : "5s (Pro)").tag(5)
                                Text(subscriptionManager.isPro ? "10s" : "10s (Pro)").tag(10)
                                Text("30s").tag(30)
                                Text("60s").tag(60)
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                        }

                        Divider().padding(.leading, 54)

                        if subscriptionManager.isPro {
                            settingsMenuRow(
                                title: "Live Activity Dismiss",
                                systemImage: "timer",
                                tint: .indigo
                            ) {
                                Picker("Live Activity Dismiss", selection: $liveActivityDismissDelay) {
                                    Text("Immediate").tag(0)
                                    Text("1 min").tag(60)
                                    Text("2 min").tag(120)
                                    Text("5 min").tag(300)
                                    Text("10 min").tag(600)
                                }
                                .labelsHidden()
                                .pickerStyle(.menu)
                            }
                        } else {
                            Button {
                                HapticFeedback.playImpact(style: .light)
                                subscriptionManager.presentPaywall(trigger: .liveActivity)
                            } label: {
                                HStack(spacing: 14) {
                                    iconBadge(systemImage: "timer", tint: .indigo)
                                    Text("Live Activity Dismiss")
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    ProFeatureBadge()
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }

                        Divider().padding(.leading, 54)

                        settingsMenuRow(
                            title: "Distance Unit",
                            systemImage: "location.north.line",
                            tint: .teal
                        ) {
                            Picker("Distance Unit", selection: $distanceUnit) {
                                Text("Miles").tag("miles")
                                Text("Kilometers").tag("kilometers")
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                        }

                        Divider().padding(.leading, 54)

                        HStack(spacing: 14) {
                            iconBadge(systemImage: "bell.badge.fill", tint: .orange)
                            Text("Haptic Feedback")
                                .font(.body.weight(.medium))
                            Spacer()
                            Toggle("", isOn: $hapticsEnabled)
                                .labelsHidden()
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                    }
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                }

                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader("Station & Diagnostics")

                    VStack(spacing: 0) {
                        NavigationLink {
                            StationPickerView()
                        } label: {
                            HStack(spacing: 14) {
                                iconBadge(systemImage: "mappin.and.ellipse", tint: .green)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Selected Station")
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Text(selectedArrivalStopIDs.isEmpty ? "None selected" : selectedStationDisplayName)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                        }
                        .buttonStyle(.plain)

                        Divider().padding(.leading, 54)

                        Button(action: runDiagnostics) {
                            HStack(spacing: 14) {
                                iconBadge(systemImage: "waveform.path.ecg", tint: .accentColor)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Test Transit Proxy")
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(.primary)
                                    if let diagnosticResult {
                                        Text(diagnosticResult)
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(diagnosticSuccess ? .green : .orange)
                                    } else {
                                        Text("Verify live OneBusAway connection")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if isRunningDiagnostics {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Text("Run")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tint)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .liquidGlassCapsule(tint: .accentColor.opacity(0.25), interactive: true)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                        }
                        .buttonStyle(.plain)
                        .disabled(isRunningDiagnostics)
                    }
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                }

                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader("System")

                    VStack(spacing: 0) {
                        Button(action: openAppSettings) {
                            HStack(spacing: 14) {
                                iconBadge(systemImage: "arrow.up.forward.app", tint: .secondary)
                                Text("Open iOS App Settings")
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "arrow.up.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                        }
                        .buttonStyle(.plain)

                        Divider().padding(.leading, 54)

                        Button {
                            isShowingResetConfirmation = true
                        } label: {
                            HStack(spacing: 14) {
                                iconBadge(systemImage: "arrow.counterclockwise", tint: .red)
                                Text("Reset Preferences")
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.red)
                                Spacer()
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                        }
                        .buttonStyle(.plain)
                    }
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(ReleaseInfo.versionName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(ReleaseInfo.privacySummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 6)
                .padding(.top, 4)
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .confirmationDialog(
            "Reset transit and display preferences to defaults?",
            isPresented: $isShowingResetConfirmation,
            titleVisibility: .visible
        ) {
            Button("Reset Preferences", role: .destructive) {
                resetPreferences()
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var soundlyProBannerCard: some View {
        Button {
            HapticFeedback.playImpact(style: .light)
            subscriptionManager.presentPaywall(trigger: .settingsBanner)
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(Color.accentColor.opacity(0.18))
                        .frame(width: 44, height: 44)
                    Image(systemName: subscriptionManager.isPro ? "checkmark.seal.fill" : "sparkles")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.tint)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(subscriptionManager.isPro ? subscriptionManager.activePlan.displayName : "Soundly Pro")
                            .font(.headline)
                            .foregroundStyle(.primary)
                        if !subscriptionManager.isPro {
                            ProFeatureBadge()
                        }
                    }

                    Text(
                        subscriptionManager.isPro
                            ? "Widgets, Live Activities, unlimited routes & Turbo Refresh unlocked."
                            : "Unlock Home Screen widgets, Dynamic Island & unlimited routes."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                }

                Spacer(minLength: 8)

                Text(subscriptionManager.isPro ? "Manage" : "Upgrade")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(subscriptionManager.isPro ? Color.accentColor : Color.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .liquidGlassCapsule(
                        tint: subscriptionManager.isPro ? Color.accentColor.opacity(0.22) : Color.accentColor,
                        interactive: false
                    )
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                LinearGradient(
                    colors: [
                        Color(.secondarySystemBackground),
                        Color.accentColor.opacity(0.16),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: RoundedRectangle(cornerRadius: 24, style: .continuous)
            )
        }
        .buttonStyle(.plain)
    }

    private var appearanceAndLineHeroCard: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 10) {
                Label("Default Line Filter", systemImage: "tram.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)

                SlidingLiquidGlassPicker(
                    items: TransitMethod.productionMethods.map { method in
                        SlidingLiquidGlassPicker<String>.Item(
                            title: method == .allRail ? "All" : method.rawValue,
                            value: method.rawValue
                        )
                    },
                    selection: $selectedTransitMethodRawValue,
                    height: 36
                )
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Label("Appearance", systemImage: "circle.lefthalf.filled")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    if !subscriptionManager.isPro {
                        ProFeatureBadge()
                    }
                    Spacer()
                }

                SlidingLiquidGlassPicker(
                    items: AppTheme.allCases.map { theme in
                        SlidingLiquidGlassPicker<String>.Item(
                            title: theme.rawValue,
                            value: theme.rawValue
                        )
                    },
                    selection: appearanceSelectionBinding,
                    height: 36
                )
            }
        }
        .padding(20)
        .background(
            LinearGradient(
                colors: [
                    Color(.secondarySystemBackground),
                    Color.accentColor.opacity(0.14),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 28, style: .continuous)
        )
    }

    #if DEBUG
    private var debugDeveloperSection: some View {
        @Bindable var bindableSub = subscriptionManager
        let directProToggle = Binding<Bool>(
            get: { subscriptionManager.isPro },
            set: { wantPro in
                HapticFeedback.playImpact(style: .light)
                subscriptionManager.debugOverride = wantPro ? .forcePro : .forceFree
            }
        )

        return VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Xcode Debug Mode")

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    iconBadge(systemImage: "hammer.fill", tint: .purple)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Simulate Pro Tier")
                            .font(.body.weight(.medium))
                        Text("Active: \(subscriptionManager.isPro ? "Soundly Pro" : "Free Tier") (\(subscriptionManager.debugOverride.title))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: directProToggle)
                        .labelsHidden()
                }

                Picker("Entitlement Source", selection: $bindableSub.debugOverride) {
                    ForEach(DebugProOverride.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                Divider()

                HStack(spacing: 14) {
                    iconBadge(systemImage: "capsule.lefthalf.filled", tint: .orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Header Quick-Toggle Pill")
                            .font(.subheadline.weight(.medium))
                        Text("Show 1-tap DBG: FREE / PRO button on Home & Routes")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: $bindableSub.showDebugTierPill)
                        .labelsHidden()
                }
            }
            .padding(16)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }
    #endif

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
    }

    private func iconBadge(systemImage: String, tint: Color) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(tint.opacity(0.14))
                .frame(width: 30, height: 30)
            Image(systemName: systemImage)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(tint)
        }
    }

    private func settingsMenuRow<Trailing: View>(
        title: String,
        systemImage: String,
        tint: Color,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 14) {
            iconBadge(systemImage: systemImage, tint: tint)
            Text(title)
                .font(.body.weight(.medium))
            Spacer()
            trailing()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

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
                diagnosticResult = "Connected"
            } catch {
                diagnosticSuccess = false
                diagnosticResult = "Failed: \(error.localizedDescription)"
            }
            isRunningDiagnostics = false
        }
    }

    private func resetPreferences() {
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
        UIApplication.shared.open(url)
    }
}

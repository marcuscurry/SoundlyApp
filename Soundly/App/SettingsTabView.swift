import CoreLocation
import StoreKit
import SwiftUI
import UIKit
@preconcurrency import UserNotifications
#if canImport(WidgetKit)
import WidgetKit
#endif

// MARK: - Permission Status Models

enum NotificationPermissionStatus: Equatable {
    case notDetermined
    case enabled
    case provisional
    case denied

    static func from(_ status: UNAuthorizationStatus) -> NotificationPermissionStatus {
        switch status {
        case .authorized, .ephemeral:
            return .enabled
        case .provisional:
            return .provisional
        case .denied:
            return .denied
        case .notDetermined:
            return .notDetermined
        @unknown default:
            return .notDetermined
        }
    }

    var subtitleText: String {
        switch self {
        case .enabled:
            return "Audible banners enabled for watched trains"
        case .provisional:
            return "Delivering quietly · Tap to enable audible banners"
        case .denied:
            return "Turned off in iOS Settings · Tap to enable"
        case .notDetermined:
            return "Allow alerts before watched trains depart"
        }
    }

    var shortSummaryLabel: String {
        switch self {
        case .enabled:
            return "Alerts On"
        case .provisional:
            return "Quiet Alerts"
        case .denied:
            return "Alerts Off in iOS"
        case .notDetermined:
            return "Alerts Not Set"
        }
    }

    var compactBadgeLabel: String {
        switch self {
        case .enabled:
            return "On"
        case .provisional:
            return "Quiet"
        case .denied:
            return "Off"
        case .notDetermined:
            return "Allow"
        }
    }

    var badgeTint: Color {
        switch self {
        case .enabled:
            return .green
        case .provisional, .notDetermined:
            return .accentColor
        case .denied:
            return .orange
        }
    }
}

enum LocationPermissionStatus: Equatable {
    case notDetermined
    case enabled
    case denied

    static func from(_ status: CLAuthorizationStatus) -> LocationPermissionStatus {
        switch status {
        case .authorizedAlways, .authorizedWhenInUse:
            return .enabled
        case .denied, .restricted:
            return .denied
        case .notDetermined:
            return .notDetermined
        @unknown default:
            return .notDetermined
        }
    }

    var subtitleText: String {
        switch self {
        case .enabled:
            return "Used strictly on device for nearest station & optional Ride Stats"
        case .denied:
            return "Turned off in iOS Settings · Tap to enable"
        case .notDetermined:
            return "Share location on Home, Stats, or iOS Settings"
        }
    }
}

// MARK: - Option A: Commuter Pass + Visual Pickers Settings Screen

struct SettingsTabView: View {
    @Environment(AuthManager.self) private var authManager
    @Environment(UserProfileSyncService.self) private var profileSync
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    private var tipStore = OnboardingTipStore.shared

    @State private var notificationPermissionStatus: NotificationPermissionStatus = .notDetermined
    @State private var isShowingManageSubscriptions = false

    @AppStorage(SharedStore.appThemeKey, store: SharedStore.defaults) private var appThemeRawValue = AppTheme.system.rawValue
    @AppStorage(SharedStore.appIconKey, store: SharedStore.defaults) private var appIconRawValue = AppIconOption.defaultOption.rawValue
    @AppStorage(SharedStore.widgetTrainStyleKey, store: SharedStore.defaults) private var widgetTrainStyleRawValue = WidgetTrainStyle.defaultStyle.rawValue
    @AppStorage(SharedStore.distanceUnitKey, store: SharedStore.defaults) private var distanceUnit = "miles"
    @AppStorage(SharedStore.departureAlertLeadMinutesKey, store: SharedStore.defaults) private var departureAlertLeadMinutes = SharedStore.defaultDepartureLeadMinutes

    private var effectiveAppTheme: AppTheme {
        ProAccessRules.effectiveAppTheme(appThemeRawValue, isPro: subscriptionManager.isPro)
    }

    private var selectedAppIcon: AppIconOption {
        AppIconOption(rawValue: appIconRawValue) ?? .defaultOption
    }

    private var selectedTrainStyle: WidgetTrainStyle {
        WidgetTrainStyle(rawValue: widgetTrainStyleRawValue) ?? .defaultStyle
    }

    private var customizationSubtitle: String {
        let unitLabel = distanceUnit == "kilometers" ? "km" : "Miles"
        return "\(effectiveAppTheme.rawValue) · \(selectedAppIcon.pickerTitle) Icon · \(unitLabel)"
    }

    private var riderTitleText: String {
        if let user = authManager.currentUser {
            if !user.displayName.isEmpty {
                return user.displayName
            }
            if !user.email.isEmpty {
                return user.email
            }
            return "Soundly Rider"
        }
        if authManager.isGuest {
            return "Guest Rider"
        }
        return "Account"
    }

    private var riderSubtitleText: String {
        guard let user = authManager.currentUser else {
            return "Sign in to sync across devices"
        }
        if case .error = profileSync.syncState {
            return "Sync issue · Tap to view account"
        }
        if !user.displayName.isEmpty && !user.email.isEmpty {
            return user.email
        }
        return "Manage profile, stats & security"
    }

    private var hasSyncError: Bool {
        guard authManager.currentUser != nil else { return false }
        if case .error = profileSync.syncState {
            return true
        }
        return false
    }

    private var alertsRowSubtitle: String {
        if notificationPermissionStatus == .denied {
            return "Notifications off in iOS Settings"
        }
        let effectiveLead = SharedStore.allowedDepartureLeadMinutes.contains(departureAlertLeadMinutes)
            ? departureAlertLeadMinutes
            : SharedStore.defaultDepartureLeadMinutes
        return "\(effectiveLead)m departure alert · \(notificationPermissionStatus.shortSummaryLabel)"
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                commuterPassHeroCard

                if ProAccessRules.isPaywallEnabled {
                    if let statusMessage = subscriptionManager.statusMessage {
                        settingsFeedbackBanner(message: statusMessage, systemImage: "checkmark.circle.fill", tint: .green)
                    } else if let errorMessage = subscriptionManager.errorMessage {
                        settingsFeedbackBanner(message: errorMessage, systemImage: "exclamationmark.triangle.fill", tint: .orange)
                    }
                }

                customizationNavigationCard

                if tipStore.shouldShowWidgetSetupTip(isPro: subscriptionManager.isPro) {
                    SoundlyGuideBubble(
                        title: "Pin Widget to Your Home Screen",
                        message: "Touch & hold your iPhone Home Screen wallpaper → tap Edit → Add Widget → Soundly for live dual-track Link radar.",
                        systemImage: "square.grid.2x2.fill",
                        tint: Color(red: 0.14, green: 0.62, blue: 0.42),
                        badgeText: ProAccessRules.isPaywallEnabled ? "PRO" : nil,
                        pointerEdge: .top,
                        pointerAlignment: .center,
                        onDismiss: {
                            tipStore.dismiss(.proWidgetHomeScreenSetup)
                        }
                    )
                }

                alertsNavigationCard

                commuteAlertsNavigationCard

                feedbackNavigationCard

                quickStartGuideCard

                aboutAndLegalCard

                #if DEBUG
                developerToolsCard
                #endif
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .manageSubscriptionsSheet(isPresented: $isShowingManageSubscriptions)
        .task {
            syncSelectedAppIconFromSystem()
            await refreshNotificationPermissionStatus()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                syncSelectedAppIconFromSystem()
                Task {
                    await refreshNotificationPermissionStatus()
                }
            }
        }
    }

    // MARK: - 1. Unified Commuter Pass Hero Card

    private var commuterPassHeroCard: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(.secondarySystemBackground),
                            Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.16),
                            Color(red: 0.18, green: 0.61, blue: 0.22).opacity(colorScheme == .dark ? 0.14 : 0.10),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            HStack(spacing: 28) {
                SettingsRailTrackMotif()
                SettingsRailTrackMotif()
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
            .opacity(colorScheme == .dark ? 0.08 : 0.26)
            .allowsHitTesting(false)

            VStack(alignment: .leading, spacing: 14) {
                NavigationLink {
                    AccountView()
                } label: {
                    HStack(spacing: 12) {
                        ProfileAvatarView(size: 44)
                            .overlay(
                                Circle()
                                    .strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 1.5)
                            )

                        VStack(alignment: .leading, spacing: 3) {
                            Text(riderTitleText)
                                .font(.headline.weight(.bold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)

                            HStack(spacing: 5) {
                                if hasSyncError {
                                    Circle()
                                        .fill(Color.orange)
                                        .frame(width: 7, height: 7)
                                }

                                Text(riderSubtitleText)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(hasSyncError ? Color.orange : Color.secondary)
                                    .lineLimit(1)

                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Spacer(minLength: 8)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                // Embedded Frosted Membership Pass Bar
                if ProAccessRules.isPaywallEnabled {
                Button {
                    HapticFeedback.playImpact(style: .light)
                    subscriptionManager.presentPaywall(trigger: .settingsBanner)
                } label: {
                    HStack(spacing: 12) {
                        ZStack {
                            Circle()
                                .fill(Color.accentColor.opacity(0.18))
                                .frame(width: 34, height: 34)
                            Image(systemName: subscriptionManager.isPro ? "checkmark.seal.fill" : "sparkles")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.tint)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(subscriptionManager.isPro ? subscriptionManager.activePlanDisplayName : "Soundly Pro")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)

                                if !subscriptionManager.isPro {
                                    ProFeatureBadge()
                                }
                            }

                            Text(
                                subscriptionManager.isPublicBetaProGrantActive
                                    ? "All Pro features unlocked free during beta"
                                    : subscriptionManager.isPro
                                        ? "Widgets, Turbo Refresh & up to 10 routes active"
                                        : "Widgets, more routes & 5s Turbo Refresh"
                            )
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        }

                        Spacer(minLength: 6)

                        Text(
                            subscriptionManager.isPublicBetaProGrantActive
                                ? "Beta"
                                : subscriptionManager.isPro ? "Manage" : "Upgrade"
                        )
                            .font(.caption.weight(.bold))
                            .foregroundStyle(subscriptionManager.isPro ? Color.accentColor : Color.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .liquidGlassCapsule(
                                tint: subscriptionManager.isPro ? Color.accentColor.opacity(0.22) : Color.accentColor,
                                interactive: false
                            )
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(.ultraThinMaterial)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(
                                Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08),
                                lineWidth: 1
                            )
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .buttonStyle(.plain)
                }
            }
            .padding(18)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.accentColor.opacity(colorScheme == .dark ? 0.36 : 0.28),
                            Color.white.opacity(colorScheme == .dark ? 0.10 : 0.45),
                            Color.accentColor.opacity(0.14),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        )
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.20 : 0.05), radius: 12, y: 4)
    }

    // MARK: - 2. Customization Navigation Card

    private var customizationNavigationCard: some View {
        NavigationLink {
            CustomizationSettingsView()
        } label: {
            HStack(spacing: 12) {
                SettingsIconBadge(systemImage: "paintbrush.pointed.fill", tint: .accentColor)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Customization")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.primary)
                    Text(customizationSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Image(selectedAppIcon.previewAssetName)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 28, height: 28)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(
                                Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.10),
                                lineWidth: 0.75
                            )
                    )

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .SettingsGlassSurface(cornerRadius: 22)
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 3b. Commute Alerts Card

    private var commuteAlertsNavigationCard: some View {
        NavigationLink {
            CommuteAlertsView()
        } label: {
            HStack(spacing: 12) {
                SettingsIconBadge(systemImage: "clock.badge.exclamationmark.fill", tint: .accentColor)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Commute Alerts")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.primary)
                    Text("Delay and “leave now” alerts for your usual train")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .SettingsGlassSurface(cornerRadius: 22)
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 3. Full-Width Alerts & Permissions Card

    private var alertsNavigationCard: some View {
        NavigationLink {
            NotificationsAndTrackingSettingsView()
        } label: {
            HStack(spacing: 12) {
                SettingsIconBadge(
                    systemImage: notificationPermissionStatus == .denied ? "bell.slash.fill" : "bell.badge.fill",
                    tint: notificationPermissionStatus == .denied ? .orange : .accentColor
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text("Alerts & Permissions")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.primary)
                    Text(alertsRowSubtitle)
                        .font(.caption)
                        .foregroundStyle(notificationPermissionStatus == .denied ? .orange : .secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Text(notificationPermissionStatus.compactBadgeLabel)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(notificationPermissionStatus.badgeTint)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(notificationPermissionStatus.badgeTint.opacity(0.15), in: Capsule())

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .SettingsGlassSurface(cornerRadius: 22)
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 4. Feedback & Bug Report Card

    private var feedbackNavigationCard: some View {
        Button {
            HapticFeedback.playImpact(style: .light)
            FeedbackService.shared.presentFeedbackSheet(
                category: .bug,
                entryPoint: .settingsCard
            )
        } label: {
            HStack(spacing: 12) {
                SettingsIconBadge(systemImage: "bubble.left.and.exclamationmark.bubble.right.fill", tint: .indigo)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Feedback & Bug Report")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        if let badge = AppDistributionEnvironment.current.displayBadge {
                            Text(badge)
                                .font(.system(size: 10, weight: .heavy))
                                .foregroundStyle(.indigo)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.indigo.opacity(0.16), in: Capsule())
                        }
                    }

                    Text("Report wrong ETAs, bugs, or feature ideas")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .SettingsGlassSurface(cornerRadius: 22)
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - 4b. Quick-Start Guide Replay Card

    private var quickStartGuideCard: some View {
        Button {
            HapticFeedback.playNotification(type: .success)
            tipStore.resetAllGuides(includeProWelcomeSheet: false, jumpToHomeTour: true)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                SettingsIconBadge(systemImage: "sparkles.rectangle.stack.fill", tint: .teal)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Quick-Start Guide")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text("Bring back the step-by-step tour on Home")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Image(systemName: "arrow.counterclockwise")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.tint)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .SettingsGlassSurface(cornerRadius: 22)
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Quick-Start Guide")
        .accessibilityHint("Resets and launches the step-by-step quick-start guide on the Home tab")
    }

    // MARK: - 5. Compact Bottom Row (About, Legal & Restore)

    private var aboutAndLegalCard: some View {
        NavigationLink {
            AboutAndLegalSettingsView()
        } label: {
            HStack(spacing: 12) {
                SettingsIconBadge(systemImage: "info.circle.fill", tint: .secondary)

                VStack(alignment: .leading, spacing: 2) {
                    Text("About & Legal")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(ProAccessRules.isPaywallEnabled ? "Purchases, Privacy, Terms & Support" : "Privacy, Terms & Support")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Text(ReleaseInfo.shortVersionLabel)
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .SettingsGlassSurface(cornerRadius: 22)
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    #if DEBUG
    private var developerToolsCard: some View {
        NavigationLink {
            DebugSettingsView()
        } label: {
            HStack(spacing: 12) {
                SettingsIconBadge(systemImage: "hammer.fill", tint: .purple)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Developer Tools")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("Active: \(subscriptionManager.isPro ? "Soundly Pro" : "Free Tier") (\(subscriptionManager.debugOverride.title))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .SettingsGlassSurface(cornerRadius: 22)
            .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
    }
    #endif

    private func settingsFeedbackBanner(message: String, systemImage: String, tint: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func refreshNotificationPermissionStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        notificationPermissionStatus = NotificationPermissionStatus.from(settings.authorizationStatus)
    }

    private func syncSelectedAppIconFromSystem() {
        guard UIApplication.shared.supportsAlternateIcons else { return }
        let systemOption = AppIconOption(alternateIconName: UIApplication.shared.alternateIconName)
        if appIconRawValue != systemOption.rawValue {
            appIconRawValue = systemOption.rawValue
        }
    }
}

// MARK: - Subpage 0: Customization (Appearance, App Icon, Widget & Units/Haptics)

struct CustomizationSettingsView: View {
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    private var tipStore = OnboardingTipStore.shared

    @State private var isUpdatingAppIcon = false
    @State private var appIconErrorMessage: String?

    @AppStorage(SharedStore.appThemeKey, store: SharedStore.defaults) private var appThemeRawValue = AppTheme.system.rawValue
    @AppStorage(SharedStore.appIconKey, store: SharedStore.defaults) private var appIconRawValue = AppIconOption.defaultOption.rawValue
    @AppStorage(SharedStore.widgetTrainStyleKey, store: SharedStore.defaults) private var widgetTrainStyleRawValue = WidgetTrainStyle.defaultStyle.rawValue
    @AppStorage(SharedStore.distanceUnitKey, store: SharedStore.defaults) private var distanceUnit = "miles"
    @AppStorage(SharedStore.hapticsEnabledKey, store: SharedStore.defaults) private var hapticsEnabled = true

    private var unitPickerItems: [SlidingLiquidGlassPicker<String>.Item] {
        [
            .init(title: "Miles", value: "miles"),
            .init(title: "Kilometers", value: "kilometers"),
        ]
    }

    private var appearanceSelectionBinding: Binding<String> {
        Binding(
            get: {
                ProAccessRules.effectiveAppTheme(appThemeRawValue, isPro: subscriptionManager.isPro).rawValue
            },
            set: { newValue in
                if subscriptionManager.isPro || newValue == AppTheme.system.rawValue {
                    appThemeRawValue = newValue
                } else {
                    HapticFeedback.playImpact(style: .light)
                    subscriptionManager.presentPaywall(trigger: .appearance)
                }
            }
        )
    }

    private var selectedAppIcon: AppIconOption {
        AppIconOption(rawValue: appIconRawValue) ?? .defaultOption
    }

    private var selectedTrainStyle: WidgetTrainStyle {
        WidgetTrainStyle(rawValue: widgetTrainStyleRawValue) ?? .defaultStyle
    }

    private var appearancePickerItems: [SlidingLiquidGlassPicker<String>.Item] {
        [
            .init(title: "System", value: AppTheme.system.rawValue),
            .init(title: "Light", value: AppTheme.light.rawValue),
            .init(title: "Dark", value: AppTheme.dark.rawValue),
        ]
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 20) {
                // 1. Appearance (Synced Preference)
                VStack(alignment: .leading, spacing: 10) {
                    SettingsSectionHeader(title: "Appearance")

                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 6) {
                            Label("Color Theme", systemImage: "circle.lefthalf.filled")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Spacer()
                            if !subscriptionManager.isPro {
                                ProFeatureBadge()
                            }
                        }

                        SlidingLiquidGlassPicker(
                            items: appearancePickerItems,
                            selection: appearanceSelectionBinding,
                            height: 38
                        )
                    }
                    .padding(16)
                    .SettingsGlassSurface(cornerRadius: 24)

                    Text("Choose System to match iOS automatically, or lock Soundly to Light or Dark mode across your signed-in devices.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                }

                // 2. Home Screen App Icon (Device Setting)
                VStack(alignment: .leading, spacing: 10) {
                    SettingsSectionHeader(title: "App Icon")

                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .firstTextBaseline) {
                            Label("Home Screen Icon", systemImage: "app.badge.sparkles")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Spacer()
                            Text(selectedAppIcon.displayName)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        HStack(spacing: 10) {
                            ForEach(AppIconOption.allCases) { option in
                                let isSelected = selectedAppIcon == option
                                Button {
                                    guard !isUpdatingAppIcon, appIconRawValue != option.rawValue else { return }
                                    HapticFeedback.playImpact(style: .light)
                                    withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
                                        appIconRawValue = option.rawValue
                                    }
                                    Task {
                                        await applyAppIcon(option)
                                    }
                                } label: {
                                    VStack(spacing: 8) {
                                        Image(option.previewAssetName)
                                            .resizable()
                                            .scaledToFill()
                                            .frame(width: 56, height: 56)
                                            .clipShape(RoundedRectangle(cornerRadius: 13.5, style: .continuous))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 13.5, style: .continuous)
                                                    .strokeBorder(
                                                        Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.10),
                                                        lineWidth: 0.75
                                                    )
                                            )
                                            .shadow(
                                                color: .black.opacity(colorScheme == .dark ? 0.28 : 0.10),
                                                radius: 4,
                                                y: 2
                                            )
                                            .padding(.top, 2)

                                        Text(option.pickerTitle)
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.8)
                                    }
                                    .padding(.vertical, 12)
                                    .padding(.horizontal, 8)
                                    .frame(maxWidth: .infinity)
                                    .background(
                                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                                            .fill(
                                                isSelected
                                                    ? Color.accentColor.opacity(colorScheme == .dark ? 0.18 : 0.12)
                                                    : Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.035)
                                            )
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                                            .strokeBorder(
                                                isSelected
                                                    ? Color.accentColor.opacity(0.85)
                                                    : Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08),
                                                lineWidth: isSelected ? 1.5 : 1
                                            )
                                    )
                                    .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("\(option.displayName) app icon")
                                .accessibilityAddTraits(isSelected ? .isSelected : [])
                            }
                        }

                        if let appIconErrorMessage {
                            Text(appIconErrorMessage)
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text(selectedAppIcon.subtitleText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .contentTransition(.opacity)
                        }
                    }
                    .padding(16)
                    .SettingsGlassSurface(cornerRadius: 24)
                }

                // 3. Home Screen Widget Train Silhouette (Device Setting)
                VStack(alignment: .leading, spacing: 10) {
                    SettingsSectionHeader(title: "Home Screen Widget")

                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .firstTextBaseline) {
                            Label("Train Silhouette", systemImage: "tram.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Spacer()
                            Text(selectedTrainStyle.displayName)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        HStack(spacing: 10) {
                            ForEach(WidgetTrainStyle.allCases) { style in
                                let isSelected = selectedTrainStyle == style
                                Button {
                                    guard widgetTrainStyleRawValue != style.rawValue else { return }
                                    HapticFeedback.playImpact(style: .light)
                                    withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
                                        widgetTrainStyleRawValue = style.rawValue
                                    }
                                } label: {
                                    VStack(spacing: 8) {
                                        TrainNosePreviewCanvas(style: style, isSelected: isSelected)
                                            .frame(height: 28)

                                        Text(style.pickerTitle)
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.8)
                                    }
                                    .padding(.vertical, 12)
                                    .padding(.horizontal, 8)
                                    .frame(maxWidth: .infinity)
                                    .background(
                                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                                            .fill(
                                                isSelected
                                                    ? Color.accentColor.opacity(colorScheme == .dark ? 0.18 : 0.12)
                                                    : Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.035)
                                            )
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                                            .strokeBorder(
                                                isSelected
                                                    ? Color.accentColor.opacity(0.85)
                                                    : Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08),
                                                lineWidth: isSelected ? 1.5 : 1
                                            )
                                    )
                                    .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("\(style.displayName) widget train style")
                                .accessibilityAddTraits(isSelected ? .isSelected : [])
                            }
                        }

                        Text(selectedTrainStyle.subtitleText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .contentTransition(.opacity)
                    }
                    .padding(16)
                    .SettingsGlassSurface(cornerRadius: 24)

                    if tipStore.shouldShowWidgetSetupTip(isPro: subscriptionManager.isPro) {
                        SoundlyGuideBubble(
                            title: "Pin Widget to Your Home Screen",
                            message: "Touch & hold your iPhone Home Screen wallpaper → tap Edit → Add Widget → Soundly for live dual-track Link radar.",
                            systemImage: "square.grid.2x2.fill",
                            tint: Color(red: 0.14, green: 0.62, blue: 0.42),
                            badgeText: ProAccessRules.isPaywallEnabled ? "PRO" : nil,
                            pointerEdge: .top,
                            pointerAlignment: .center,
                            onDismiss: {
                                tipStore.dismiss(.proWidgetHomeScreenSetup)
                            }
                        )
                    }
                }

                // 4. Units & Haptic Feedback
                VStack(alignment: .leading, spacing: 10) {
                    SettingsSectionHeader(title: "Units & Haptics")

                    VStack(spacing: 0) {
                        VStack(alignment: .leading, spacing: 12) {
                            Label("Distance Unit", systemImage: "location.north.line")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)

                            SlidingLiquidGlassPicker(
                                items: unitPickerItems,
                                selection: $distanceUnit,
                                height: 38
                            )
                        }
                        .padding(16)

                        Divider().padding(.leading, 16)

                        HStack(spacing: 14) {
                            SettingsIconBadge(systemImage: "waveform", tint: .orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Haptic Feedback")
                                    .font(.body.weight(.medium))
                                Text("Subtle tactile taps when switching lines and watching trains")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Toggle("", isOn: $hapticsEnabled)
                                .labelsHidden()
                        }
                        .padding(16)
                    }
                    .SettingsGlassSurface(cornerRadius: 24)
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Customization")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            syncSelectedAppIconFromSystem()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                syncSelectedAppIconFromSystem()
            }
        }
        .onChange(of: widgetTrainStyleRawValue) { _, _ in
            SharedStore.reloadAllTransitWidgets()
        }
    }

    private func syncSelectedAppIconFromSystem() {
        guard UIApplication.shared.supportsAlternateIcons else { return }
        let systemOption = AppIconOption(alternateIconName: UIApplication.shared.alternateIconName)
        if appIconRawValue != systemOption.rawValue {
            appIconRawValue = systemOption.rawValue
        }
    }

    private func applyAppIcon(_ option: AppIconOption) async {
        guard UIApplication.shared.supportsAlternateIcons else {
            withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
                appIconRawValue = AppIconOption.defaultOption.rawValue
            }
            appIconErrorMessage = "Alternate app icons aren't supported on this device."
            return
        }
        guard UIApplication.shared.alternateIconName != option.alternateIconName else {
            appIconErrorMessage = nil
            return
        }

        appIconErrorMessage = nil
        isUpdatingAppIcon = true
        defer { isUpdatingAppIcon = false }

        do {
            try await UIApplication.shared.setAlternateIconName(option.alternateIconName)
        } catch {
            withAnimation(.spring(response: 0.30, dampingFraction: 0.78)) {
                syncSelectedAppIconFromSystem()
            }
            appIconErrorMessage = "Couldn't switch app icon right now. Please try again."
        }
    }
}

// MARK: - Subpage 1: Alerts & Permissions

struct NotificationsAndTrackingSettingsView: View {
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @Environment(\.scenePhase) private var scenePhase

    @State private var notificationPermissionStatus: NotificationPermissionStatus = .notDetermined
    @State private var locationPermissionStatus: LocationPermissionStatus = .notDetermined
    @State private var areLiveActivitiesEnabled = true
    @StateObject private var locationPromptStore = UserLocationStore()

    @AppStorage(SharedStore.departureAlertLeadMinutesKey, store: SharedStore.defaults)
    private var departureAlertLeadMinutes = SharedStore.defaultDepartureLeadMinutes

    private var departureLeadSelectionBinding: Binding<Int> {
        Binding(
            get: {
                SharedStore.allowedDepartureLeadMinutes.contains(departureAlertLeadMinutes)
                    ? departureAlertLeadMinutes
                    : SharedStore.defaultDepartureLeadMinutes
            },
            set: { newValue in
                departureAlertLeadMinutes = newValue
                TripWatchStore.shared.refreshScheduledNotification()
            }
        )
    }

    private var leadPickerItems: [SlidingLiquidGlassPicker<Int>.Item] {
        [
            .init(title: "2m", value: 2),
            .init(title: "5m", value: 5),
            .init(title: "10m", value: 10),
            .init(title: "15m", value: 15),
        ]
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 20) {
                // 1. iOS System Permissions
                VStack(alignment: .leading, spacing: 10) {
                    SettingsSectionHeader(title: "System Permissions")

                    VStack(spacing: 0) {
                        notificationPermissionRow

                        Divider().padding(.leading, 60)

                        locationPermissionRow

                        if !areLiveActivitiesEnabled {
                            Divider().padding(.leading, 60)

                            Button(action: openAppSettings) {
                                HStack(spacing: 14) {
                                    SettingsIconBadge(systemImage: "exclamationmark.triangle.fill", tint: .orange)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Live Activities Disabled")
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(.primary)
                                        Text("Turn on Live Activities in iOS Settings for Lock Screen countdowns")
                                            .font(.caption)
                                            .foregroundStyle(.orange)
                                    }
                                    Spacer()
                                    Image(systemName: "arrow.up.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.orange)
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .SettingsGlassSurface(cornerRadius: 24)
                }

                // 2. Departure Watch Alerts (Sliding Liquid Glass Picker)
                VStack(alignment: .leading, spacing: 10) {
                    SettingsSectionHeader(title: "Departure Watch Alerts")

                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Label("Notify Before Train", systemImage: "bell.and.waves.left.and.right.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Spacer()
                            Text("\(departureLeadSelectionBinding.wrappedValue)m lead")
                                .font(.caption.weight(.bold))
                                .monospacedDigit()
                                .foregroundStyle(.tint)
                        }

                        SlidingLiquidGlassPicker(
                            items: leadPickerItems,
                            selection: departureLeadSelectionBinding,
                            height: 38
                        )
                    }
                    .padding(16)
                    .SettingsGlassSurface(cornerRadius: 24)

                    Text("When watching a train on Home or Saved Routes, Soundly sends an audible \"Leave Soon\" alert this many minutes before departure (or 1 minute prior if the train is already closer).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Alerts & Permissions")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await refreshPermissions()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                Task {
                    await refreshPermissions()
                }
            }
        }
        .onChange(of: locationPromptStore.authorizationStatus) { _, newStatus in
            locationPermissionStatus = LocationPermissionStatus.from(newStatus)
        }
    }

    private var notificationPermissionRow: some View {
        Button(action: handleNotificationPermissionTap) {
            HStack(spacing: 14) {
                SettingsIconBadge(
                    systemImage: notificationPermissionStatus == .denied ? "bell.slash.fill" : "bell.badge.fill",
                    tint: notificationPermissionStatus.badgeTint
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text("iOS Notifications")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                    Text(notificationPermissionStatus.subtitleText)
                        .font(.caption)
                        .foregroundStyle(notificationPermissionStatus == .denied ? .orange : .secondary)
                }

                Spacer(minLength: 8)

                notificationStatusTrailingBadge
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var locationPermissionRow: some View {
        Button(action: handleLocationPermissionTap) {
            HStack(spacing: 14) {
                SettingsIconBadge(
                    systemImage: locationPermissionStatus == .denied ? "location.slash.fill" : "location.fill",
                    tint: locationPermissionTint
                )

                VStack(alignment: .leading, spacing: 2) {
                    Text("Location Access")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                    Text(locationPermissionStatus.subtitleText)
                        .font(.caption)
                        .foregroundStyle(locationPermissionStatus == .denied ? .orange : .secondary)
                }

                Spacer(minLength: 8)

                locationStatusTrailingBadge
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var locationPermissionTint: Color {
        switch locationPermissionStatus {
        case .enabled:
            return .green
        case .notDetermined:
            return .accentColor
        case .denied:
            return .orange
        }
    }

    @ViewBuilder
    private var notificationStatusTrailingBadge: some View {
        switch notificationPermissionStatus {
        case .enabled:
            SettingsStatusPill(title: "Enabled", icon: "checkmark.circle.fill", tint: .green)
        case .provisional:
            SettingsStatusPill(title: "Quiet", icon: "arrow.up.right", tint: .accentColor)
        case .notDetermined:
            Text("Allow")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .liquidGlassCapsule(tint: .accentColor, interactive: true)
        case .denied:
            SettingsStatusPill(title: "Off", icon: "arrow.up.right", tint: .orange)
        }
    }

    @ViewBuilder
    private var locationStatusTrailingBadge: some View {
        switch locationPermissionStatus {
        case .enabled:
            SettingsStatusPill(title: "Enabled", icon: "checkmark.circle.fill", tint: .green)
        case .notDetermined:
            Text("Allow")
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .liquidGlassCapsule(tint: .accentColor, interactive: true)
        case .denied:
            SettingsStatusPill(title: "Off", icon: "arrow.up.right", tint: .orange)
        }
    }

    private func refreshPermissions() async {
        let notifSettings = await UNUserNotificationCenter.current().notificationSettings()
        notificationPermissionStatus = NotificationPermissionStatus.from(notifSettings.authorizationStatus)
        locationPermissionStatus = LocationPermissionStatus.from(CLLocationManager().authorizationStatus)
        areLiveActivitiesEnabled = LiveActivityManager.shared.isLiveActivitiesEnabled
    }

    private func handleNotificationPermissionTap() {
        HapticFeedback.playImpact(style: .light)
        switch notificationPermissionStatus {
        case .notDetermined:
            Task {
                _ = try? await UNUserNotificationCenter.current().requestAuthorization(
                    options: [.alert, .sound, .badge]
                )
                await refreshPermissions()
            }
        case .enabled, .provisional, .denied:
            openNotificationSettings()
        }
    }

    private func handleLocationPermissionTap() {
        HapticFeedback.playImpact(style: .light)
        switch locationPermissionStatus {
        case .notDetermined:
            locationPromptStore.requestAuthorizationIfNeeded()
        case .enabled, .denied:
            openAppSettings()
        }
    }

    private func openNotificationSettings() {
        let urlString = UIApplication.openNotificationSettingsURLString
        guard let url = URL(string: urlString) ?? URL(string: UIApplication.openSettingsURLString) else {
            return
        }
        UIApplication.shared.open(url)
    }

    private func openAppSettings() {
        HapticFeedback.playImpact(style: .light)
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

// MARK: - Subpage 2: About, Legal & Restore

struct AboutAndLegalSettingsView: View {
    @Environment(SubscriptionManager.self) private var subscriptionManager
    private var tipStore = OnboardingTipStore.shared

    @State private var isShowingManageSubscriptions = false
    @State private var didReplayTutorials = false
    @State private var didPresentWhatsNew = false

    private var hasActiveAutoRenewingPlan: Bool {
        subscriptionManager.storeKitPlan.isAutoRenewingSubscription || subscriptionManager.hasActiveAutoRenewingSubscription
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 22) {
                if ProAccessRules.isPaywallEnabled {
                if let statusMessage = subscriptionManager.statusMessage {
                    aboutFeedbackBanner(message: statusMessage, systemImage: "checkmark.circle.fill", tint: .green)
                } else if let errorMessage = subscriptionManager.errorMessage {
                    aboutFeedbackBanner(message: errorMessage, systemImage: "exclamationmark.triangle.fill", tint: .orange)
                }

                // 1. Billing, Restore & Offer Codes
                VStack(alignment: .leading, spacing: 10) {
                    SettingsSectionHeader(title: "Purchases & Billing")

                    VStack(spacing: 0) {
                        if hasActiveAutoRenewingPlan {
                            Button {
                                HapticFeedback.playImpact(style: .light)
                                isShowingManageSubscriptions = true
                            } label: {
                                HStack(spacing: 14) {
                                    SettingsIconBadge(systemImage: "creditcard.fill", tint: .green)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Manage Subscription")
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(.primary)
                                        Text(subscriptionManager.activePlan.displayName)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "arrow.up.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 13)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Divider().padding(.leading, 60)
                        }

                        Button {
                            HapticFeedback.playImpact(style: .light)
                            Task {
                                await subscriptionManager.restorePurchases()
                            }
                        } label: {
                            HStack(spacing: 14) {
                                SettingsIconBadge(systemImage: "arrow.clockwise.circle.fill", tint: .green)
                                Text("Restore Purchases")
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.primary)
                                Spacer()
                                if subscriptionManager.isPurchasing {
                                    ProgressView()
                                        .controlSize(.small)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(subscriptionManager.isPurchasing)

                        Divider().padding(.leading, 60)

                        Button {
                            HapticFeedback.playImpact(style: .light)
                            subscriptionManager.requestOfferCodeRedemption()
                        } label: {
                            HStack(spacing: 14) {
                                SettingsIconBadge(systemImage: "ticket.fill", tint: .indigo)
                                Text("Redeem Offer Code")
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "arrow.up.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .SettingsGlassSurface(cornerRadius: 24)
                }
                }

                // 2. Legal & Support
                VStack(alignment: .leading, spacing: 10) {
                    SettingsSectionHeader(title: "Legal & Support")

                    VStack(spacing: 0) {
                        externalLinkRow(
                            title: "Privacy Policy",
                            systemImage: "hand.raised.fill",
                            tint: .blue,
                            destination: ReleaseInfo.privacyPolicyURL
                        )

                        Divider().padding(.leading, 60)

                        externalLinkRow(
                            title: "Terms of Use (EULA)",
                            systemImage: "doc.text.fill",
                            tint: .teal,
                            destination: ReleaseInfo.termsOfUseURL
                        )

                        Divider().padding(.leading, 60)

                        Button {
                            HapticFeedback.playImpact(style: .light)
                            FeedbackService.shared.presentFeedbackSheet(
                                category: .bug,
                                entryPoint: .settingsCard
                            )
                        } label: {
                            HStack(spacing: 14) {
                                SettingsIconBadge(systemImage: "ladybug.fill", tint: .indigo)
                                Text("Send Feedback & Bug Report")
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Divider().padding(.leading, 60)

                        HStack(spacing: 14) {
                            SettingsIconBadge(systemImage: "iphone.radiowaves.left.and.right", tint: .purple)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Shake & Screenshot Bug Prompt")
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text("Show quick report banner on shake or screenshot")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Toggle(
                                "",
                                isOn: Binding(
                                    get: { FeedbackService.shared.isShakeAndScreenshotPromptEnabled },
                                    set: { FeedbackService.shared.isShakeAndScreenshotPromptEnabled = $0 }
                                )
                            )
                            .labelsHidden()
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)

                        Divider().padding(.leading, 60)

                        externalLinkRow(
                            title: "Contact Support",
                            systemImage: "envelope.fill",
                            tint: .accentColor,
                            destination: ReleaseInfo.supportEmailURL
                        )
                    }
                    .SettingsGlassSurface(cornerRadius: 24)
                }

                // 3. Transit Data Attribution
                VStack(alignment: .leading, spacing: 8) {
                    SettingsSectionHeader(title: "Transit Data & Privacy")

                    Text(ReleaseInfo.dataAttributionSummary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .SettingsGlassSurface(cornerRadius: 24)
                }

                // 4. App Tutorials
                VStack(alignment: .leading, spacing: 10) {
                    SettingsSectionHeader(title: "App Guides")

                    VStack(spacing: 0) {
                        Button {
                            HapticFeedback.playNotification(type: .success)
                            tipStore.resetAllGuides(includeProWelcomeSheet: false, jumpToHomeTour: true)
                            withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                                didReplayTutorials = true
                            }
                        } label: {
                            HStack(spacing: 14) {
                                SettingsIconBadge(systemImage: "sparkles.rectangle.stack.fill", tint: .accentColor)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Replay Quick-Start Guide")
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text(
                                        didReplayTutorials
                                            ? "Quick-start guide started on Home"
                                            : "Walk through stations, arrivals, saved routes, the rail map, and feedback"
                                    )
                                    .font(.caption)
                                    .foregroundStyle(didReplayTutorials ? Color.green : Color.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer()
                                if didReplayTutorials {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.green)
                                } else {
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Divider().padding(.leading, 60)

                        Button {
                            HapticFeedback.playImpact(style: .light)
                            tipStore.presentWhatsNewCard(jumpToHome: true)
                            withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                                didPresentWhatsNew = true
                            }
                        } label: {
                            HStack(spacing: 14) {
                                SettingsIconBadge(systemImage: "sparkles", tint: .teal)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("What's New in \(ReleaseInfo.shortVersionLabel)")
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text(
                                        didPresentWhatsNew
                                            ? "Opened What's New card on Home"
                                            : "Explore Plan Ahead, Commute Alerts, and Ride Stats"
                                    )
                                    .font(.caption)
                                    .foregroundStyle(didPresentWhatsNew ? Color.green : Color.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer()
                                if didPresentWhatsNew {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.green)
                                } else {
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if ProAccessRules.isPaywallEnabled && subscriptionManager.isPro {
                            Divider().padding(.leading, 60)

                            Button {
                                HapticFeedback.playImpact(style: .light)
                                tipStore.presentProWelcomeSheet(markSeen: true)
                            } label: {
                                HStack(spacing: 14) {
                                    SettingsIconBadge(systemImage: "checkmark.seal.fill", tint: .green)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Soundly Pro Quick-Start Guide")
                                            .font(.body.weight(.medium))
                                            .foregroundStyle(.primary)
                                            .fixedSize(horizontal: false, vertical: true)
                                        Text("Open the Pro Pass toolkit overview sheet")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 13)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .SettingsGlassSurface(cornerRadius: 24)
                }

                VStack(alignment: .center, spacing: 4) {
                    Text(ReleaseInfo.displayVersionString)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(ReleaseInfo.publicScope)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 4)
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("About & Legal")
        .navigationBarTitleDisplayMode(.inline)
        .manageSubscriptionsSheet(isPresented: $isShowingManageSubscriptions)
    }

    private func aboutFeedbackBanner(message: String, systemImage: String, tint: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func externalLinkRow(
        title: String,
        systemImage: String,
        tint: Color,
        destination: URL
    ) -> some View {
        Link(destination: destination) {
            HStack(spacing: 14) {
                SettingsIconBadge(systemImage: systemImage, tint: tint)
                Text(title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                Spacer()
                Image(systemName: "arrow.up.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Subpage 3 (#if DEBUG): Developer Tools

#if DEBUG
private struct DebugSettingsView: View {
    @Environment(SubscriptionManager.self) private var subscriptionManager

    var body: some View {
        @Bindable var bindableSub = subscriptionManager
        let directProToggle = Binding<Bool>(
            get: { subscriptionManager.isPro },
            set: { wantPro in
                HapticFeedback.playImpact(style: .light)
                subscriptionManager.debugOverride = wantPro ? .forcePro : .forceFree
            }
        )

        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 10) {
                    SettingsSectionHeader(title: "Entitlement Override")

                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 14) {
                            SettingsIconBadge(systemImage: "hammer.fill", tint: .purple)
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
                            SettingsIconBadge(systemImage: "capsule.lefthalf.filled", tint: .orange)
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
                    .SettingsGlassSurface(cornerRadius: 24)
                }

                VStack(alignment: .leading, spacing: 10) {
                    SettingsSectionHeader(title: "Onboarding & Pro Guides")

                    VStack(spacing: 0) {
                        Button {
                            HapticFeedback.playNotification(type: .success)
                            OnboardingTipStore.shared.resetAllGuides(
                                includeProWelcomeSheet: true,
                                resetMilestones: true,
                                resetWhatsNew: true
                            )
                        } label: {
                            HStack(spacing: 14) {
                                SettingsIconBadge(systemImage: "sparkles.rectangle.stack.fill", tint: .teal)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Reset All Guides, Milestones & What's New")
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Text("Dismissed: \(OnboardingTipStore.shared.completedGuideCount)/\(SoundlyGuideTip.allCases.count) · Milestones: \(OnboardingTipStore.shared.unlockedMilestones.count) · Pro Pass Seen: \(OnboardingTipStore.shared.hasSeenProWelcomeSheet ? "Yes" : "No")")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Divider().padding(.leading, 60)

                        Button {
                            HapticFeedback.playImpact(style: .light)
                            OnboardingTipStore.shared.presentWhatsNewCard(jumpToHome: true)
                        } label: {
                            HStack(spacing: 14) {
                                SettingsIconBadge(systemImage: "sparkles", tint: .indigo)
                                Text("Preview What's New Card on Home")
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "arrow.up.forward.app")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Divider().padding(.leading, 60)

                        Button {
                            HapticFeedback.playImpact(style: .light)
                            OnboardingTipStore.shared.presentProWelcomeSheet(markSeen: false)
                        } label: {
                            HStack(spacing: 14) {
                                SettingsIconBadge(systemImage: "checkmark.seal.fill", tint: .green)
                                Text("Preview Pro Welcome Half-Sheet")
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "arrow.up.forward.app")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .SettingsGlassSurface(cornerRadius: 24)
                }

                VStack(alignment: .leading, spacing: 10) {
                    SettingsSectionHeader(title: "Feedback & Arrival Accuracy")

                    VStack(spacing: 0) {
                        Button {
                            FeedbackService.shared.handleCaptureTrigger(entryPoint: .shakeBanner)
                        } label: {
                            HStack(spacing: 14) {
                                SettingsIconBadge(systemImage: "ladybug.fill", tint: .indigo)
                                Text("Preview Shake / Screenshot Banner")
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "arrow.up.forward.app")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Divider().padding(.leading, 60)

                        Button {
                            HapticFeedback.playImpact(style: .light)
                            TripWatchStore.shared.previewArrivalFeedbackPrompt()
                        } label: {
                            HStack(spacing: 14) {
                                SettingsIconBadge(systemImage: "clock.badge.checkmark.fill", tint: .green)
                                Text("Preview Watched Train Accuracy Card")
                                    .font(.body.weight(.medium))
                                    .foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "arrow.up.forward.app")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .SettingsGlassSurface(cornerRadius: 24)
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Developer Tools")
        .navigationBarTitleDisplayMode(.inline)
    }
}
#endif

// MARK: - Visual Train Nose Silhouette Preview & Rail Motif

private struct TrainNosePreviewCanvas: View {
    let style: WidgetTrainStyle
    let isSelected: Bool
    @Environment(\.colorScheme) private var colorScheme

    private var strokeColor: Color {
        isSelected ? Color.accentColor : Color.secondary
    }

    private var bodyFillColor: Color {
        isSelected
            ? Color.accentColor.opacity(colorScheme == .dark ? 0.34 : 0.24)
            : Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06)
    }

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            let h = proxy.size.height
            let midY = h * 0.5
            let leftX = max(4, w * 0.10)
            let tipX = min(w - 6, w * 0.86)
            let halfH: CGFloat = 6.2

            ZStack {
                // Subtle horizontal guide rail
                Path { p in
                    p.move(to: CGPoint(x: 2, y: midY))
                    p.addLine(to: CGPoint(x: w - 2, y: midY))
                }
                .stroke(
                    strokeColor.opacity(isSelected ? 0.28 : 0.15),
                    style: StrokeStyle(lineWidth: 1.2, lineCap: .round, dash: [3, 3])
                )

                switch style {
                case .aeroN700:
                    let nosePath = horizontalBulletPath(
                        leftX: leftX,
                        tipX: tipX,
                        midY: midY,
                        halfHeight: halfH,
                        curvePull: 0.60
                    )
                    nosePath.fill(bodyFillColor)
                    nosePath.stroke(strokeColor, lineWidth: 1.6)

                    // Aero spine stripe
                    Path { p in
                        p.move(to: CGPoint(x: leftX + 4, y: midY))
                        p.addLine(to: CGPoint(x: leftX + (tipX - leftX) * 0.44, y: midY))
                    }
                    .stroke(strokeColor.opacity(0.65), style: StrokeStyle(lineWidth: 1.1, lineCap: .round))

                    // Sculpted wrap-around N700 visor
                    Path { p in
                        let vx = leftX + (tipX - leftX) * 0.50
                        p.move(to: CGPoint(x: vx, y: midY - 3.8))
                        p.addQuadCurve(
                            to: CGPoint(x: vx, y: midY + 3.8),
                            control: CGPoint(x: vx + 6.0, y: midY)
                        )
                        p.addQuadCurve(
                            to: CGPoint(x: vx, y: midY - 3.8),
                            control: CGPoint(x: vx + 2.4, y: midY)
                        )
                        p.closeSubpath()
                    }
                    .fill(strokeColor.opacity(isSelected ? 0.85 : 0.70))

                    // Dual tip headlamps
                    Circle()
                        .fill(strokeColor)
                        .frame(width: 2.2, height: 2.2)
                        .position(x: tipX - 5.0, y: midY - 2.2)
                    Circle()
                        .fill(strokeColor)
                        .frame(width: 2.2, height: 2.2)
                        .position(x: tipX - 5.0, y: midY + 2.2)

                case .chevrons:
                    let cx = w * 0.60
                    // Trailing motion wake
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [Color.clear, strokeColor.opacity(isSelected ? 0.55 : 0.35)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: 20, height: 5)
                        .position(x: cx - 12, y: midY)

                    // Hollow distant chevron pip behind
                    Path { p in
                        let gx = w * 0.23
                        p.move(to: CGPoint(x: gx + 4.5, y: midY))
                        p.addLine(to: CGPoint(x: gx - 3.5, y: midY - 4.2))
                        p.addLine(to: CGPoint(x: gx - 3.5, y: midY + 4.2))
                        p.closeSubpath()
                    }
                    .fill(Color(.secondarySystemBackground))
                    .overlay(
                        Path { p in
                            let gx = w * 0.23
                            p.move(to: CGPoint(x: gx + 4.5, y: midY))
                            p.addLine(to: CGPoint(x: gx - 3.5, y: midY - 4.2))
                            p.addLine(to: CGPoint(x: gx - 3.5, y: midY + 4.2))
                            p.closeSubpath()
                        }
                        .stroke(strokeColor.opacity(0.65), style: StrokeStyle(lineWidth: 1.3, lineJoin: .round))
                    )

                    // Primary notched arrowhead chevron
                    let chev = Path { p in
                        p.move(to: CGPoint(x: cx + 8.5, y: midY))
                        p.addLine(to: CGPoint(x: cx - 5.5, y: midY - 6.5))
                        p.addLine(to: CGPoint(x: cx - 2.2, y: midY))
                        p.addLine(to: CGPoint(x: cx - 5.5, y: midY + 6.5))
                        p.closeSubpath()
                    }
                    chev.fill(bodyFillColor)
                    chev.stroke(strokeColor, style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))

                case .linePucks:
                    HStack(spacing: 6) {
                        Text("1▲")
                            .font(.system(size: 10, weight: .black, design: .rounded))
                            .foregroundStyle(strokeColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3.5)
                            .background(bodyFillColor, in: Capsule())
                            .overlay(Capsule().strokeBorder(strokeColor, lineWidth: 1.4))

                        Text("2▼")
                            .font(.system(size: 10, weight: .black, design: .rounded))
                            .foregroundStyle(strokeColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3.5)
                            .background(bodyFillColor, in: Capsule())
                            .overlay(Capsule().strokeBorder(strokeColor, lineWidth: 1.4))
                    }
                    .position(x: w * 0.5, y: midY)
                }
            }
        }
    }

    private func horizontalBulletPath(
        leftX: CGFloat,
        tipX: CGFloat,
        midY: CGFloat,
        halfHeight hh: CGFloat,
        curvePull: CGFloat
    ) -> Path {
        Path { p in
            let len = max(12, tipX - leftX)
            let shoulderX = leftX + len * 0.42
            let noseSpan = tipX - shoulderX
            let corner: CGFloat = 2.5

            p.move(to: CGPoint(x: leftX + corner, y: midY - hh))
            p.addLine(to: CGPoint(x: shoulderX, y: midY - hh))
            p.addCurve(
                to: CGPoint(x: tipX, y: midY),
                control1: CGPoint(x: shoulderX + noseSpan * curvePull, y: midY - hh),
                control2: CGPoint(x: tipX, y: midY - hh * 0.36)
            )
            p.addCurve(
                to: CGPoint(x: shoulderX, y: midY + hh),
                control1: CGPoint(x: tipX, y: midY + hh * 0.36),
                control2: CGPoint(x: shoulderX + noseSpan * curvePull, y: midY + hh)
            )
            p.addLine(to: CGPoint(x: leftX + corner, y: midY + hh))
            p.addQuadCurve(
                to: CGPoint(x: leftX, y: midY + hh - corner),
                control: CGPoint(x: leftX, y: midY + hh)
            )
            p.addLine(to: CGPoint(x: leftX, y: midY - hh + corner))
            p.addQuadCurve(
                to: CGPoint(x: leftX + corner, y: midY - hh),
                control: CGPoint(x: leftX, y: midY - hh)
            )
            p.closeSubpath()
        }
    }
}

private struct SettingsRailTrackMotif: View {
    var body: some View {
        ZStack {
            HStack(spacing: 14) {
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [.white.opacity(0.92), .white.opacity(0.55)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 4)
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [.white.opacity(0.92), .white.opacity(0.55)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 4)
            }

            VStack(spacing: 11) {
                ForEach(0..<8, id: \.self) { _ in
                    Capsule()
                        .fill(.white.opacity(0.42))
                        .frame(width: 32, height: 3)
                }
            }
        }
        .frame(width: 36)
    }
}

// MARK: - Shared Settings Surface & Row Components

private extension View {
    func SettingsGlassSurface(cornerRadius: CGFloat = 24) -> some View {
        modifier(SettingsGlassSurfaceModifier(cornerRadius: cornerRadius))
    }
}

private struct SettingsGlassSurfaceModifier: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                ZStack {
                    shape.fill(Color(.secondarySystemBackground).opacity(colorScheme == .dark ? 0.88 : 0.94))
                    shape.fill(.ultraThinMaterial.opacity(colorScheme == .dark ? 0.45 : 0.35))
                }
            }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(colorScheme == .dark ? 0.18 : 0.72),
                            Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06),
                            Color.accentColor.opacity(colorScheme == .dark ? 0.14 : 0.08),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
            }
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.16 : 0.04), radius: 10, y: 3)
    }
}

private struct SettingsSectionHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
    }
}

private struct SettingsIconBadge: View {
    let systemImage: String
    let tint: Color

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(tint.opacity(0.14))
                .frame(width: 30, height: 30)
            Image(systemName: systemImage)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(tint)
        }
    }
}

private struct SettingsMenuRow<Trailing: View>: View {
    let title: String
    let systemImage: String
    let tint: Color
    var showsProBadge: Bool = false
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 14) {
            SettingsIconBadge(systemImage: systemImage, tint: tint)
            Text(title)
                .font(.body.weight(.medium))
            if showsProBadge {
                ProFeatureBadge()
            }
            Spacer()
            trailing()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

private struct SettingsStatusPill: View {
    let title: String
    let icon: String
    let tint: Color

    var body: some View {
        HStack(spacing: 4) {
            if icon == "checkmark.circle.fill" {
                Image(systemName: icon)
                    .font(.caption2.weight(.bold))
                Text(title)
                    .font(.caption.weight(.semibold))
            } else {
                Text(title)
                    .font(.caption.weight(.bold))
                Image(systemName: icon)
                    .font(.caption2.weight(.bold))
            }
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(tint.opacity(0.14), in: Capsule())
    }
}

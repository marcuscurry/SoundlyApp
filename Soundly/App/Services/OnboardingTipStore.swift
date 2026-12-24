import Foundation
import Observation

enum SoundlyGuideTip: String, CaseIterable, Identifiable, Sendable {
    // Guided First-Time Walkthrough Steps (1 through 5)
    case homePickStation = "home_pick_station"
    case homeQuickSwitchAndScroll = "home_quick_switch_and_scroll"
    case homeSwipeToWatch = "home_swipe_to_watch"
    case savedRoutesMapAndSwap = "saved_routes_map_and_swap"
    case homeFeedbackAndReporting = "home_feedback_and_reporting"

    // Contextual Milestone & Just-in-Time Tips
    case milestoneFirstRoutePlanAndAlerts = "milestone_first_route_plan_and_alerts"
    case milestoneFirstWatchRideStats = "milestone_first_watch_ride_stats"
    case stationPickerRecentAndSharedCorridor = "station_picker_recent_and_shared_corridor"
    case departureLeadTimePrePrompt = "departure_lead_time_pre_prompt"

    // Soundly Pro Contextual Follow-Up Guides
    case proLiveActivityPinned = "pro_live_activity_pinned"
    case proWidgetHomeScreenSetup = "pro_widget_homescreen_setup"
    case proRoutesAndRideStats = "pro_routes_and_ride_stats"

    nonisolated var id: String { rawValue }

    nonisolated static var firstTimeRiderTips: [SoundlyGuideTip] {
        [
            .homePickStation,
            .homeQuickSwitchAndScroll,
            .homeSwipeToWatch,
            .savedRoutesMapAndSwap,
            .homeFeedbackAndReporting,
        ]
    }

    nonisolated static var milestoneTips: [SoundlyGuideTip] {
        [
            .milestoneFirstRoutePlanAndAlerts,
            .milestoneFirstWatchRideStats,
            .stationPickerRecentAndSharedCorridor,
            .departureLeadTimePrePrompt,
        ]
    }

    nonisolated static var proFollowUpTips: [SoundlyGuideTip] {
        [
            .proLiveActivityPinned,
            .proWidgetHomeScreenSetup,
            .proRoutesAndRideStats,
        ]
    }

    nonisolated var guidedStepNumber: Int? {
        switch self {
        case .homePickStation:
            return 1
        case .homeQuickSwitchAndScroll:
            return 2
        case .homeSwipeToWatch:
            return 3
        case .savedRoutesMapAndSwap:
            return 4
        case .homeFeedbackAndReporting:
            return 5
        case .milestoneFirstRoutePlanAndAlerts,
             .milestoneFirstWatchRideStats,
             .stationPickerRecentAndSharedCorridor,
             .departureLeadTimePrePrompt,
             .proLiveActivityPinned,
             .proWidgetHomeScreenSetup,
             .proRoutesAndRideStats:
            return nil
        }
    }

    nonisolated static let totalGuidedSteps: Int = 5

    nonisolated var guidedStepLabel: String? {
        guard let step = guidedStepNumber else { return nil }
        return "Step \(step) of \(Self.totalGuidedSteps)"
    }
}

enum OnboardingMilestone: String, CaseIterable, Sendable {
    case firstRouteSaved = "first_route_saved"
    case firstWatchedTrainCompleted = "first_watched_train_completed"
    case firstWatchNotificationRequested = "first_watch_notification_requested"
}

enum GuidedTourNavigationRequest: Equatable, Sendable {
    case openHomeStationPicker
    case switchToHomeTab
    case switchToSavedRoutesTab
    case openCommuteAlerts
    case openRideStats
    case openAlertsAndPermissions
}

enum ProWelcomeQuickAction: Equatable, Sendable {
    case tryDynamicIslandOnHome
    case styleHomeScreenWidget
    case openRoutesAndCustomIcons
}

@MainActor
@Observable
final class OnboardingTipStore {
    static let shared = OnboardingTipStore()

    private(set) var dismissedTipIDs: Set<String>
    private(set) var unlockedMilestones: Set<String>
    private(set) var lastSeenWhatsNewVersion: String?
    private(set) var hasSeenProWelcomeSheet: Bool
    var isPresentingProWelcomeSheet = false
    var isWhatsNewManuallyPresented = false
    var pendingProQuickAction: ProWelcomeQuickAction?
    var pendingTourNavigation: GuidedTourNavigationRequest?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var currentVersion: String
    @ObservationIgnored private var activeUID: String?

    init(
        defaults: UserDefaults? = nil,
        currentVersion: String = ReleaseInfo.currentVersionNumber
    ) {
        let resolvedDefaults = defaults ?? SharedStore.defaults
        self.defaults = resolvedDefaults
        self.currentVersion = currentVersion
        let initialUID = SharedStore.activeSignedInUID(in: resolvedDefaults)
        self.activeUID = initialUID

        let loadedDismissed = Self.loadDismissedSet(forUID: initialUID, in: resolvedDefaults)
        self.dismissedTipIDs = loadedDismissed
        self.unlockedMilestones = Self.loadUnlockedMilestones(forUID: initialUID, in: resolvedDefaults)
        self.hasSeenProWelcomeSheet = Self.loadProWelcomeFlag(forUID: initialUID, in: resolvedDefaults)

        let storedWhatsNewVersion = Self.loadLastSeenWhatsNewVersion(forUID: initialUID, in: resolvedDefaults)
        let hadCompletedFirstTimeTour = SoundlyGuideTip.firstTimeRiderTips.allSatisfy {
            loadedDismissed.contains($0.rawValue)
        }
        if storedWhatsNewVersion == nil && !hadCompletedFirstTimeTour {
            // Brand-new rider starting initial onboarding on `currentVersion`: stamp baseline version so they
            // only see the 5-step tour now, and later receive What's New cards on future app updates.
            self.lastSeenWhatsNewVersion = currentVersion
            Self.saveLastSeenWhatsNewVersion(currentVersion, forUID: initialUID, in: resolvedDefaults)
        } else {
            self.lastSeenWhatsNewVersion = storedWhatsNewVersion
        }
    }

    nonisolated deinit {}

    // MARK: - User Session Scoping

    func syncActiveUser(uid: String?) {
        let trimmed = uid?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = (trimmed?.isEmpty == false) ? trimmed : nil
        guard activeUID != normalized else { return }
        activeUID = normalized
        isPresentingProWelcomeSheet = false
        isWhatsNewManuallyPresented = false
        pendingProQuickAction = nil
        pendingTourNavigation = nil

        let loadedDismissed = Self.loadDismissedSet(forUID: normalized, in: defaults)
        dismissedTipIDs = loadedDismissed
        unlockedMilestones = Self.loadUnlockedMilestones(forUID: normalized, in: defaults)
        hasSeenProWelcomeSheet = Self.loadProWelcomeFlag(forUID: normalized, in: defaults)

        let storedWhatsNewVersion = Self.loadLastSeenWhatsNewVersion(forUID: normalized, in: defaults)
        let hadCompletedFirstTimeTour = SoundlyGuideTip.firstTimeRiderTips.allSatisfy {
            loadedDismissed.contains($0.rawValue)
        }
        if storedWhatsNewVersion == nil && !hadCompletedFirstTimeTour {
            lastSeenWhatsNewVersion = currentVersion
            persistLastSeenWhatsNewVersion()
        } else {
            lastSeenWhatsNewVersion = storedWhatsNewVersion
        }
    }

    // MARK: - Milestones & Versioned "What's New" Card

    func unlockMilestone(_ milestone: OnboardingMilestone) {
        guard !unlockedMilestones.contains(milestone.rawValue) else { return }
        unlockedMilestones.insert(milestone.rawValue)
        persistUnlockedMilestones()
    }

    func hasUnlockedMilestone(_ milestone: OnboardingMilestone) -> Bool {
        unlockedMilestones.contains(milestone.rawValue)
    }

    /// Evaluates whether the version-gated What's New card should appear on Home for existing riders after an update
    /// (or when explicitly opened from Settings). Never collides with an incomplete first-time 5-step guided tour.
    var shouldShowWhatsNewCard: Bool {
        if isWhatsNewManuallyPresented {
            return true
        }
        guard isFirstTimeGuidedTourComplete else {
            return false
        }
        return lastSeenWhatsNewVersion != currentVersion
    }

    /// Updates the evaluated app version (primarily used for unit-testing version upgrades).
    func setCurrentAppVersion(_ version: String) {
        currentVersion = version
    }

    func dismissWhatsNewCard() {
        isWhatsNewManuallyPresented = false
        if lastSeenWhatsNewVersion != currentVersion {
            lastSeenWhatsNewVersion = currentVersion
            persistLastSeenWhatsNewVersion()
        }
    }

    func presentWhatsNewCard(jumpToHome: Bool = true) {
        isWhatsNewManuallyPresented = true
        if jumpToHome {
            pendingTourNavigation = .switchToHomeTab
        }
    }

    func triggerWhatsNewAction(_ action: ReleaseInfo.WhatsNewFeatureAction) {
        dismissWhatsNewCard()
        switch action {
        case .openSavedRoutesPlanAhead:
            pendingTourNavigation = .switchToSavedRoutesTab
        case .openCommuteAlerts:
            pendingTourNavigation = .openCommuteAlerts
        case .openRideStats:
            pendingTourNavigation = .openRideStats
        }
    }

    func requestNavigation(_ request: GuidedTourNavigationRequest) {
        pendingTourNavigation = request
    }

    // MARK: - Tip Visibility & Guided Priority Resolution

    func isDismissed(_ tip: SoundlyGuideTip) -> Bool {
        dismissedTipIDs.contains(tip.rawValue)
    }

    var isFirstTimeGuidedTourComplete: Bool {
        SoundlyGuideTip.firstTimeRiderTips.allSatisfy { isDismissed($0) }
    }

    var shouldShowStationPickerTip: Bool {
        !isDismissed(.stationPickerRecentAndSharedCorridor)
    }

    /// Resolves at most ONE active guide bubble for the Home tab in guided sequence.
    func activeHomeTip(
        hasSelectedStation: Bool,
        hasArrivals: Bool,
        isSwipeReady: Bool,
        isPro: Bool,
        hasActiveWatch: Bool,
        hasPendingArrivalFeedback: Bool = false
    ) -> SoundlyGuideTip? {
        let arePriorGuidedStepsDismissed =
            isDismissed(.homePickStation) &&
            isDismissed(.homeQuickSwitchAndScroll) &&
            isDismissed(.homeSwipeToWatch) &&
            isDismissed(.savedRoutesMapAndSwap)

        if !hasSelectedStation {
            if !isDismissed(.homePickStation) {
                return .homePickStation
            }
            if arePriorGuidedStepsDismissed && !isDismissed(.homeFeedbackAndReporting) {
                return .homeFeedbackAndReporting
            }
            if isFirstTimeGuidedTourComplete &&
                !hasPendingArrivalFeedback &&
                !shouldShowWhatsNewCard &&
                hasUnlockedMilestone(.firstWatchedTrainCompleted) &&
                !isDismissed(.milestoneFirstWatchRideStats) {
                return .milestoneFirstWatchRideStats
            }
            return nil
        }

        // If a rider just started a Live Activity watch for the first time, confirm Dynamic Island + lead time immediately.
        if hasActiveWatch {
            if !isDismissed(.proLiveActivityPinned) {
                return .proLiveActivityPinned
            }
            if hasUnlockedMilestone(.firstWatchNotificationRequested) && !isDismissed(.departureLeadTimePrePrompt) {
                return .departureLeadTimePrePrompt
            }
        }

        if !isDismissed(.homePickStation) {
            return .homePickStation
        }

        if !isDismissed(.homeQuickSwitchAndScroll) {
            return .homeQuickSwitchAndScroll
        }

        // In guided mode, Step 3 appears right after Step 2 (or once `isSwipeReady` is true when arrivals exist).
        if hasArrivals && isSwipeReady && !isDismissed(.homeSwipeToWatch) {
            return .homeSwipeToWatch
        }

        if arePriorGuidedStepsDismissed && !isDismissed(.homeFeedbackAndReporting) {
            return .homeFeedbackAndReporting
        }

        if isFirstTimeGuidedTourComplete &&
            !hasPendingArrivalFeedback &&
            !shouldShowWhatsNewCard &&
            hasUnlockedMilestone(.firstWatchedTrainCompleted) &&
            !isDismissed(.milestoneFirstWatchRideStats) {
            return .milestoneFirstWatchRideStats
        }

        return nil
    }

    /// Resolves at most ONE active guide bubble for the Saved Routes tab (List Mode),
    /// supporting both empty-routes and active-routes states so Step 4 of the guided tour always lands cleanly.
    func activeSavedRoutesTip(
        hasActiveRoutes: Bool,
        isPro: Bool,
        allowWhenEmpty: Bool = false,
        hasActiveWatch: Bool = false
    ) -> SoundlyGuideTip? {
        if hasActiveWatch {
            if !isDismissed(.proLiveActivityPinned) {
                return .proLiveActivityPinned
            }
            if hasUnlockedMilestone(.firstWatchNotificationRequested) && !isDismissed(.departureLeadTimePrePrompt) {
                return .departureLeadTimePrePrompt
            }
        }

        if !isDismissed(.savedRoutesMapAndSwap) && (hasActiveRoutes || allowWhenEmpty) {
            return .savedRoutesMapAndSwap
        }

        guard hasActiveRoutes else { return nil }

        if hasUnlockedMilestone(.firstRouteSaved) && !isDismissed(.milestoneFirstRoutePlanAndAlerts) {
            return .milestoneFirstRoutePlanAndAlerts
        }

        if isPro && !isDismissed(.proRoutesAndRideStats) {
            return .proRoutesAndRideStats
        }

        return nil
    }

    /// Resolves whether the floating watch / departure lead-time callout should appear on Saved Routes Map Mode.
    func activeSavedRoutesWatchOverlayTip(hasActiveWatch: Bool) -> SoundlyGuideTip? {
        guard hasActiveWatch else { return nil }
        if !isDismissed(.proLiveActivityPinned) {
            return .proLiveActivityPinned
        }
        if hasUnlockedMilestone(.firstWatchNotificationRequested) && !isDismissed(.departureLeadTimePrePrompt) {
            return .departureLeadTimePrePrompt
        }
        return nil
    }

    /// Resolves whether the Home Screen Widget coach bubble should appear beneath the Widget Train Silhouette card.
    func shouldShowWidgetSetupTip(isPro: Bool) -> Bool {
        isPro && !isDismissed(.proWidgetHomeScreenSetup)
    }

    // MARK: - Guided Tour Advancement, Back Navigation & Skip

    func dismiss(_ tip: SoundlyGuideTip) {
        guard !dismissedTipIDs.contains(tip.rawValue) else { return }
        dismissedTipIDs.insert(tip.rawValue)
        persistDismissedSet()
    }

    private func undismiss(_ tip: SoundlyGuideTip) {
        guard dismissedTipIDs.contains(tip.rawValue) else { return }
        dismissedTipIDs.remove(tip.rawValue)
        persistDismissedSet()
    }

    /// Advances from the current guided step to the next step in the tour, requesting tab/picker navigation when needed.
    func advanceGuidedTour(from tip: SoundlyGuideTip, hasSelectedStation: Bool = true) {
        switch tip {
        case .homePickStation:
            dismiss(.homePickStation)
            if !hasSelectedStation {
                pendingTourNavigation = .openHomeStationPicker
            }
        case .homeQuickSwitchAndScroll:
            dismiss(.homePickStation)
            dismiss(.homeQuickSwitchAndScroll)
        case .homeSwipeToWatch:
            dismiss(.homePickStation)
            dismiss(.homeQuickSwitchAndScroll)
            dismiss(.homeSwipeToWatch)
            if !isDismissed(.savedRoutesMapAndSwap) {
                pendingTourNavigation = .switchToSavedRoutesTab
            }
        case .savedRoutesMapAndSwap:
            dismiss(.homePickStation)
            dismiss(.homeQuickSwitchAndScroll)
            dismiss(.homeSwipeToWatch)
            dismiss(.savedRoutesMapAndSwap)
            if !isDismissed(.homeFeedbackAndReporting) {
                pendingTourNavigation = .switchToHomeTab
            }
        case .homeFeedbackAndReporting:
            dismiss(.homeFeedbackAndReporting)
        case .milestoneFirstRoutePlanAndAlerts,
             .milestoneFirstWatchRideStats,
             .stationPickerRecentAndSharedCorridor,
             .departureLeadTimePrePrompt,
             .proLiveActivityPinned,
             .proWidgetHomeScreenSetup,
             .proRoutesAndRideStats:
            dismiss(tip)
        }
    }

    /// Steps backward in the 5-step guided walkthrough (Steps 2 through 5), navigating across tabs when needed.
    func rewindGuidedTour(from tip: SoundlyGuideTip) {
        switch tip {
        case .homePickStation:
            break
        case .homeQuickSwitchAndScroll:
            undismiss(.homePickStation)
        case .homeSwipeToWatch:
            undismiss(.homeQuickSwitchAndScroll)
        case .savedRoutesMapAndSwap:
            undismiss(.homeSwipeToWatch)
            pendingTourNavigation = .switchToHomeTab
        case .homeFeedbackAndReporting:
            undismiss(.savedRoutesMapAndSwap)
            pendingTourNavigation = .switchToSavedRoutesTab
        case .milestoneFirstRoutePlanAndAlerts,
             .milestoneFirstWatchRideStats,
             .stationPickerRecentAndSharedCorridor,
             .departureLeadTimePrePrompt,
             .proLiveActivityPinned,
             .proWidgetHomeScreenSetup,
             .proRoutesAndRideStats:
            break
        }
    }

    /// Ensures rewinding from Step 4 (Saved Routes) back to Home lands on a visible step even during late-night
    /// service closures (when no arrivals are posted to display Step 3) or if no station is selected yet.
    func reconcileHomeRewindFallback(hasSelectedStation: Bool, hasArrivals: Bool, isLoadingArrivals: Bool) {
        guard isDismissed(.homePickStation),
              isDismissed(.homeQuickSwitchAndScroll),
              !isDismissed(.homeSwipeToWatch) else {
            return
        }

        if !hasSelectedStation {
            undismiss(.homePickStation)
            undismiss(.homeQuickSwitchAndScroll)
        } else if !hasArrivals && !isLoadingArrivals {
            undismiss(.homeQuickSwitchAndScroll)
        }
    }

    /// Skips all remaining steps of the 5-step First-Time Rider guided walkthrough in 1 tap.
    func skipFirstTimeGuidedTour() {
        var changed = false
        for tip in SoundlyGuideTip.firstTimeRiderTips where !dismissedTipIDs.contains(tip.rawValue) {
            dismissedTipIDs.insert(tip.rawValue)
            changed = true
        }
        pendingTourNavigation = nil
        if changed {
            persistDismissedSet()
        }
    }

    func consumePendingTourNavigation() -> GuidedTourNavigationRequest? {
        let request = pendingTourNavigation
        pendingTourNavigation = nil
        return request
    }

    // MARK: - Pro Upgrade Welcome Half-Sheet

    /// Evaluates whether transitioning into `isPro == true` should present the celebratory Pro Pass Welcome half-sheet.
    func handleProStatusEvaluation(
        wasPro: Bool,
        isNowPro: Bool,
        isPaywallCurrentlyPresented: Bool = false
    ) {
        guard isNowPro else { return }
        guard !hasSeenProWelcomeSheet else { return }

        if !wasPro || !hasSeenProWelcomeSheet {
            hasSeenProWelcomeSheet = true
            persistProWelcomeFlag()
            if !isPaywallCurrentlyPresented {
                isPresentingProWelcomeSheet = true
            }
        }
    }

    /// Triggers the Pro Pass Welcome half-sheet immediately if `hasSeenProWelcomeSheet` was just marked while a paywall was closing,
    /// or when explicitly replayed from Settings / Developer Tools.
    func presentProWelcomeSheet(markSeen: Bool = true) {
        if markSeen && !hasSeenProWelcomeSheet {
            hasSeenProWelcomeSheet = true
            persistProWelcomeFlag()
        }
        isPresentingProWelcomeSheet = true
    }

    func dismissProWelcomeSheet() {
        isPresentingProWelcomeSheet = false
    }

    func triggerProQuickAction(_ action: ProWelcomeQuickAction) {
        pendingProQuickAction = action
        isPresentingProWelcomeSheet = false
    }

    func consumePendingProQuickAction() -> ProWelcomeQuickAction? {
        let action = pendingProQuickAction
        pendingProQuickAction = nil
        return action
    }

    // MARK: - Replay / Reset Guides

    /// Resets all First-Time Rider and Pro contextual guide bubbles so the guided tour starts fresh.
    func resetAllGuides(
        includeProWelcomeSheet: Bool = false,
        resetMilestones: Bool = false,
        resetWhatsNew: Bool = false,
        jumpToHomeTour: Bool = false
    ) {
        isWhatsNewManuallyPresented = false
        dismissedTipIDs.removeAll()
        persistDismissedSet()

        if resetMilestones {
            unlockedMilestones.removeAll()
            persistUnlockedMilestones()
        }

        if resetWhatsNew {
            lastSeenWhatsNewVersion = nil
            persistLastSeenWhatsNewVersion()
        }

        if includeProWelcomeSheet {
            hasSeenProWelcomeSheet = false
            persistProWelcomeFlag()
        }

        if jumpToHomeTour {
            pendingTourNavigation = .switchToHomeTab
        }
    }

    var completedGuideCount: Int {
        dismissedTipIDs.intersection(SoundlyGuideTip.allCases.map(\.rawValue)).count
    }

    // MARK: - Storage Helpers

    private static func storageKey(_ base: String, forUID uid: String?) -> String {
        guard let uid, !uid.isEmpty else { return base }
        return SharedStore.scopedKey(base, forUID: uid)
    }

    private static func loadDismissedSet(forUID uid: String?, in defaults: UserDefaults) -> Set<String> {
        let key = storageKey(SharedStore.dismissedOnboardingTipsKey, forUID: uid)
        let stored = defaults.stringArray(forKey: key) ?? []
        return Set(stored)
    }

    private static func loadUnlockedMilestones(forUID uid: String?, in defaults: UserDefaults) -> Set<String> {
        let key = storageKey(SharedStore.unlockedOnboardingMilestonesKey, forUID: uid)
        let stored = defaults.stringArray(forKey: key) ?? []
        return Set(stored)
    }

    private static func loadLastSeenWhatsNewVersion(forUID uid: String?, in defaults: UserDefaults) -> String? {
        let key = storageKey(SharedStore.lastSeenWhatsNewVersionKey, forUID: uid)
        return defaults.string(forKey: key)
    }

    private static func saveLastSeenWhatsNewVersion(_ version: String?, forUID uid: String?, in defaults: UserDefaults) {
        let key = storageKey(SharedStore.lastSeenWhatsNewVersionKey, forUID: uid)
        if let version, !version.isEmpty {
            defaults.set(version, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    private static func loadProWelcomeFlag(forUID uid: String?, in defaults: UserDefaults) -> Bool {
        let key = storageKey(SharedStore.hasSeenProWelcomePassKey, forUID: uid)
        return defaults.bool(forKey: key)
    }

    private func persistDismissedSet() {
        let key = Self.storageKey(SharedStore.dismissedOnboardingTipsKey, forUID: activeUID)
        let sorted = dismissedTipIDs.sorted()
        if sorted.isEmpty {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(sorted, forKey: key)
        }
    }

    private func persistUnlockedMilestones() {
        let key = Self.storageKey(SharedStore.unlockedOnboardingMilestonesKey, forUID: activeUID)
        let sorted = unlockedMilestones.sorted()
        if sorted.isEmpty {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(sorted, forKey: key)
        }
    }

    private func persistLastSeenWhatsNewVersion() {
        Self.saveLastSeenWhatsNewVersion(lastSeenWhatsNewVersion, forUID: activeUID, in: defaults)
    }

    private func persistProWelcomeFlag() {
        let key = Self.storageKey(SharedStore.hasSeenProWelcomePassKey, forUID: activeUID)
        if hasSeenProWelcomeSheet {
            defaults.set(true, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}

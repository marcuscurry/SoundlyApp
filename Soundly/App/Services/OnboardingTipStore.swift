import Foundation
import Observation

enum SoundlyGuideTip: String, CaseIterable, Identifiable, Sendable {
    // Guided First-Time Walkthrough Steps (1 through 5)
    case homePickStation = "home_pick_station"
    case homeQuickSwitchAndScroll = "home_quick_switch_and_scroll"
    case homeSwipeToWatch = "home_swipe_to_watch"
    case savedRoutesMapAndSwap = "saved_routes_map_and_swap"
    case homeFeedbackAndReporting = "home_feedback_and_reporting"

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
        case .proLiveActivityPinned, .proWidgetHomeScreenSetup, .proRoutesAndRideStats:
            return nil
        }
    }

    nonisolated static let totalGuidedSteps: Int = 5

    nonisolated var guidedStepLabel: String? {
        guard let step = guidedStepNumber else { return nil }
        return "Step \(step) of \(Self.totalGuidedSteps)"
    }
}

enum GuidedTourNavigationRequest: Equatable, Sendable {
    case openHomeStationPicker
    case switchToHomeTab
    case switchToSavedRoutesTab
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
    private(set) var hasSeenProWelcomeSheet: Bool
    var isPresentingProWelcomeSheet = false
    var pendingProQuickAction: ProWelcomeQuickAction?
    var pendingTourNavigation: GuidedTourNavigationRequest?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var activeUID: String?

    init(defaults: UserDefaults? = nil) {
        let resolvedDefaults = defaults ?? SharedStore.defaults
        self.defaults = resolvedDefaults
        let initialUID = SharedStore.activeSignedInUID(in: resolvedDefaults)
        self.activeUID = initialUID
        self.dismissedTipIDs = Self.loadDismissedSet(forUID: initialUID, in: resolvedDefaults)
        self.hasSeenProWelcomeSheet = Self.loadProWelcomeFlag(forUID: initialUID, in: resolvedDefaults)
    }

    nonisolated deinit {}

    // MARK: - User Session Scoping

    func syncActiveUser(uid: String?) {
        let trimmed = uid?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = (trimmed?.isEmpty == false) ? trimmed : nil
        guard activeUID != normalized else { return }
        activeUID = normalized
        isPresentingProWelcomeSheet = false
        pendingProQuickAction = nil
        pendingTourNavigation = nil
        dismissedTipIDs = Self.loadDismissedSet(forUID: normalized, in: defaults)
        hasSeenProWelcomeSheet = Self.loadProWelcomeFlag(forUID: normalized, in: defaults)
    }

    // MARK: - Tip Visibility & Guided Priority Resolution

    func isDismissed(_ tip: SoundlyGuideTip) -> Bool {
        dismissedTipIDs.contains(tip.rawValue)
    }

    var isFirstTimeGuidedTourComplete: Bool {
        SoundlyGuideTip.firstTimeRiderTips.allSatisfy { isDismissed($0) }
    }

    /// Resolves at most ONE active guide bubble for the Home tab in guided sequence.
    func activeHomeTip(
        hasSelectedStation: Bool,
        hasArrivals: Bool,
        isSwipeReady: Bool,
        isPro: Bool,
        hasActiveWatch: Bool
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
            return nil
        }

        // If a Pro rider just started a Live Activity watch for the first time, confirm Dynamic Island immediately.
        if isPro && hasActiveWatch && !isDismissed(.proLiveActivityPinned) {
            return .proLiveActivityPinned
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

        return nil
    }

    /// Resolves at most ONE active guide bubble for the Saved Routes tab (List Mode),
    /// supporting both empty-routes and active-routes states so Step 4 of the guided tour always lands cleanly.
    func activeSavedRoutesTip(
        hasActiveRoutes: Bool,
        isPro: Bool,
        allowWhenEmpty: Bool = false
    ) -> SoundlyGuideTip? {
        if !isDismissed(.savedRoutesMapAndSwap) && (hasActiveRoutes || allowWhenEmpty) {
            return .savedRoutesMapAndSwap
        }

        guard hasActiveRoutes else { return nil }

        if isPro && !isDismissed(.proRoutesAndRideStats) {
            return .proRoutesAndRideStats
        }

        return nil
    }

    /// Resolves whether the Home Screen Widget coach bubble should appear beneath the Widget Train Silhouette card.
    func shouldShowWidgetSetupTip(isPro: Bool) -> Bool {
        isPro && !isDismissed(.proWidgetHomeScreenSetup)
    }

    // MARK: - Guided Tour Advancement & Skip

    func dismiss(_ tip: SoundlyGuideTip) {
        guard !dismissedTipIDs.contains(tip.rawValue) else { return }
        dismissedTipIDs.insert(tip.rawValue)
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
        case .proLiveActivityPinned, .proWidgetHomeScreenSetup, .proRoutesAndRideStats:
            dismiss(tip)
        }
    }

    /// Skips all remaining steps of the 4-step First-Time Rider guided walkthrough in 1 tap.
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
    func resetAllGuides(includeProWelcomeSheet: Bool = false, jumpToHomeTour: Bool = false) {
        dismissedTipIDs.removeAll()
        persistDismissedSet()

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

    private func persistProWelcomeFlag() {
        let key = Self.storageKey(SharedStore.hasSeenProWelcomePassKey, forUID: activeUID)
        if hasSeenProWelcomeSheet {
            defaults.set(true, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}

import StoreKit
import SwiftUI

struct RootAuthGateView: View {
    @Environment(AuthManager.self) private var authManager
    @Environment(UserProfileSyncService.self) private var profileSync
    @Environment(SubscriptionManager.self) private var subscriptionManager
    private var tipStore = OnboardingTipStore.shared
    @AppStorage(SharedStore.appThemeKey, store: SharedStore.defaults) private var appThemeRawValue = AppTheme.system.rawValue
    @State private var deferredProWelcomeAfterPaywall = false
    @State private var hasCommittedFirstLaunchFrame = false
    @State private var isLaunchOverlayVisible = true
    @State private var launchStartedAt = Date()

    var body: some View {
        @Bindable var bindableAuth = authManager

        Group {
            if !hasCommittedFirstLaunchFrame {
                // Commit SoundlyLaunchView alone on Frame 0 so iOS's blank black UILaunchScreen
                // transitions to the branded wordmark immediately without waiting on Liquid Glass,
                // Canvas, or MapKit root-hierarchy setup.
                authSplashView
            } else {
                switch authManager.sessionState {
                case .initializing:
                    authSplashView
                case .signedOut:
                    AuthGateView(isBackdropAnimationPaused: isLaunchOverlayVisible)
                        .transition(.opacity)
                case .guest:
                    activeRiderRootView(scopeID: SharedStore.guestSessionUID)
                case .signedIn(let user):
                    activeRiderRootView(scopeID: user.uid)
                }
            }
        }
        .overlay {
            if isLaunchOverlayVisible {
                SoundlyLaunchView()
                    .transition(.opacity)
                    .zIndex(10)
            }
        }
        .task { await dismissLaunchOverlayWhenReady() }
        .scrollIndicators(.hidden)
        .animation(.smooth(duration: 0.25), value: authManager.hasActiveSession)
        .preferredColorScheme(
            ProAccessRules.effectiveAppTheme(appThemeRawValue, isPro: subscriptionManager.isPro).colorScheme
        )
        .sheet(isPresented: $bindableAuth.isPresentingSignInSheet) {
            AuthGateView(isPresentedModally: true)
        }
        .onChange(of: subscriptionManager.isPro) { wasPro, isNowPro in
            guard ProAccessRules.isPaywallEnabled, authManager.hasActiveSession else { return }
            if isNowPro && !tipStore.hasSeenProWelcomeSheet {
                let isModalSheetBusy =
                    subscriptionManager.presentedPaywallTrigger != nil ||
                    subscriptionManager.isPresentingOfferCodeRedemption
                if isModalSheetBusy {
                    deferredProWelcomeAfterPaywall = true
                    tipStore.handleProStatusEvaluation(
                        wasPro: wasPro,
                        isNowPro: isNowPro,
                        isPaywallCurrentlyPresented: true
                    )
                } else {
                    tipStore.handleProStatusEvaluation(
                        wasPro: wasPro,
                        isNowPro: isNowPro,
                        isPaywallCurrentlyPresented: false
                    )
                }
            }
        }
        .onChange(of: subscriptionManager.presentedPaywallTrigger) { _, newTrigger in
            guard ProAccessRules.isPaywallEnabled else { return }
            if newTrigger == nil &&
                !subscriptionManager.isPresentingOfferCodeRedemption &&
                deferredProWelcomeAfterPaywall &&
                subscriptionManager.isPro {
                deferredProWelcomeAfterPaywall = false
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 280_000_000)
                    guard subscriptionManager.isPro,
                          subscriptionManager.presentedPaywallTrigger == nil,
                          !subscriptionManager.isPresentingOfferCodeRedemption else { return }
                    tipStore.presentProWelcomeSheet(markSeen: true)
                }
            }
        }
        .onChange(of: subscriptionManager.isPresentingOfferCodeRedemption) { _, isPresenting in
            guard ProAccessRules.isPaywallEnabled else { return }
            if !isPresenting &&
                subscriptionManager.presentedPaywallTrigger == nil &&
                deferredProWelcomeAfterPaywall &&
                subscriptionManager.isPro {
                deferredProWelcomeAfterPaywall = false
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 280_000_000)
                    guard subscriptionManager.isPro,
                          subscriptionManager.presentedPaywallTrigger == nil,
                          !subscriptionManager.isPresentingOfferCodeRedemption else { return }
                    tipStore.presentProWelcomeSheet(markSeen: true)
                }
            }
        }
        .onChange(of: authManager.activeLocalScopeUID) { oldScopeUID, newScopeUID in
            let isUpgradingGuestToAccount = (oldScopeUID == SharedStore.guestSessionUID && newScopeUID != nil)
            if oldScopeUID != nil && oldScopeUID != newScopeUID && !isUpgradingGuestToAccount {
                TripWatchStore.shared.cancelActiveWatch(clearPendingFeedback: true)
                FeedbackService.shared.dismissCaptureBanner()
                FeedbackService.shared.presentedDraft = nil
            }
            if newScopeUID != nil && newScopeUID != SharedStore.guestSessionUID {
                FeedbackService.shared.restoreDeferredDraftAfterSignInIfPresent()
            }
            if oldScopeUID != newScopeUID {
                Task {
                    if newScopeUID == nil {
                        await CommuteAlertService.cancelAllScheduledNotificationsAndTasks()
                    } else {
                        await CommuteAlertService.rescheduleAll()
                    }
                }
            }
            deferredProWelcomeAfterPaywall = false
            tipStore.syncActiveUser(uid: newScopeUID)
            RideLocationTracker.shared.handleActiveUserChange(uid: newScopeUID)
            subscriptionManager.setActiveUser(uid: newScopeUID)
        }
        .task(id: authManager.activeLocalScopeUID) {
            let scopeUID = authManager.activeLocalScopeUID
            tipStore.syncActiveUser(uid: scopeUID)
            RideLocationTracker.shared.handleActiveUserChange(uid: scopeUID)
            subscriptionManager.setActiveUser(uid: scopeUID)

            if let user = authManager.currentUser {
                await profileSync.bootstrapAndListen(for: user)
                FeedbackService.shared.startListeningForDeveloperReplies(uid: user.uid)
            } else {
                FeedbackService.shared.stopListeningForDeveloperReplies()
                if scopeUID == nil {
                    TripWatchStore.shared.cancelActiveWatch(clearPendingFeedback: true)
                    FeedbackService.shared.dismissCaptureBanner()
                    await CommuteAlertService.cancelAllScheduledNotificationsAndTasks()
                }
                profileSync.stopSync()
            }
        }
    }

    @ViewBuilder
    private func activeRiderRootView(scopeID: String) -> some View {
        @Bindable var bindableSub = subscriptionManager
        @Bindable var bindableTips = tipStore
        let feedbackService = FeedbackService.shared
        let developerReplyBinding = Binding<DeveloperReplyMessage?>(
            get: {
                isLaunchOverlayVisible ? nil : feedbackService.activeDeveloperReply
            },
            set: { newValue in
                if newValue == nil, let current = feedbackService.activeDeveloperReply {
                    feedbackService.dismissDeveloperReply(current)
                }
            }
        )

        ContentView()
            .id(scopeID)
            .transition(.opacity)
            .sheet(item: developerReplyBinding) { reply in
                DeveloperReplySheetView(
                    message: reply,
                    onDismiss: {
                        feedbackService.dismissDeveloperReply(reply)
                    },
                    onFollowUp: {
                        feedbackService.dismissDeveloperReply(reply, openFollowUp: true)
                    }
                )
            }
            .sheet(item: $bindableSub.presentedPaywallTrigger) { trigger in
                SoundlyProPaywallView(trigger: trigger)
            }
            .offerCodeRedemption(isPresented: $bindableSub.isPresentingOfferCodeRedemption) { result in
                Task { @MainActor in
                    await subscriptionManager.handleOfferCodeRedemptionCompletion(result)
                }
            }
            .sheet(isPresented: $bindableTips.isPresentingProWelcomeSheet) {
                SoundlyProWelcomePassSheet(
                    activePlan: subscriptionManager.activePlan,
                    onSelectAction: { quickAction in
                        tipStore.triggerProQuickAction(quickAction)
                    },
                    onDismiss: {
                        tipStore.dismissProWelcomeSheet()
                    }
                )
                .presentationDetents([.fraction(0.88), .large])
                .presentationDragIndicator(.visible)
            }
    }

    /// Keeps the branded gradient up until auth has resolved and (for signed-in users) profile data has
    /// hydrated, with a minimum display time to avoid a flash and a hard cap so we never get stuck.
    private func dismissLaunchOverlayWhenReady() async {
        // Sleep past the initial CoreAnimation commit so SoundlyLaunchView paints onto the
        // screen immediately on Frame 0, then mount the underlying root view behind the splash.
        try? await Task.sleep(for: .milliseconds(35))
        if !hasCommittedFirstLaunchFrame {
            hasCommittedFirstLaunchFrame = true
        }

        let minimum: TimeInterval = 0.7
        let maximum: TimeInterval = 4.0
        while !Task.isCancelled {
            let elapsed = Date().timeIntervalSince(launchStartedAt)
            let authResolved: Bool = {
                if case .initializing = authManager.sessionState { return false }
                return true
            }()
            let dataReady = !authManager.isAuthenticated || profileSync.isHydratedForActiveUser
            if elapsed >= maximum || (elapsed >= minimum && authResolved && dataReady) { break }
            try? await Task.sleep(for: .milliseconds(80))
        }
        // One extra beat so ContentView's first frame is on screen before the fade.
        try? await Task.sleep(for: .milliseconds(250))
        withAnimation(.easeOut(duration: 0.35)) { isLaunchOverlayVisible = false }
    }

    private var authSplashView: some View {
        SoundlyLaunchView()
    }
}

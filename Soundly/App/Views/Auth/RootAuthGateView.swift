import SwiftUI

struct RootAuthGateView: View {
    @Environment(AuthManager.self) private var authManager
    @Environment(UserProfileSyncService.self) private var profileSync
    @Environment(SubscriptionManager.self) private var subscriptionManager
    private var tipStore = OnboardingTipStore.shared
    @AppStorage(SharedStore.appThemeKey, store: SharedStore.defaults) private var appThemeRawValue = AppTheme.system.rawValue
    @State private var deferredProWelcomeAfterPaywall = false
    @State private var isLaunchOverlayVisible = true
    @State private var launchStartedAt = Date()

    var body: some View {
        @Bindable var bindableSub = subscriptionManager
        @Bindable var bindableTips = tipStore

        Group {
            switch authManager.sessionState {
            case .initializing:
                authSplashView
            case .signedOut:
                AuthGateView()
                    .transition(.opacity)
            case .signedIn(let user):
                ContentView()
                    .id(user.uid)
                    .transition(.opacity)
                    .sheet(item: $bindableSub.presentedPaywallTrigger) { trigger in
                        SoundlyProPaywallView(trigger: trigger)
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
                        .presentationDetents([.height(615), .large])
                        .presentationDragIndicator(.visible)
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
        .animation(.smooth(duration: 0.25), value: authManager.isAuthenticated)
        .preferredColorScheme(
            ProAccessRules.effectiveAppTheme(appThemeRawValue, isPro: subscriptionManager.isPro).colorScheme
        )
        .onChange(of: subscriptionManager.isPro) { wasPro, isNowPro in
            guard authManager.isAuthenticated else { return }
            if isNowPro && !tipStore.hasSeenProWelcomeSheet {
                if subscriptionManager.presentedPaywallTrigger != nil {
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
            if newTrigger == nil && deferredProWelcomeAfterPaywall && subscriptionManager.isPro {
                deferredProWelcomeAfterPaywall = false
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 280_000_000)
                    guard subscriptionManager.isPro, subscriptionManager.presentedPaywallTrigger == nil else { return }
                    tipStore.presentProWelcomeSheet(markSeen: true)
                }
            }
        }
        .onChange(of: authManager.currentUser?.uid) { oldUID, newUID in
            if oldUID != nil && oldUID != newUID {
                TripWatchStore.shared.cancelActiveWatch(clearPendingFeedback: true)
                FeedbackService.shared.dismissCaptureBanner()
            }
            deferredProWelcomeAfterPaywall = false
            tipStore.syncActiveUser(uid: newUID)
            RideLocationTracker.shared.handleActiveUserChange(uid: newUID)
            subscriptionManager.setActiveUser(uid: newUID)
        }
        .task(id: authManager.currentUser?.uid) {
            let uid = authManager.currentUser?.uid
            tipStore.syncActiveUser(uid: uid)
            RideLocationTracker.shared.handleActiveUserChange(uid: uid)
            subscriptionManager.setActiveUser(uid: uid)

            if let user = authManager.currentUser {
                await profileSync.bootstrapAndListen(for: user)
            } else {
                TripWatchStore.shared.cancelActiveWatch(clearPendingFeedback: true)
                FeedbackService.shared.dismissCaptureBanner()
                profileSync.stopSync()
            }
        }
    }

    /// Keeps the branded gradient up until auth has resolved and (for signed-in users) profile data has
    /// hydrated, with a minimum display time to avoid a flash and a hard cap so we never get stuck.
    private func dismissLaunchOverlayWhenReady() async {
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

//
//  SoundlyApp.swift
//  Soundly
//
//  Created by Marcus Curry on 3/18/26.
//

import FirebaseCore
import SwiftUI

@main
struct SoundlyApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var authManager: AuthManager
    @State private var profileSync: UserProfileSyncService
    @State private var subscriptionManager: SubscriptionManager
    @State private var pendingWidgetPaywallDeepLink = false

    init() {
        let isRunningUnitTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        if !isRunningUnitTests {
            FirebaseApp.configure()
            _ = RideLocationTracker.shared
        }
        CommuteAlertService.registerBackgroundTask()
        if !isRunningUnitTests {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1.2))
                SeattleTransitMapCanvas.prewarm()
            }
        }
        _authManager = State(
            initialValue: AuthManager(
                launchArguments: isRunningUnitTests
                    ? ["-SoundlyForceAuthGate"]
                    : ProcessInfo.processInfo.arguments
            )
        )
        _profileSync = State(initialValue: UserProfileSyncService())
        _subscriptionManager = State(initialValue: SubscriptionManager(startStoreKitListeners: !isRunningUnitTests))
    }

    var body: some Scene {
        WindowGroup {
            RootAuthGateView()
                .environment(authManager)
                .environment(profileSync)
                .environment(subscriptionManager)
                .onOpenURL { url in
                    if ProDeepLink.isPaywallURL(url) {
                        guard ProAccessRules.isPaywallEnabled else { return }
                        guard authManager.hasActiveSession else {
                            pendingWidgetPaywallDeepLink = true
                            return
                        }
                        presentPaywallFromDeepLinkSafely()
                        return
                    }
                    if let stationID = ProDeepLink.stationID(from: url),
                       let station = TransitStation.stationPair(id: stationID) {
                        SharedStore.activateDeepLinkedStation(station)
                        profileSync.noteDeepLinkedStationMutation(forUID: authManager.currentUser?.uid)
                        if let activeUser = authManager.currentUser, profileSync.isHydratedForActiveUser {
                            Task {
                                await profileSync.pushCurrentPreferences(for: activeUser, force: true)
                            }
                        }
                        SharedStore.reloadAllTransitWidgets()
                        return
                    }
                    _ = authManager.handleOpenURL(url)
                }
                .onChange(of: authManager.hasActiveSession) { _, hasSession in
                    if hasSession && pendingWidgetPaywallDeepLink {
                        pendingWidgetPaywallDeepLink = false
                        presentPaywallFromDeepLinkSafely()
                    }
                }
                .task {
                    RideLocationTracker.shared.handleScenePhaseChange(isActive: scenePhase == .active)
                }
                .onChange(of: scenePhase) { _, newPhase in
                    RideLocationTracker.shared.handleScenePhaseChange(isActive: newPhase == .active)
                    if newPhase == .active {
                        LiveActivityManager.shared.cleanUpLingeringActivities()
                        TripWatchStore.shared.expireIfPastArrival()
                        Task {
                            await CommuteAlertService.rescheduleAll()
                            await CommuteAlertService.runDelayCheck()
                        }
                        Task {
                            if ProAccessRules.isPaywallEnabled &&
                                ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
                                await subscriptionManager.refreshEntitlements()
                            }
                            if let activeUser = authManager.currentUser {
                                if !activeUser.isEmailVerified {
                                    await authManager.reloadCurrentUser()
                                }
                                await profileSync.flushPendingAvatarIfNeeded(for: activeUser)
                            }
                        }
                    }
                }
        }
    }

    @MainActor
    private func presentPaywallFromDeepLinkSafely() {
        let hadConflictingRootSheet =
            FeedbackService.shared.presentedDraft != nil ||
            OnboardingTipStore.shared.isPresentingProWelcomeSheet ||
            authManager.isPresentingSignInSheet

        if hadConflictingRootSheet {
            FeedbackService.shared.presentedDraft = nil
            OnboardingTipStore.shared.dismissProWelcomeSheet()
            authManager.isPresentingSignInSheet = false
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(340))
                subscriptionManager.presentPaywall(trigger: .widgetDeepLink)
            }
        } else {
            subscriptionManager.presentPaywall(trigger: .widgetDeepLink)
        }
    }
}

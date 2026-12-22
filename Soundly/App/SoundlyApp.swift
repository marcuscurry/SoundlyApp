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

    init() {
        let isRunningUnitTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        if !isRunningUnitTests {
            FirebaseApp.configure()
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
                        subscriptionManager.presentPaywall(trigger: .widgetDeepLink)
                        return
                    }
                    if let stationID = ProDeepLink.stationID(from: url),
                       let station = TransitStation.stationPair(id: stationID) {
                        SharedStore.activateDeepLinkedStation(station)
                        SharedStore.reloadAllTransitWidgets()
                        return
                    }
                    _ = authManager.handleOpenURL(url)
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
                            if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
                                await subscriptionManager.refreshEntitlements()
                            }
                            if let activeUser = authManager.currentUser {
                                await profileSync.flushPendingAvatarIfNeeded(for: activeUser)
                            }
                        }
                    }
                }
        }
    }
}

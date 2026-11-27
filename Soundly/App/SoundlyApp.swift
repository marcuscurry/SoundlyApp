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
        FirebaseApp.configure()
        _authManager = State(initialValue: AuthManager())
        _profileSync = State(initialValue: UserProfileSyncService())
        _subscriptionManager = State(initialValue: SubscriptionManager())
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
                    _ = authManager.handleOpenURL(url)
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        Task {
                            await subscriptionManager.refreshEntitlements()
                        }
                    }
                }
        }
    }
}

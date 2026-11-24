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
    @State private var authManager: AuthManager
    @State private var profileSync: UserProfileSyncService

    init() {
        FirebaseApp.configure()
        _authManager = State(initialValue: AuthManager())
        _profileSync = State(initialValue: UserProfileSyncService())
    }

    var body: some Scene {
        WindowGroup {
            RootAuthGateView()
                .environment(authManager)
                .environment(profileSync)
                .onOpenURL { url in
                    _ = authManager.handleOpenURL(url)
                }
        }
    }
}

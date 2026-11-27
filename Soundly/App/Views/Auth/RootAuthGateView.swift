import SwiftUI

struct RootAuthGateView: View {
    @Environment(AuthManager.self) private var authManager
    @Environment(UserProfileSyncService.self) private var profileSync
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @AppStorage(SharedStore.appThemeKey, store: SharedStore.defaults) private var appThemeRawValue = AppTheme.system.rawValue

    var body: some View {
        @Bindable var bindableSub = subscriptionManager

        Group {
            switch authManager.sessionState {
            case .initializing:
                authSplashView
            case .signedOut:
                AuthGateView()
                    .transition(.opacity)
            case .signedIn:
                ContentView()
                    .transition(.opacity)
                    .sheet(item: $bindableSub.presentedPaywallTrigger) { trigger in
                        SoundlyProPaywallView(trigger: trigger)
                    }
            }
        }
        .animation(.smooth(duration: 0.25), value: authManager.isAuthenticated)
        .preferredColorScheme(
            ProAccessRules.effectiveAppTheme(appThemeRawValue, isPro: subscriptionManager.isPro).colorScheme
        )
        .task(id: authManager.currentUser?.uid) {
            if let user = authManager.currentUser {
                await profileSync.bootstrapAndListen(for: user)
            } else {
                profileSync.stopSync()
            }
        }
    }

    private var authSplashView: some View {
        VStack(spacing: 16) {
            Text("SOUNDLY")
                .font(.system(size: 26, weight: .heavy))
                .tracking(6)
                .foregroundStyle(.primary)
            ProgressView()
                .controlSize(.small)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
    }
}

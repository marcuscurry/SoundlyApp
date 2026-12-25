import Foundation

enum ReleaseInfo {
    static let versionName = "Soundly 1.0"
    static let publicScope = "1 Line and 2 Line arrivals for Seattle-area Link riders"
    static let privacySummary = "Use Soundly on device without an account, or sign in with Apple, Google, or email via Firebase Authentication to sync your selected station, saved routes, and preferences with Google Cloud Firestore. Precise location is processed strictly on device."
    static let dataAttributionSummary = "Real-time arrival predictions and service alerts are powered by Sound Transit and OneBusAway Puget Sound. Soundly is an independent app and is not affiliated with, endorsed by, or sponsored by Sound Transit, King County Metro, or OneBusAway. Location is processed strictly on device to find nearby Link stations."

    static let marketingURL = URL(string: "https://www.rozar.net/soundly/")!
    static let supportURL = URL(string: "https://www.rozar.net/soundly/#support")!
    static let privacyPolicyURL = URL(string: "https://www.rozar.net/soundly/privacy/")!
    static let termsOfUseURL = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
    static let supportEmailURL = URL(string: "mailto:support@rozar.net?subject=Soundly%20Support")!

    static var currentVersionNumber: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }

    static var shortVersionLabel: String {
        "v\(currentVersionNumber)"
    }

    static var displayVersionString: String {
        let version = currentVersionNumber
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "Soundly \(version) (Build \(build))"
    }

    enum WhatsNewFeatureAction: String, Equatable, Sendable {
        case openSavedRoutesPlanAhead
        case openCommuteAlerts
        case openRideStats
    }

    struct WhatsNewFeatureItem: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
        let subtitle: String
        let systemImage: String
        let actionLabel: String
        let action: WhatsNewFeatureAction
    }

    struct WhatsNewRelease: Equatable, Sendable {
        let version: String
        let headline: String
        let subtitle: String
        let features: [WhatsNewFeatureItem]
    }

    static var currentWhatsNew: WhatsNewRelease {
        WhatsNewRelease(
            version: currentVersionNumber,
            headline: "New Commuter Tools in Soundly",
            subtitle: "Plan target arrival times, automate weekday delay checks, and track your Link rides privately on device.",
            features: [
                WhatsNewFeatureItem(
                    id: "whats-new-plan-ahead",
                    title: "Plan Ahead (Leave At & Arrive By)",
                    subtitle: "Tap Plan on any Saved Route to match your target schedule and compare earlier buffer trains.",
                    systemImage: "calendar.badge.clock",
                    actionLabel: "Routes",
                    action: .openSavedRoutesPlanAhead
                ),
                WhatsNewFeatureItem(
                    id: "whats-new-commute-alerts",
                    title: "Recurring Commute Alerts",
                    subtitle: "Get automatic weekday “leave now” reminders and live delay alerts for your usual train.",
                    systemImage: "clock.badge.exclamationmark.fill",
                    actionLabel: "Set Up",
                    action: .openCommuteAlerts
                ),
                WhatsNewFeatureItem(
                    id: "whats-new-ride-stats",
                    title: "On-Device Ride Stats",
                    subtitle: "Count your Link trips, rail distance, and station visits automatically with private station geofencing.",
                    systemImage: "chart.bar.xaxis",
                    actionLabel: "Stats",
                    action: .openRideStats
                ),
            ]
        )
    }
}

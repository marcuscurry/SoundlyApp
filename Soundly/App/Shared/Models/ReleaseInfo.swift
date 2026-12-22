import Foundation

enum ReleaseInfo {
    static let versionName = "Soundly 1.0"
    static let publicScope = "1 Line and 2 Line arrivals for Seattle-area Link riders"
    static let privacySummary = "Use Soundly on device without an account, or sign in with Apple, Google, or email via Firebase Authentication to sync your selected station, saved routes, and preferences with Google Cloud Firestore. Precise location is processed strictly on device."
    static let dataAttributionSummary = "Real-time arrival predictions and service alerts are powered by Sound Transit and OneBusAway Puget Sound. Location is processed strictly on device to find nearby Link stations."

    static let privacyPolicyURL = URL(string: "https://soundly.rozar.net/privacy")!
    static let termsOfUseURL = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!
    static let supportEmailURL = URL(string: "mailto:support@rozar.net?subject=Soundly%20Support")!

    static var shortVersionLabel: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        return "v\(version)"
    }

    static var displayVersionString: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "Soundly \(version) (Build \(build))"
    }
}

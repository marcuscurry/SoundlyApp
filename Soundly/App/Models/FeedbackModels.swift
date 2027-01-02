import Foundation
import UIKit

enum FeedbackCategory: String, CaseIterable, Codable, Identifiable, Sendable {
    case bug = "bug"
    case transitData = "transit_data"
    case feature = "feature"
    case arrivalAccuracy = "arrival_accuracy"

    var id: String { rawValue }

    /// Categories selectable inside the manual Feedback & Bug Report composer sheet.
    static let manualPickerCategories: [FeedbackCategory] = [.bug, .transitData, .feature]

    var pickerTitle: String {
        switch self {
        case .bug:
            return "Bug"
        case .transitData:
            return "Transit"
        case .feature:
            return "Idea"
        case .arrivalAccuracy:
            return "Accuracy"
        }
    }

    var sheetNavigationTitle: String {
        switch self {
        case .bug:
            return "Report a Bug"
        case .transitData:
            return "Transit Data Feedback"
        case .feature:
            return "Share an Idea"
        case .arrivalAccuracy:
            return "Arrival Accuracy"
        }
    }

    var systemImage: String {
        switch self {
        case .bug:
            return "ladybug.fill"
        case .transitData:
            return "tram.fill"
        case .feature:
            return "sparkles"
        case .arrivalAccuracy:
            return "clock.badge.checkmark.fill"
        }
    }

    var quickTopics: [String] {
        switch self {
        case .bug:
            return [
                "App Freeze / Crash",
                "Widget Sync",
                "Dynamic Island",
                "Account / Pro",
                "UI Layout",
            ]
        case .transitData:
            return [
                "Wrong ETA",
                "Ghost Train",
                "Missing Arrival",
                "Wrong Direction",
                "Service Alert",
            ]
        case .feature:
            return [
                "Station Request",
                "Widget Style",
                "Alerts / Watch",
                "Ride Stats",
                "Other Idea",
            ]
        case .arrivalAccuracy:
            return ArrivalAccuracyRating.allCases.map(\.displayTitle)
        }
    }

    var placeholderText: String {
        switch self {
        case .bug:
            return "What happened, and what were you doing right before you noticed it?"
        case .transitData:
            return "Which train or ETA looked off compared to the platform signs?"
        case .feature:
            return "What would make Soundly more helpful on your daily Link commute?"
        case .arrivalAccuracy:
            return "Optional details (for example: train arrived 3 min later than shown)..."
        }
    }
}

enum FeedbackEntryPoint: String, Codable, Sendable {
    case settingsCard = "settings_card"
    case shakeBanner = "shake_banner"
    case screenshotBanner = "screenshot_banner"
    case watchArrivalPrompt = "watch_arrival_prompt"

    var badgeLabel: String {
        switch self {
        case .settingsCard:
            return "Settings"
        case .shakeBanner:
            return "Shake Gesture"
        case .screenshotBanner:
            return "Screenshot"
        case .watchArrivalPrompt:
            return "Watched Train"
        }
    }
}

nonisolated enum AppDistributionEnvironment: String, Codable, Sendable {
    case debug = "debug"
    case testFlight = "testflight"
    case appStore = "app_store"

    static var current: AppDistributionEnvironment {
        #if DEBUG
        return .debug
        #else
        if let receiptURL = Bundle.main.appStoreReceiptURL,
           receiptURL.lastPathComponent == "sandboxReceipt" {
            return .testFlight
        }
        return .appStore
        #endif
    }

    var isBetaOrDebug: Bool {
        switch self {
        case .debug, .testFlight:
            return true
        case .appStore:
            return false
        }
    }

    var displayBadge: String? {
        switch self {
        case .debug:
            return "DEBUG"
        case .testFlight:
            return "BETA"
        case .appStore:
            return nil
        }
    }
}

enum ArrivalAccuracyRating: String, CaseIterable, Codable, Identifiable, Sendable {
    case onTime = "on_time"
    case early = "early"
    case late = "late"
    case noShow = "no_show"

    var id: String { rawValue }

    var displayTitle: String {
        switch self {
        case .onTime:
            return "On Time"
        case .early:
            return "Early"
        case .late:
            return "Late"
        case .noShow:
            return "No Show"
        }
    }

    var systemImage: String {
        switch self {
        case .onTime:
            return "checkmark.circle.fill"
        case .early:
            return "clock.arrow.circlepath"
        case .late:
            return "clock.badge.exclamationmark.fill"
        case .noShow:
            return "xmark.octagon.fill"
        }
    }
}

/// Privacy-safe diagnostic context (strictly no GPS coordinates, email, name, or personal Ride Stats logs).
struct FeedbackDiagnosticsSnapshot: Equatable, Codable, Sendable {
    let appVersion: String
    let buildNumber: String
    let iosVersion: String
    let deviceModel: String
    let isPro: Bool
    let selectedStationID: String
    let selectedStationName: String
    let transitFilter: String
    let lastApiStatus: String

    @MainActor
    static func capture(
        isPro: Bool,
        lastApiStatus: String,
        defaults: UserDefaults = SharedStore.defaults
    ) -> FeedbackDiagnosticsSnapshot {
        let rawVersion = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0"
        let rawBuild = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "1"
        let rawIOS = UIDevice.current.systemVersion
        let rawModel = UIDevice.current.model

        let stationID = defaults.string(forKey: SharedStore.selectedStationIDKey) ?? ""
        let storedStopName = defaults.string(forKey: SharedStore.selectedStopNameKey) ?? ""
        let resolvedStationName: String
        if !stationID.isEmpty, let pair = TransitStation.stationPair(id: stationID) {
            resolvedStationName = pair.name
        } else {
            resolvedStationName = storedStopName
        }
        let filter = defaults.string(forKey: SharedStore.selectedTransitMethodKey) ?? TransitMethod.line1.rawValue

        return FeedbackDiagnosticsSnapshot(
            appVersion: Self.clampedNonEmpty(rawVersion, fallback: "1.0", maxLength: 32),
            buildNumber: Self.clampedNonEmpty(rawBuild, fallback: "1", maxLength: 32),
            iosVersion: Self.clampedNonEmpty(rawIOS, fallback: "iOS", maxLength: 32),
            deviceModel: Self.clampedNonEmpty(rawModel, fallback: "iPhone", maxLength: 64),
            isPro: isPro,
            selectedStationID: String(stationID.prefix(80)),
            selectedStationName: String(resolvedStationName.prefix(80)),
            transitFilter: String(filter.prefix(32)),
            lastApiStatus: Self.clampedNonEmpty(lastApiStatus, fallback: "healthy", maxLength: 120)
        )
    }

    func toFirestoreMap() -> [String: Any] {
        [
            "appVersion": Self.clampedNonEmpty(appVersion, fallback: "1.0", maxLength: 32),
            "buildNumber": Self.clampedNonEmpty(buildNumber, fallback: "1", maxLength: 32),
            "iosVersion": Self.clampedNonEmpty(iosVersion, fallback: "iOS", maxLength: 32),
            "deviceModel": Self.clampedNonEmpty(deviceModel, fallback: "iPhone", maxLength: 64),
            "isPro": isPro,
            "selectedStationID": String(selectedStationID.prefix(80)),
            "selectedStationName": String(selectedStationName.prefix(80)),
            "transitFilter": String(transitFilter.prefix(32)),
            "lastApiStatus": Self.clampedNonEmpty(lastApiStatus, fallback: "healthy", maxLength: 120),
        ]
    }

    private static func clampedNonEmpty(_ value: String, fallback: String, maxLength: Int) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let effective = trimmed.isEmpty ? fallback : trimmed
        return String(effective.prefix(maxLength))
    }
}

/// Captures timing and line metadata for a watched/notified train once it reaches its arrival timestamp.
struct WatchedTrainFeedbackContext: Equatable, Codable, Identifiable, Sendable {
    let id: String
    let boardingStationName: String
    let lineLabel: String
    let headsign: String
    let tripID: String
    let vehicleID: String
    let scheduledArrivalTimeMs: Int64
    let predictedArrivalTimeMs: Int64
    let expectedArrivalTimeMs: Int64
    let promptedAtTimeMs: Int64
    let isRealtimePredicted: Bool

    var expectedArrivalDate: Date {
        Date(timeIntervalSince1970: TimeInterval(expectedArrivalTimeMs) / 1_000)
    }

    var formattedExpectedTime: String {
        expectedArrivalDate.formatted(date: .omitted, time: .shortened)
    }

    var displayStationName: String {
        if let pair = TransitStation.stationPair(id: boardingStationName) {
            return pair.name
        }
        return boardingStationName
    }

    var summaryLine: String {
        let modeLabel = isRealtimePredicted ? "Live GPS" : "Scheduled"
        return "\(displayStationName) · Expected \(formattedExpectedTime) (\(modeLabel))"
    }

    func toFirestoreMap() -> [String: Any] {
        let station = displayStationName.trimmingCharacters(in: .whitespacesAndNewlines)
        let line = lineLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        return [
            "boardingStationName": String((station.isEmpty ? "Unknown Station" : station).prefix(80)),
            "lineLabel": String((line.isEmpty ? "Link" : line).prefix(32)),
            "headsign": String(headsign.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)),
            "tripID": String(tripID.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)),
            "vehicleID": String(vehicleID.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40)),
            "scheduledArrivalTimeMs": max(0, scheduledArrivalTimeMs),
            "predictedArrivalTimeMs": max(0, predictedArrivalTimeMs),
            "expectedArrivalTimeMs": max(0, expectedArrivalTimeMs),
            "promptedAtTimeMs": max(0, promptedAtTimeMs),
            "isRealtimePredicted": isRealtimePredicted,
        ]
    }
}

/// Presentation draft passed when opening the unified `FeedbackSheetView`.
struct FeedbackDraftContext: Identifiable, Equatable, Sendable {
    let id: UUID
    var initialCategory: FeedbackCategory
    var initialTopic: String?
    var initialMessage: String
    var entryPoint: FeedbackEntryPoint
    var accuracyRating: ArrivalAccuracyRating?
    var watchedTrain: WatchedTrainFeedbackContext?

    init(
        id: UUID = UUID(),
        initialCategory: FeedbackCategory = .bug,
        initialTopic: String? = nil,
        initialMessage: String = "",
        entryPoint: FeedbackEntryPoint = .settingsCard,
        accuracyRating: ArrivalAccuracyRating? = nil,
        watchedTrain: WatchedTrainFeedbackContext? = nil
    ) {
        self.id = id
        self.initialCategory = initialCategory
        self.initialTopic = initialTopic
        self.initialMessage = initialMessage
        self.entryPoint = entryPoint
        self.accuracyRating = accuracyRating
        self.watchedTrain = watchedTrain
    }
}

/// Validated submission payload serialized directly to Firestore `feedback/{autoId}`.
struct FeedbackSubmissionPayload: Equatable, Sendable {
    static let maximumMessageLength = 2_000

    let uid: String
    let category: FeedbackCategory
    let topic: String
    let message: String
    let entryPoint: FeedbackEntryPoint
    let environment: AppDistributionEnvironment
    let includeDiagnostics: Bool
    let diagnostics: FeedbackDiagnosticsSnapshot?
    let accuracyRating: ArrivalAccuracyRating?
    let watchedTrain: WatchedTrainFeedbackContext?

    func toFirestoreFields(createdAtValue: Any) -> [String: Any] {
        let sanitizedTopic = String(
            (topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "General" : topic.trimmingCharacters(in: .whitespacesAndNewlines))
                .prefix(80)
        )
        let sanitizedMessage = String(
            message.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maximumMessageLength)
        )
        let shouldIncludeDiagnostics = includeDiagnostics && diagnostics != nil

        var fields: [String: Any] = [
            "uid": String(uid.trimmingCharacters(in: .whitespacesAndNewlines).prefix(128)),
            "category": category.rawValue,
            "topic": sanitizedTopic,
            "message": sanitizedMessage,
            "entryPoint": entryPoint.rawValue,
            "environment": environment.rawValue,
            "includeDiagnostics": shouldIncludeDiagnostics,
            "createdAt": createdAtValue,
        ]

        if let accuracyRating {
            fields["accuracyRating"] = accuracyRating.rawValue
        }

        if shouldIncludeDiagnostics, let diagnostics {
            fields["diagnostics"] = diagnostics.toFirestoreMap()
        }

        if let watchedTrain {
            fields["watchedTrain"] = watchedTrain.toFirestoreMap()
        }

        return fields
    }
}

/// An in-app message sent from the Soundly developer to a specific signed-in user
/// via Firestore (`users/{uid}/messages/{messageId}`).
nonisolated struct DeveloperReplyMessage: Identifiable, Equatable, Sendable {
    static let defaultSenderLabel = "From Marcus · Soundly"

    let id: String
    let title: String
    let body: String
    let badge: String?
    let senderLabel: String
    let quotedFeedback: String?
    let minBuildNumber: Int?
    let createdAt: Date
    let readAt: Date?

    /// Parses a Firestore document dictionary from `users/{uid}/messages/{id}`.
    static func from(id: String, firestoreData data: [String: Any]) -> DeveloperReplyMessage? {
        guard let rawTitle = data["title"] as? String,
              let rawBody = data["body"] as? String else {
            return nil
        }
        let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = rawBody.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !body.isEmpty else { return nil }

        let badge = (data["badge"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedBadge = (badge?.isEmpty == false) ? badge : nil

        let rawSender = (data["senderLabel"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let senderLabel = (rawSender?.isEmpty == false) ? rawSender! : defaultSenderLabel

        let rawQuote = (data["quotedFeedback"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let quotedFeedback = (rawQuote?.isEmpty == false) ? rawQuote : nil

        let minBuildNumber: Int? = {
            if let intVal = data["minBuildNumber"] as? Int {
                return intVal
            }
            if let numVal = data["minBuildNumber"] as? NSNumber {
                return numVal.intValue
            }
            return nil
        }()

        let createdAt = Self.extractDate(from: data["createdAt"]) ?? Date.distantPast
        let readAt = Self.extractDate(from: data["readAt"])

        return DeveloperReplyMessage(
            id: id,
            title: title,
            body: body,
            badge: resolvedBadge,
            senderLabel: senderLabel,
            quotedFeedback: quotedFeedback,
            minBuildNumber: minBuildNumber,
            createdAt: createdAt,
            readAt: readAt
        )
    }

    /// Returns `true` when this reply is unread both remotely and locally, and matches the running build floor.
    func isEligibleToDisplay(currentBuildNumber: Int, locallyReadIDs: Set<String>) -> Bool {
        guard readAt == nil else { return false }
        guard !locallyReadIDs.contains(id) else { return false }
        if let minBuildNumber, currentBuildNumber < minBuildNumber {
            return false
        }
        return true
    }

    /// Numeric build number read from `CFBundleVersion` (defaults to `0` if non-numeric).
    static var currentAppBuildNumber: Int {
        let raw = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        return Int(raw.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    private static func extractDate(from value: Any?) -> Date? {
        if let date = value as? Date {
            return date
        }
        // Avoid importing FirebaseFirestore in pure model layer by checking `dateValue()` selector dynamically.
        if let obj = value as? NSObject {
            let selector = NSSelectorFromString("dateValue")
            if obj.responds(to: selector),
               let result = obj.perform(selector)?.takeUnretainedValue() as? Date {
                return result
            }
        }
        return nil
    }
}

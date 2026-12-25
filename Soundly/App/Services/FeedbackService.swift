import FirebaseCore
import FirebaseFirestore
#if canImport(FirebaseCrashlytics)
import FirebaseCrashlytics
#endif
import Foundation
import Observation
import UIKit

extension Notification.Name {
    static let soundlyDeviceDidShake = Notification.Name("soundlyDeviceDidShakeNotification")
}

extension UIWindow {
    open override func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        super.motionEnded(motion, with: event)
        if motion == .motionShake {
            NotificationCenter.default.post(name: .soundlyDeviceDidShake, object: nil)
        }
    }
}

/// Coordinates user feedback & bug report submission, TestFlight shake/screenshot prompts,
/// and latest API health breadcrumbs for auto-attached privacy-safe diagnostics.
@MainActor
@Observable
final class FeedbackService {
    static let shared = FeedbackService()
    static let captureBannerVisibleSeconds: TimeInterval = 7
    static let minimumCapturePromptCooldownSeconds: TimeInterval = 12

    /// Active modal composer draft presented from `ContentView`.
    var presentedDraft: FeedbackDraftContext?

    /// Non-intrusive floating prompt shown when the user shakes the phone or takes a screenshot.
    private(set) var activeCaptureBannerEntryPoint: FeedbackEntryPoint?

    /// Short-lived confirmation toast shown after a 1-tap arrival accuracy rating or feedback send.
    private(set) var confirmationToastMessage: String?

    /// Tracks the latest Home arrivals network status so diagnostic reports reflect real feed health.
    private(set) var lastApiStatus: String = "ok"

    /// Submission in-flight indicator.
    private(set) var isSubmitting = false

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let environment: AppDistributionEnvironment
    @ObservationIgnored private let submitHandler: ((FeedbackSubmissionPayload) async throws -> Void)?
    @ObservationIgnored private var bannerAutoDismissTask: Task<Void, Never>?
    @ObservationIgnored private var toastAutoDismissTask: Task<Void, Never>?
    @ObservationIgnored private var lastCapturePromptShownAt: Date = .distantPast
    @ObservationIgnored private var notificationObservers: [NSObjectProtocol] = []

    init(
        defaults: UserDefaults = SharedStore.defaults,
        environment: AppDistributionEnvironment = .current,
        observeSystemEvents: Bool = true,
        submitHandler: ((FeedbackSubmissionPayload) async throws -> Void)? = nil
    ) {
        self.defaults = defaults
        self.environment = environment
        self.submitHandler = submitHandler

        if observeSystemEvents {
            registerSystemCaptureObservers()
        }
    }

    nonisolated deinit {}

    // MARK: - Preferences

    /// Defaults to `true` on TestFlight and Debug builds (and `false` on App Store builds unless opted in).
    var isShakeAndScreenshotPromptEnabled: Bool {
        get {
            if defaults.object(forKey: SharedStore.shakeAndScreenshotFeedbackEnabledKey) != nil {
                return defaults.bool(forKey: SharedStore.shakeAndScreenshotFeedbackEnabledKey)
            }
            return environment.isBetaOrDebug
        }
        set {
            defaults.set(newValue, forKey: SharedStore.shakeAndScreenshotFeedbackEnabledKey)
            if !newValue {
                dismissCaptureBanner()
            }
        }
    }

    // MARK: - API Breadcrumbs

    func recordApiHealthy() {
        lastApiStatus = "ok (live)"
    }

    func recordApiStaleFallback(reason: String) {
        let compact = String(reason.trimmingCharacters(in: .whitespacesAndNewlines).prefix(90))
        lastApiStatus = compact.isEmpty ? "stale_fallback" : "stale_fallback: \(compact)"
        logCrashlyticsBreadcrumb("Transit API stale fallback: \(compact)")
    }

    func recordApiError(_ message: String) {
        let compact = String(message.trimmingCharacters(in: .whitespacesAndNewlines).prefix(90))
        lastApiStatus = compact.isEmpty ? "error" : "error: \(compact)"
        logCrashlyticsBreadcrumb("Transit API error: \(compact)")
    }

    // MARK: - Presentation & Triggers

    @ObservationIgnored private var deferredDraftAfterSignIn: FeedbackDraftContext?

    private static func hasActiveModalPresentation() -> Bool {
        let activeScenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }
        guard let window = activeScenes.flatMap(\.windows).first(where: \.isKeyWindow)
            ?? activeScenes.flatMap(\.windows).first else {
            return false
        }
        return window.rootViewController?.presentedViewController != nil
    }

    func deferDraftForSignIn(_ draft: FeedbackDraftContext) {
        deferredDraftAfterSignIn = draft
    }

    func restoreDeferredDraftAfterSignInIfPresent() {
        guard let pending = deferredDraftAfterSignIn else { return }
        deferredDraftAfterSignIn = nil
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(380))
            guard let self, self.presentedDraft == nil, !Self.hasActiveModalPresentation() else { return }
            self.presentedDraft = pending
        }
    }

    func presentFeedbackSheet(
        category: FeedbackCategory = .bug,
        topic: String? = nil,
        initialMessage: String = "",
        entryPoint: FeedbackEntryPoint = .settingsCard,
        accuracyRating: ArrivalAccuracyRating? = nil,
        watchedTrain: WatchedTrainFeedbackContext? = nil
    ) {
        dismissCaptureBanner()
        let nextDraft = FeedbackDraftContext(
            initialCategory: category,
            initialTopic: topic,
            initialMessage: initialMessage,
            entryPoint: entryPoint,
            accuracyRating: accuracyRating,
            watchedTrain: watchedTrain
        )
        if Self.hasActiveModalPresentation() {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(360))
                guard let self, !Self.hasActiveModalPresentation() else { return }
                self.presentedDraft = nextDraft
            }
        } else {
            presentedDraft = nextDraft
        }
    }

    func handleCaptureTrigger(
        entryPoint: FeedbackEntryPoint,
        now: Date = .now,
        autoDismiss: Bool = true
    ) {
        guard isShakeAndScreenshotPromptEnabled else { return }
        guard presentedDraft == nil else { return }
        if autoDismiss && Self.hasActiveModalPresentation() {
            return
        }
        guard now.timeIntervalSince(lastCapturePromptShownAt) >= Self.minimumCapturePromptCooldownSeconds else {
            return
        }

        lastCapturePromptShownAt = now
        activeCaptureBannerEntryPoint = entryPoint
        HapticFeedback.playImpact(style: .light)

        bannerAutoDismissTask?.cancel()
        if autoDismiss {
            bannerAutoDismissTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(Self.captureBannerVisibleSeconds * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self?.dismissCaptureBanner()
            }
        }
    }

    func dismissCaptureBanner() {
        bannerAutoDismissTask?.cancel()
        bannerAutoDismissTask = nil
        activeCaptureBannerEntryPoint = nil
    }

    func showConfirmationToast(_ message: String) {
        confirmationToastMessage = message
        toastAutoDismissTask?.cancel()
        toastAutoDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_200_000_000)
            guard !Task.isCancelled else { return }
            self?.confirmationToastMessage = nil
        }
    }

    // MARK: - Submission

    func submit(
        uid: String,
        category: FeedbackCategory,
        topic: String,
        message: String,
        entryPoint: FeedbackEntryPoint,
        includeDiagnostics: Bool,
        isPro: Bool,
        accuracyRating: ArrivalAccuracyRating? = nil,
        watchedTrain: WatchedTrainFeedbackContext? = nil
    ) async throws {
        let trimmedUID = uid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUID.isEmpty else {
            throw FeedbackSubmissionError.unauthenticated
        }

        let trimmedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if category != .arrivalAccuracy && trimmedMessage.isEmpty {
            throw FeedbackSubmissionError.emptyMessage
        }

        let diagnosticsSnapshot = includeDiagnostics
            ? FeedbackDiagnosticsSnapshot.capture(
                isPro: isPro,
                lastApiStatus: lastApiStatus,
                defaults: defaults
            )
            : nil

        let payload = FeedbackSubmissionPayload(
            uid: trimmedUID,
            category: category,
            topic: topic,
            message: trimmedMessage,
            entryPoint: entryPoint,
            environment: environment,
            includeDiagnostics: includeDiagnostics,
            diagnostics: diagnosticsSnapshot,
            accuracyRating: accuracyRating,
            watchedTrain: watchedTrain
        )

        isSubmitting = true
        defer { isSubmitting = false }

        if let submitHandler {
            try await submitHandler(payload)
        } else {
            guard FirebaseApp.app() != nil else {
                throw FeedbackSubmissionError.backendUnavailable
            }
            let db = Firestore.firestore()
            let fields = payload.toFirestoreFields(createdAtValue: FieldValue.serverTimestamp())
            _ = try await db.collection("feedback").addDocument(data: fields)
        }

        AppAnalytics.logFeedbackSubmitted(
            category: category.rawValue,
            entryPoint: entryPoint.rawValue,
            accuracyRating: accuracyRating?.rawValue
        )
        logCrashlyticsBreadcrumb(
            "Feedback submitted [\(category.rawValue)] via \(entryPoint.rawValue) (\(topic))"
        )
    }

    // MARK: - Private Helpers

    private func registerSystemCaptureObservers() {
        let center = NotificationCenter.default

        let shakeObserver = center.addObserver(
            forName: .soundlyDeviceDidShake,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                self.handleCaptureTrigger(entryPoint: .shakeBanner)
            }
        }

        let screenshotObserver = center.addObserver(
            forName: UIApplication.userDidTakeScreenshotNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                self.handleCaptureTrigger(entryPoint: .screenshotBanner)
            }
        }

        notificationObservers = [shakeObserver, screenshotObserver]
    }

    private func logCrashlyticsBreadcrumb(_ message: String) {
        #if canImport(FirebaseCrashlytics)
        if FirebaseApp.app() != nil {
            Crashlytics.crashlytics().log(message)
        }
        #endif
    }
}

enum FeedbackSubmissionError: LocalizedError, Equatable {
    case unauthenticated
    case emptyMessage
    case backendUnavailable

    var errorDescription: String? {
        switch self {
        case .unauthenticated:
            return "Please sign in before sending feedback."
        case .emptyMessage:
            return "Please add a short note describing what happened."
        case .backendUnavailable:
            return "Feedback service isn't available right now. Please try again in a moment."
        }
    }
}

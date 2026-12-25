import AuthenticationServices
import FirebaseAuth
import FirebaseCore
import Foundation
import GoogleSignIn
import Observation
import UIKit
#if canImport(WidgetKit)
import WidgetKit
#endif

enum AuthProviderKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case apple = "apple.com"
    case google = "google.com"
    case password = "password"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .apple:
            return "Apple"
        case .google:
            return "Google"
        case .password:
            return "Email & Password"
        }
    }

    var systemImage: String {
        switch self {
        case .apple:
            return "apple.logo"
        case .google:
            return "globe"
        case .password:
            return "envelope.fill"
        }
    }
}

struct AuthUser: Equatable, Sendable {
    let uid: String
    let email: String
    let displayName: String
    let photoURLString: String
    let isEmailVerified: Bool
    let providerIDs: [String]

    init(
        uid: String,
        email: String,
        displayName: String,
        photoURLString: String = "",
        isEmailVerified: Bool,
        providerIDs: [String] = [AuthProviderKind.password.rawValue]
    ) {
        self.uid = uid
        self.email = email
        self.displayName = displayName
        self.photoURLString = photoURLString
        self.isEmailVerified = isEmailVerified
        self.providerIDs = providerIDs
    }

    var photoURL: URL? {
        guard !photoURLString.isEmpty else { return nil }
        return URL(string: photoURLString)
    }

    var usesPasswordAuth: Bool {
        providerIDs.contains(AuthProviderKind.password.rawValue)
    }

    var usesGoogleAuth: Bool {
        providerIDs.contains(AuthProviderKind.google.rawValue)
    }

    var usesAppleAuth: Bool {
        providerIDs.contains(AuthProviderKind.apple.rawValue)
    }

    var connectedProviders: [AuthProviderKind] {
        AuthProviderKind.allCases.filter { providerIDs.contains($0.rawValue) }
    }

    var providerSummary: String {
        let names = connectedProviders.map(\.displayName)
        return names.isEmpty ? "Account" : names.joined(separator: " • ")
    }

    var initials: String {
        let source = !displayName.isEmpty ? displayName : (email.isEmpty ? "Soundly Rider" : email)
        let parts = source
            .split(whereSeparator: { $0 == " " || $0 == "." || $0 == "_" || $0 == "@" })
            .prefix(2)
        let letters = parts.compactMap { $0.first.map(String.init) }.joined().uppercased()
        return letters.isEmpty ? "S" : letters
    }
}

enum AuthSessionState: Equatable {
    case initializing
    case signedOut
    case guest
    case signedIn(AuthUser)
}

@MainActor
@Observable
final class AuthManager {
    private(set) var sessionState: AuthSessionState = .initializing
    private(set) var isSubmitting = false
    private(set) var activeSocialProvider: AuthProviderKind?
    var isPresentingSignInSheet = false
    var errorMessage: String?
    var statusMessage: String?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let forceAuthGateOnLaunch: Bool
    @ObservationIgnored private nonisolated(unsafe) var authStateHandle: AuthStateDidChangeListenerHandle?
    private var appleCoordinator: AppleSignInCoordinator?

    var currentUser: AuthUser? {
        if case .signedIn(let user) = sessionState {
            return user
        }
        return nil
    }

    var isAuthenticated: Bool {
        currentUser != nil
    }

    var isGuest: Bool {
        if case .guest = sessionState {
            return true
        }
        return false
    }

    var hasActiveSession: Bool {
        isAuthenticated || isGuest
    }

    /// Local storage scope UID for the active signed-in user or on-device guest session (`nil` when signed out).
    var activeLocalScopeUID: String? {
        if let uid = currentUser?.uid {
            return uid
        }
        if isGuest {
            return SharedStore.guestSessionUID
        }
        return nil
    }

    init(
        defaults: UserDefaults = SharedStore.defaults,
        launchArguments: [String] = ProcessInfo.processInfo.arguments
    ) {
        self.defaults = defaults
        let forceAuthGate = launchArguments.contains("-SoundlyForceAuthGate")
        self.forceAuthGateOnLaunch = forceAuthGate

        if forceAuthGate {
            SharedStore.deactivateGuestSession(preserveGuestCache: true, in: defaults)
        }

        guard FirebaseApp.app() != nil else {
            if !forceAuthGate && SharedStore.isGuestSessionActive(in: defaults) {
                SharedStore.activateGuestSession(in: defaults)
                sessionState = .guest
            } else {
                sessionState = .signedOut
            }
            return
        }

        if forceAuthGate {
            sessionState = .signedOut
            return
        }

        // Firebase restores the persisted user synchronously; resolve the session immediately so
        // returning users skip the "initializing" splash and land directly in the app.
        applyFirebaseUser(Auth.auth().currentUser)

        authStateHandle = Auth.auth().addStateDidChangeListener { [weak self] _, firebaseUser in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.applyFirebaseUser(firebaseUser)
            }
        }
    }

    nonisolated deinit {
        if let handle = authStateHandle, FirebaseApp.app() != nil {
            Auth.auth().removeStateDidChangeListener(handle)
        }
    }

    func clearMessages() {
        errorMessage = nil
        statusMessage = nil
    }

    @discardableResult
    func handleOpenURL(_ url: URL) -> Bool {
        GIDSignIn.sharedInstance.handle(url)
    }

    // MARK: - Guest Mode (On-Device Session)

    func continueAsGuest() {
        clearMessages()
        isPresentingSignInSheet = false
        SharedStore.activateGuestSession(in: defaults)
        sessionState = .guest
        reloadWidgetTimelines()
        AppAnalytics.logAuthEvent("continue_as_guest")
        HapticFeedback.playImpact(style: .light)
    }

    func presentSignInSheet() {
        clearMessages()
        isPresentingSignInSheet = true
    }

    func exitGuestSession(clearGuestData: Bool = false) {
        clearMessages()
        isPresentingSignInSheet = false
        if clearGuestData {
            RideLocationTracker.shared.stopMonitoringAndDeactivate()
            RideStatsStore.shared.purgeStats(forUID: SharedStore.guestSessionUID)
        }
        SharedStore.deactivateGuestSession(preserveGuestCache: !clearGuestData, in: defaults)
        sessionState = .signedOut
        reloadWidgetTimelines()
        AppAnalytics.logAuthEvent(clearGuestData ? "guest_data_cleared" : "exit_guest")
    }

    // MARK: - Email & Password

    @discardableResult
    func signIn(email rawEmail: String, password: String) async -> Bool {
        clearMessages()

        let email = AuthInputValidator.normalizeEmail(rawEmail)
        if let emailError = AuthInputValidator.validateEmail(email) {
            errorMessage = emailError
            return false
        }
        if let passwordError = AuthInputValidator.validatePasswordForSignIn(password) {
            errorMessage = passwordError
            return false
        }

        guard FirebaseApp.app() != nil else {
            errorMessage = "Authentication service is not configured."
            return false
        }

        isSubmitting = true
        defer { isSubmitting = false }

        do {
            let result = try await Auth.auth().signIn(withEmail: email, password: password)
            applyFirebaseUser(result.user)
            AppAnalytics.logAuthEvent("sign_in_email")
            HapticFeedback.playNotification(type: .success)
            return true
        } catch {
            errorMessage = Self.friendlyMessage(for: error)
            HapticFeedback.playNotification(type: .error)
            return false
        }
    }

    @discardableResult
    func signUp(
        email rawEmail: String,
        password: String,
        confirmPassword: String,
        displayName rawDisplayName: String
    ) async -> Bool {
        clearMessages()

        let email = AuthInputValidator.normalizeEmail(rawEmail)
        let displayName = AuthInputValidator.normalizeDisplayName(rawDisplayName)

        if let emailError = AuthInputValidator.validateEmail(email) {
            errorMessage = emailError
            return false
        }
        if let passwordError = AuthInputValidator.validatePasswordForSignUp(password, confirmPassword: confirmPassword) {
            errorMessage = passwordError
            return false
        }

        guard FirebaseApp.app() != nil else {
            errorMessage = "Authentication service is not configured."
            return false
        }

        isSubmitting = true
        defer { isSubmitting = false }

        do {
            let result = try await Auth.auth().createUser(withEmail: email, password: password)
            if !displayName.isEmpty {
                let changeRequest = result.user.createProfileChangeRequest()
                changeRequest.displayName = displayName
                try await changeRequest.commitChanges()
            }
            applyFirebaseUser(Auth.auth().currentUser ?? result.user)
            AppAnalytics.logAuthEvent("sign_up_email")
            HapticFeedback.playNotification(type: .success)
            return true
        } catch {
            errorMessage = Self.friendlyMessage(for: error)
            HapticFeedback.playNotification(type: .error)
            return false
        }
    }

    // MARK: - Google Sign-In

    @discardableResult
    func signInWithGoogle() async -> Bool {
        clearMessages()

        guard let clientID = FirebaseApp.app()?.options.clientID, !clientID.isEmpty else {
            errorMessage = "Google Sign-In is not configured yet (missing CLIENT_ID in GoogleService-Info.plist)."
            return false
        }
        guard let presentingVC = Self.topPresentingViewController() else {
            errorMessage = "Unable to present Google Sign-In right now."
            return false
        }

        isSubmitting = true
        activeSocialProvider = .google
        defer {
            isSubmitting = false
            activeSocialProvider = nil
        }

        do {
            let credential = try await obtainGoogleCredential(clientID: clientID, presentingVC: presentingVC)
            let authResult = try await Auth.auth().signIn(with: credential.firebaseCredential)

            if (authResult.user.displayName ?? "").isEmpty, !credential.profileName.isEmpty {
                let changeRequest = authResult.user.createProfileChangeRequest()
                changeRequest.displayName = AuthInputValidator.normalizeDisplayName(credential.profileName)
                try? await changeRequest.commitChanges()
            }

            applyFirebaseUser(Auth.auth().currentUser ?? authResult.user)
            AppAnalytics.logAuthEvent("sign_in_google")
            HapticFeedback.playNotification(type: .success)
            return true
        } catch {
            if Self.isUserCancellation(error) {
                return false
            }
            errorMessage = Self.friendlyMessage(for: error)
            HapticFeedback.playNotification(type: .error)
            return false
        }
    }

    // MARK: - Sign in with Apple

    @discardableResult
    func signInWithApple() async -> Bool {
        clearMessages()

        guard FirebaseApp.app() != nil else {
            errorMessage = "Authentication service is not configured."
            return false
        }

        isSubmitting = true
        activeSocialProvider = .apple
        defer {
            isSubmitting = false
            activeSocialProvider = nil
        }

        do {
            let appleAuth = try await obtainAppleCredential()
            let authResult = try await Auth.auth().signIn(with: appleAuth.firebaseCredential)

            if (authResult.user.displayName ?? "").isEmpty, !appleAuth.formattedFullName.isEmpty {
                let changeRequest = authResult.user.createProfileChangeRequest()
                changeRequest.displayName = AuthInputValidator.normalizeDisplayName(appleAuth.formattedFullName)
                try? await changeRequest.commitChanges()
            }

            applyFirebaseUser(Auth.auth().currentUser ?? authResult.user)
            AppAnalytics.logAuthEvent("sign_in_apple")
            HapticFeedback.playNotification(type: .success)
            return true
        } catch {
            if Self.isUserCancellation(error) {
                return false
            }
            errorMessage = Self.friendlyMessage(for: error)
            HapticFeedback.playNotification(type: .error)
            return false
        }
    }

    // MARK: - Password Reset, Verification & Profile Management

    @discardableResult
    func sendPasswordReset(email rawEmail: String) async -> Bool {
        clearMessages()

        let email = AuthInputValidator.normalizeEmail(rawEmail)
        if let emailError = AuthInputValidator.validateEmail(email) {
            errorMessage = emailError
            return false
        }

        guard FirebaseApp.app() != nil else {
            errorMessage = "Authentication service is not configured."
            return false
        }

        isSubmitting = true
        defer { isSubmitting = false }

        do {
            try await Auth.auth().sendPasswordReset(withEmail: email)
            statusMessage = "If an account exists for \(email), a password reset link has been sent."
            AppAnalytics.logAuthEvent("password_reset_requested")
            HapticFeedback.playNotification(type: .success)
            return true
        } catch {
            errorMessage = Self.friendlyMessage(for: error)
            return false
        }
    }

    @discardableResult
    func sendEmailVerification() async -> Bool {
        clearMessages()
        guard FirebaseApp.app() != nil, let user = Auth.auth().currentUser else {
            errorMessage = "You must be signed in to verify your email."
            return false
        }

        isSubmitting = true
        defer { isSubmitting = false }

        do {
            try await user.sendEmailVerification()
            statusMessage = "Verification email sent to \(user.email ?? "your email")."
            return true
        } catch {
            errorMessage = Self.friendlyMessage(for: error)
            return false
        }
    }

    func reloadCurrentUser() async {
        guard FirebaseApp.app() != nil, let user = Auth.auth().currentUser else { return }
        try? await user.reload()
        applyFirebaseUser(Auth.auth().currentUser)
    }

    @discardableResult
    func updateDisplayName(_ rawName: String) async -> Bool {
        clearMessages()
        let normalizedName = AuthInputValidator.normalizeDisplayName(rawName)

        guard FirebaseApp.app() != nil, let user = Auth.auth().currentUser else {
            errorMessage = "You must be signed in to update your profile."
            return false
        }

        isSubmitting = true
        defer { isSubmitting = false }

        do {
            let changeRequest = user.createProfileChangeRequest()
            changeRequest.displayName = normalizedName
            try await changeRequest.commitChanges()
            applyFirebaseUser(Auth.auth().currentUser)
            statusMessage = "Display name updated."
            return true
        } catch {
            errorMessage = Self.friendlyMessage(for: error)
            return false
        }
    }

    @discardableResult
    func updatePassword(
        currentPassword: String,
        newPassword: String,
        confirmPassword: String
    ) async -> Bool {
        clearMessages()

        if let currentError = AuthInputValidator.validatePasswordForSignIn(currentPassword) {
            errorMessage = currentError
            return false
        }
        if let newError = AuthInputValidator.validatePasswordForSignUp(newPassword, confirmPassword: confirmPassword) {
            errorMessage = newError
            return false
        }

        guard FirebaseApp.app() != nil,
              let user = Auth.auth().currentUser,
              let email = user.email, !email.isEmpty else {
            errorMessage = "Password change is only available for email/password accounts."
            return false
        }

        isSubmitting = true
        defer { isSubmitting = false }

        do {
            let credential = EmailAuthProvider.credential(withEmail: email, password: currentPassword)
            _ = try await user.reauthenticate(with: credential)
            try await user.updatePassword(to: newPassword)
            statusMessage = "Your password has been updated."
            AppAnalytics.logAuthEvent("password_changed")
            HapticFeedback.playNotification(type: .success)
            return true
        } catch {
            errorMessage = Self.friendlyMessage(for: error)
            HapticFeedback.playNotification(type: .error)
            return false
        }
    }

    @discardableResult
    func signOut() -> Bool {
        clearMessages()
        isPresentingSignInSheet = false
        guard FirebaseApp.app() != nil else {
            SharedStore.deactivateGuestSession(preserveGuestCache: true, in: defaults)
            SharedStore.deactivateUserSession(in: defaults)
            sessionState = .signedOut
            reloadWidgetTimelines()
            return true
        }

        do {
            GIDSignIn.sharedInstance.signOut()
            SharedStore.deactivateGuestSession(preserveGuestCache: true, in: defaults)
            SharedStore.deactivateUserSession(in: defaults)
            try Auth.auth().signOut()
            sessionState = .signedOut
            reloadWidgetTimelines()
            AppAnalytics.logAuthEvent("sign_out")
            return true
        } catch {
            errorMessage = Self.friendlyMessage(for: error)
            return false
        }
    }

    @discardableResult
    func deleteAccount(
        currentPassword: String = "",
        beforeAuthDelete: () async throws -> Void
    ) async -> Bool {
        clearMessages()

        guard FirebaseApp.app() != nil,
              let firebaseUser = Auth.auth().currentUser,
              let mappedUser = currentUser else {
            errorMessage = "You must be signed in to delete your account."
            return false
        }

        if mappedUser.usesPasswordAuth {
            if let passwordError = AuthInputValidator.validatePasswordForSignIn(currentPassword) {
                errorMessage = passwordError
                return false
            }
        }

        isSubmitting = true
        defer { isSubmitting = false }

        do {
            let reauthCredential = try await reauthenticationCredential(
                for: mappedUser,
                currentPassword: currentPassword
            )
            _ = try await firebaseUser.reauthenticate(with: reauthCredential)
            try await beforeAuthDelete()
            try await firebaseUser.delete()
            GIDSignIn.sharedInstance.signOut()
            RideLocationTracker.shared.stopMonitoringAndDeactivate()
            RideStatsStore.shared.purgeStats(forUID: mappedUser.uid)
            SharedStore.deactivateGuestSession(preserveGuestCache: false, in: defaults)
            SharedStore.purgeUserScope(uid: mappedUser.uid, in: defaults)
            sessionState = .signedOut
            reloadWidgetTimelines()
            AppAnalytics.logAuthEvent("account_deleted")
            HapticFeedback.playNotification(type: .success)
            return true
        } catch {
            if Self.isUserCancellation(error) {
                return false
            }
            errorMessage = Self.friendlyMessage(for: error)
            HapticFeedback.playNotification(type: .error)
            return false
        }
    }

    // MARK: - Private Helpers

    private func reauthenticationCredential(
        for user: AuthUser,
        currentPassword: String
    ) async throws -> AuthCredential {
        if user.usesPasswordAuth, !user.email.isEmpty {
            return EmailAuthProvider.credential(withEmail: user.email, password: currentPassword)
        }

        if user.usesGoogleAuth {
            guard let clientID = FirebaseApp.app()?.options.clientID,
                  let presentingVC = Self.topPresentingViewController() else {
                throw NSError(
                    domain: "SoundlyAuth",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: "Unable to present Google confirmation."]
                )
            }
            return try await obtainGoogleCredential(clientID: clientID, presentingVC: presentingVC).firebaseCredential
        }

        if user.usesAppleAuth {
            return try await obtainAppleCredential().firebaseCredential
        }

        throw NSError(
            domain: "SoundlyAuth",
            code: -2,
            userInfo: [NSLocalizedDescriptionKey: "Please sign out and sign in again to delete this account."]
        )
    }

    private func obtainGoogleCredential(
        clientID: String,
        presentingVC: UIViewController
    ) async throws -> (firebaseCredential: AuthCredential, profileName: String) {
        GIDSignIn.sharedInstance.configuration = GIDConfiguration(clientID: clientID)
        let result = try await GIDSignIn.sharedInstance.signIn(withPresenting: presentingVC)
        guard let idToken = result.user.idToken?.tokenString else {
            throw NSError(
                domain: "SoundlyAuth",
                code: -3,
                userInfo: [NSLocalizedDescriptionKey: "Google Sign-In did not return an ID token."]
            )
        }
        let accessToken = result.user.accessToken.tokenString
        let credential = GoogleAuthProvider.credential(withIDToken: idToken, accessToken: accessToken)
        return (credential, result.user.profile?.name ?? "")
    }

    private func obtainAppleCredential() async throws -> (firebaseCredential: AuthCredential, formattedFullName: String) {
        let rawNonce = AuthNonceGenerator.randomNonceString()
        let coordinator = AppleSignInCoordinator(hashedNonce: AuthNonceGenerator.sha256(rawNonce))
        self.appleCoordinator = coordinator
        defer { self.appleCoordinator = nil }

        let appleIDCredential = try await coordinator.authorize()
        guard let tokenData = appleIDCredential.identityToken,
              let idTokenString = String(data: tokenData, encoding: .utf8) else {
            throw NSError(
                domain: "SoundlyAuth",
                code: -4,
                userInfo: [NSLocalizedDescriptionKey: "Sign in with Apple did not return a valid identity token."]
            )
        }

        var fullNameText = ""
        if let fullName = appleIDCredential.fullName {
            let formatter = PersonNameComponentsFormatter()
            fullNameText = formatter.string(from: fullName).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let credential = OAuthProvider.appleCredential(
            withIDToken: idTokenString,
            rawNonce: rawNonce,
            fullName: appleIDCredential.fullName
        )
        return (credential, fullNameText)
    }

    private func applyFirebaseUser(_ firebaseUser: User?) {
        guard let firebaseUser else {
            if !forceAuthGateOnLaunch && SharedStore.isGuestSessionActive(in: defaults) {
                SharedStore.activateGuestSession(in: defaults)
                sessionState = .guest
                return
            }
            if SharedStore.hasActiveSignedInUser(in: defaults) {
                SharedStore.deactivateUserSession(in: defaults)
                reloadWidgetTimelines()
            }
            sessionState = .signedOut
            return
        }

        isPresentingSignInSheet = false

        let providerEmail = firebaseUser.providerData.compactMap(\.email).first(where: { !$0.isEmpty })
        let resolvedEmail = (firebaseUser.email ?? providerEmail ?? "").lowercased()
        let providerName = firebaseUser.providerData.compactMap(\.displayName).first(where: { !$0.isEmpty })
        let resolvedName = AuthInputValidator.normalizeDisplayName(firebaseUser.displayName ?? providerName ?? "")
        let providerPhoto = firebaseUser.providerData.compactMap { $0.photoURL?.absoluteString }.first(where: { !$0.isEmpty })
        let resolvedPhoto = firebaseUser.photoURL?.absoluteString ?? providerPhoto ?? ""
        let providerIDs = firebaseUser.providerData.map(\.providerID)

        let mapped = AuthUser(
            uid: firebaseUser.uid,
            email: resolvedEmail,
            displayName: resolvedName,
            photoURLString: resolvedPhoto,
            isEmailVerified: firebaseUser.isEmailVerified || providerIDs.contains(AuthProviderKind.apple.rawValue) || providerIDs.contains(AuthProviderKind.google.rawValue),
            providerIDs: providerIDs.isEmpty ? [AuthProviderKind.password.rawValue] : providerIDs
        )

        // If the rider was exploring in Guest Mode and signs into a brand-new account on this device,
        // carry their selected station, saved routes, preferences, and Ride Stats into their new UID scope
        // before cleaning up the temporary guest scope.
        if isGuest || SharedStore.isGuestSessionActive(in: defaults) {
            let migrated = SharedStore.migrateGuestScopeToSignedInUserIfUninitialized(
                targetUID: mapped.uid,
                in: defaults
            )
            if migrated {
                RideStatsStore.shared.migrateGuestStatsToSignedInUser(targetUID: mapped.uid)
            } else {
                RideStatsStore.shared.purgeStats(forUID: SharedStore.guestSessionUID)
            }
            SharedStore.deactivateGuestSession(preserveGuestCache: false, in: defaults)
        }

        // Activate `mapped.uid`'s isolated local scope BEFORE flipping `sessionState` to `.signedIn`,
        // ensuring `ContentView` never initializes `@AppStorage` or `@State` with another account's data.
        SharedStore.activateUserSession(uid: mapped.uid, in: defaults)
        sessionState = .signedIn(mapped)
    }

    private func reloadWidgetTimelines() {
        SharedStore.reloadAllTransitWidgets()
    }

    private static func topPresentingViewController() -> UIViewController? {
        let activeScenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }

        guard let window = activeScenes
            .flatMap(\.windows)
            .first(where: \.isKeyWindow) ?? activeScenes.flatMap(\.windows).first,
              var topController = window.rootViewController else {
            return nil
        }

        while let presented = topController.presentedViewController {
            topController = presented
        }
        return topController
    }

    private static func isUserCancellation(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == ASAuthorizationError.errorDomain,
           nsError.code == ASAuthorizationError.canceled.rawValue {
            return true
        }
        if nsError.domain == kGIDSignInErrorDomain,
           nsError.code == GIDSignInError.canceled.rawValue {
            return true
        }
        return false
    }

    static func friendlyMessage(for error: Error) -> String {
        let nsError = error as NSError
        if nsError.domain == AuthErrorDomain,
           let code = AuthErrorCode(rawValue: nsError.code) {
            switch code {
            case .invalidEmail:
                return "Enter a valid email address."
            case .wrongPassword, .invalidCredential, .userNotFound:
                return "Incorrect email or password."
            case .emailAlreadyInUse, .accountExistsWithDifferentCredential:
                return "An account with this email already exists. Try signing in with your original method."
            case .weakPassword:
                return "Choose a stronger password (at least 8 characters)."
            case .userDisabled:
                return "This account has been disabled."
            case .tooManyRequests:
                return "Too many attempts. Wait a moment and try again."
            case .networkError:
                return "Network connection failed. Check your internet connection and try again."
            case .requiresRecentLogin:
                return "Please sign in again before making this security change."
            default:
                break
            }
        }
        return error.localizedDescription
    }
}

@MainActor
private final class AppleSignInCoordinator: NSObject, ASAuthorizationControllerDelegate, ASAuthorizationControllerPresentationContextProviding {
    private let hashedNonce: String
    private var continuation: CheckedContinuation<ASAuthorizationAppleIDCredential, Error>?

    init(hashedNonce: String) {
        self.hashedNonce = hashedNonce
    }

    nonisolated deinit {}

    func authorize() async throws -> ASAuthorizationAppleIDCredential {
        let provider = ASAuthorizationAppleIDProvider()
        let request = provider.createRequest()
        request.requestedScopes = [.fullName, .email]
        request.nonce = hashedNonce

        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self

        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            controller.performRequests()
        }
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let keyWindow = scenes.flatMap(\.windows).first(where: \.isKeyWindow) {
            return keyWindow
        }
        if let scene = scenes.first {
            return UIWindow(windowScene: scene)
        }
        return ASPresentationAnchor()
    }

    func authorizationController(
        controller: ASAuthorizationController,
        didCompleteWithAuthorization authorization: ASAuthorization
    ) {
        guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential else {
            continuation?.resume(throwing: NSError(
                domain: "SoundlyAuth",
                code: -5,
                userInfo: [NSLocalizedDescriptionKey: "Unexpected credential returned from Apple."]
            ))
            continuation = nil
            return
        }
        continuation?.resume(returning: credential)
        continuation = nil
    }

    func authorizationController(
        controller: ASAuthorizationController,
        didCompleteWithError error: Error
    ) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
}

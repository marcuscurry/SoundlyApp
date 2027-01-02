import FirebaseCore
import FirebaseFirestore
import Foundation
import Observation
import os
import PhotosUI
import SwiftUI
#if canImport(WidgetKit)
import WidgetKit
#endif

enum AvatarImportError: LocalizedError, Equatable {
    case unreadableAsset
    case compressionFailed

    var errorDescription: String? {
        switch self {
        case .unreadableAsset:
            return "Couldn't load the selected photo from your library. Please try another image."
        case .compressionFailed:
            return "Couldn't process the selected image. Try choosing a standard photo."
        }
    }
}

enum CloudSyncState: Equatable {
    case idle
    case syncing
    case synced(Date)
    case error(String)

    var summaryText: String {
        switch self {
        case .idle:
            return "Ready to sync"
        case .syncing:
            return "Syncing..."
        case .synced(let date):
            return "Synced \(date.formatted(date: .omitted, time: .shortened))"
        case .error(let message):
            return message
        }
    }
}

/// Captures Tier 1 (Account-Owned Domain Data) and Tier 2 (Synced User Preferences) for `users/{uid}`.
///
/// Architecture notes:
/// - Profile pictures are stored separately in `users/{uid}/media/avatar` (and per-UID disk cache) so
///   `users/{uid}` stays `< 1 KB` on every preference or route sync.
/// - Tier 3 device-only settings (`selectedAppIcon`, `widgetTrainStyle`, `hapticsEnabled`, and on-device
///   Ride Stats) stay on the physical device and are never overwritten by cloud snapshots.
struct UserPreferencesSnapshot: Equatable, Sendable {
    static let allowedTransitMethods: Set<String> = ["1 Line", "2 Line", "All Rail"]
    static let allowedAppThemes: Set<String> = ["System", "Light", "Dark"]
    static let allowedDistanceUnits: Set<String> = ["miles", "kilometers"]
    static let allowedDepartureLeadMinutes: Set<Int> = Set(SharedStore.allowedDepartureLeadMinutes)
    static let allowedRefreshIntervals: Set<Int> = [0, 5, 10, 30, 60]
    static let allowedDismissDelays: Set<Int> = [0, 60, 120, 300, 600]
    static let maxSavedRoutesJsonLength = 16_384

    // Tier 1: Account-Owned Data
    var selectedStationID: String
    var selectedStopID: String
    var selectedStopName: String
    var selectedNorthboundStopID: String
    var selectedSouthboundStopID: String
    var selectedTransitMethod: String
    var savedRoutesJson: String

    // Tier 2: Synced User Preferences
    var appTheme: String
    var distanceUnit: String
    var departureAlertLeadMinutes: Int
    var autoRefreshInterval: Int
    var liveActivityDismissDelay: Int

    static func from(defaults: UserDefaults = SharedStore.defaults) -> UserPreferencesSnapshot {
        let rawMethod = defaults.string(forKey: SharedStore.selectedTransitMethodKey) ?? TransitMethod.line1.rawValue
        let rawTheme = defaults.string(forKey: SharedStore.appThemeKey) ?? AppTheme.system.rawValue
        let rawDistance = defaults.string(forKey: SharedStore.distanceUnitKey) ?? "miles"
        let rawLead = SharedStore.effectiveDepartureAlertLeadMinutes(in: defaults)
        let hasRefreshKey = defaults.object(forKey: SharedStore.autoRefreshIntervalKey) != nil
        let rawRefresh = hasRefreshKey ? defaults.integer(forKey: SharedStore.autoRefreshIntervalKey) : 30
        let hasDismissKey = defaults.object(forKey: SharedStore.liveActivityDismissDelayKey) != nil
        let rawDismiss = hasDismissKey ? defaults.integer(forKey: SharedStore.liveActivityDismissDelayKey) : 120
        let rawRoutes = defaults.string(forKey: SharedStore.savedRoutesKey) ?? "[]"

        return UserPreferencesSnapshot(
            selectedStationID: String((defaults.string(forKey: SharedStore.selectedStationIDKey) ?? "").prefix(80)),
            selectedStopID: String((defaults.string(forKey: SharedStore.selectedStopIDKey) ?? "").prefix(40)),
            selectedStopName: String((defaults.string(forKey: SharedStore.selectedStopNameKey) ?? "").prefix(80)),
            selectedNorthboundStopID: String((defaults.string(forKey: SharedStore.selectedNorthboundStopIDKey) ?? "").prefix(40)),
            selectedSouthboundStopID: String((defaults.string(forKey: SharedStore.selectedSouthboundStopIDKey) ?? "").prefix(40)),
            selectedTransitMethod: allowedTransitMethods.contains(rawMethod) ? rawMethod : TransitMethod.line1.rawValue,
            savedRoutesJson: normalizeSavedRoutesJson(rawRoutes),
            appTheme: allowedAppThemes.contains(rawTheme) ? rawTheme : AppTheme.system.rawValue,
            distanceUnit: allowedDistanceUnits.contains(rawDistance) ? rawDistance : "miles",
            departureAlertLeadMinutes: allowedDepartureLeadMinutes.contains(rawLead) ? rawLead : SharedStore.defaultDepartureLeadMinutes,
            autoRefreshInterval: allowedRefreshIntervals.contains(rawRefresh) ? rawRefresh : 30,
            liveActivityDismissDelay: allowedDismissDelays.contains(rawDismiss) ? rawDismiss : 120
        )
    }

    static func from(firestoreData data: [String: Any]) -> UserPreferencesSnapshot? {
        guard let selectedStationID = data["selectedStationID"] as? String,
              let selectedStopID = data["selectedStopID"] as? String,
              let selectedStopName = data["selectedStopName"] as? String,
              let selectedNorthboundStopID = data["selectedNorthboundStopID"] as? String,
              let selectedSouthboundStopID = data["selectedSouthboundStopID"] as? String,
              let selectedTransitMethod = data["selectedTransitMethod"] as? String,
              let appTheme = data["appTheme"] as? String,
              let distanceUnit = data["distanceUnit"] as? String,
              let autoRefreshInterval = data["autoRefreshInterval"] as? Int,
              let liveActivityDismissDelay = data["liveActivityDismissDelay"] as? Int,
              let savedRoutesJson = data["savedRoutesJson"] as? String else {
            return nil
        }

        let rawLead = (data["departureAlertLeadMinutes"] as? Int) ?? SharedStore.defaultDepartureLeadMinutes

        return UserPreferencesSnapshot(
            selectedStationID: String(selectedStationID.prefix(80)),
            selectedStopID: String(selectedStopID.prefix(40)),
            selectedStopName: String(selectedStopName.prefix(80)),
            selectedNorthboundStopID: String(selectedNorthboundStopID.prefix(40)),
            selectedSouthboundStopID: String(selectedSouthboundStopID.prefix(40)),
            selectedTransitMethod: allowedTransitMethods.contains(selectedTransitMethod) ? selectedTransitMethod : TransitMethod.line1.rawValue,
            savedRoutesJson: normalizeSavedRoutesJson(savedRoutesJson),
            appTheme: allowedAppThemes.contains(appTheme) ? appTheme : AppTheme.system.rawValue,
            distanceUnit: allowedDistanceUnits.contains(distanceUnit) ? distanceUnit : "miles",
            departureAlertLeadMinutes: allowedDepartureLeadMinutes.contains(rawLead) ? rawLead : SharedStore.defaultDepartureLeadMinutes,
            autoRefreshInterval: allowedRefreshIntervals.contains(autoRefreshInterval) ? autoRefreshInterval : 30,
            liveActivityDismissDelay: allowedDismissDelays.contains(liveActivityDismissDelay) ? liveActivityDismissDelay : 120
        )
    }

    func apply(to defaults: UserDefaults = SharedStore.defaults) {
        defaults.set(selectedStationID, forKey: SharedStore.selectedStationIDKey)
        defaults.set(selectedStopID, forKey: SharedStore.selectedStopIDKey)
        defaults.set(selectedStopName, forKey: SharedStore.selectedStopNameKey)
        defaults.set(selectedNorthboundStopID, forKey: SharedStore.selectedNorthboundStopIDKey)
        defaults.set(selectedSouthboundStopID, forKey: SharedStore.selectedSouthboundStopIDKey)
        defaults.set(selectedTransitMethod, forKey: SharedStore.selectedTransitMethodKey)
        defaults.set(savedRoutesJson, forKey: SharedStore.savedRoutesKey)
        defaults.set(appTheme, forKey: SharedStore.appThemeKey)
        defaults.set(distanceUnit, forKey: SharedStore.distanceUnitKey)
        defaults.set(departureAlertLeadMinutes, forKey: SharedStore.departureAlertLeadMinutesKey)
        defaults.set(autoRefreshInterval, forKey: SharedStore.autoRefreshIntervalKey)
        defaults.set(liveActivityDismissDelay, forKey: SharedStore.liveActivityDismissDelayKey)

        if let activeUID = SharedStore.activeSignedInUID(in: defaults) {
            SharedStore.persistActiveSessionToUserScope(uid: activeUID, in: defaults)
        }
    }

    func firestoreMutableFields(
        for user: AuthUser,
        stripLegacyInlineAvatar: Bool = false
    ) -> [String: Any] {
        var fields: [String: Any] = [
            "email": user.email,
            "displayName": AuthInputValidator.normalizeDisplayName(user.displayName),
            "selectedStationID": selectedStationID,
            "selectedStopID": selectedStopID,
            "selectedStopName": selectedStopName,
            "selectedNorthboundStopID": selectedNorthboundStopID,
            "selectedSouthboundStopID": selectedSouthboundStopID,
            "selectedTransitMethod": selectedTransitMethod,
            "appTheme": appTheme,
            "distanceUnit": distanceUnit,
            "departureAlertLeadMinutes": departureAlertLeadMinutes,
            "autoRefreshInterval": autoRefreshInterval,
            "liveActivityDismissDelay": liveActivityDismissDelay,
            "savedRoutesJson": savedRoutesJson,
            "updatedAt": FieldValue.serverTimestamp(),
        ]
        if stripLegacyInlineAvatar {
            fields["avatarBase64"] = FieldValue.delete()
        }
        return fields
    }

    func firestoreCreateFields(for user: AuthUser) -> [String: Any] {
        var fields = firestoreMutableFields(for: user, stripLegacyInlineAvatar: false)
        fields["uid"] = user.uid
        fields["createdAt"] = FieldValue.serverTimestamp()
        return fields
    }

    static func normalizeSavedRoutesJson(_ raw: String) -> String {
        let routes = SavedRoute.decodeList(from: raw)
        var candidate = routes
        var encoded = SavedRoute.encodeList(candidate)
        while encoded.utf8.count > maxSavedRoutesJsonLength, !candidate.isEmpty {
            candidate.removeLast()
            encoded = SavedRoute.encodeList(candidate)
        }
        return encoded.count >= 2 ? encoded : "[]"
    }
}

@MainActor
@Observable
final class UserProfileSyncService {
    private static let avatarLogger = Logger(subsystem: "net.rozar.soundly", category: "AvatarSync")

    private(set) var syncState: CloudSyncState = .idle
    private(set) var isApplyingRemoteSnapshot = false
    /// Active signed-in user's custom profile picture Base64 (backed by App Group disk cache + `users/{uid}/media/avatar`).
    private(set) var currentAvatarBase64: String = ""
    /// True while a picked photo is being decoded, compressed, or uploaded.
    private(set) var isUpdatingAvatar = false
    /// True only after initial cloud pull/seed completes for `activeUID`, enforcing pull-before-push safety.
    private(set) var isHydratedForActiveUser = false

    @ObservationIgnored private nonisolated(unsafe) var listenerHandle: ListenerRegistration?
    @ObservationIgnored private nonisolated(unsafe) var avatarListenerHandle: ListenerRegistration?
    @ObservationIgnored private(set) var activeUID: String?
    @ObservationIgnored private var lastSyncedSnapshot: UserPreferencesSnapshot?
    @ObservationIgnored private var lastPushedSnapshot: UserPreferencesSnapshot?
    @ObservationIgnored private(set) var localMutationGeneration: UInt64 = 0
    @ObservationIgnored private(set) var syncedGeneration: UInt64 = 0
    @ObservationIgnored private(set) var inFlightPushCount: Int = 0
    @ObservationIgnored private var isPushingAvatar = false
    @ObservationIgnored private(set) var localAvatarGeneration: UInt64 = 0
    @ObservationIgnored private(set) var syncedAvatarGeneration: UInt64 = 0
    @ObservationIgnored private var lastPushedAvatarBase64: String?
    /// Tracks whether `users/{uid}/media/avatar` exists on Firestore (`nil` until probed) so first-time
    /// photo uploads use `setData` (`create`) instead of `updateData` (`update`), which fails `isDocOwner()`
    /// with `PERMISSION_DENIED` when `resource == null`.
    @ObservationIgnored private var remoteAvatarDocumentExists: Bool?

    nonisolated deinit {
        listenerHandle?.remove()
        avatarListenerHandle?.remove()
    }

    var hasUnsyncedLocalMutations: Bool {
        localMutationGeneration > syncedGeneration || inFlightPushCount > 0
    }

    nonisolated static func hasPendingAvatarUpload(
        forUID uid: String,
        in defaults: UserDefaults = SharedStore.defaults
    ) -> Bool {
        let trimmed = uid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return defaults.bool(forKey: SharedStore.scopedKey(SharedStore.avatarPendingCloudUploadKey, forUID: trimmed))
    }

    nonisolated static func setPendingAvatarUpload(
        _ isPending: Bool,
        forUID uid: String,
        in defaults: UserDefaults = SharedStore.defaults
    ) {
        let trimmed = uid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let key = SharedStore.scopedKey(SharedStore.avatarPendingCloudUploadKey, forUID: trimmed)
        if isPending {
            defaults.set(true, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    nonisolated static func hasPendingAvatarDelete(
        forUID uid: String,
        in defaults: UserDefaults = SharedStore.defaults
    ) -> Bool {
        let trimmed = uid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return defaults.bool(forKey: SharedStore.scopedKey(SharedStore.avatarPendingCloudDeleteKey, forUID: trimmed))
    }

    nonisolated static func setPendingAvatarDelete(
        _ isPending: Bool,
        forUID uid: String,
        in defaults: UserDefaults = SharedStore.defaults
    ) {
        let trimmed = uid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let key = SharedStore.scopedKey(SharedStore.avatarPendingCloudDeleteKey, forUID: trimmed)
        if isPending {
            defaults.set(true, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    /// Synchronously activates `user.uid`'s local Tier 1 & Tier 2 cache and loads their per-UID local avatar
    /// before SwiftUI views mount or read `@AppStorage`.
    func activateLocalSession(
        for user: AuthUser,
        in defaults: UserDefaults = SharedStore.defaults,
        avatarBaseDirectory: URL? = nil
    ) {
        if activeUID != user.uid {
            removeListenersOnly()
            activeUID = user.uid
            lastSyncedSnapshot = nil
            lastPushedSnapshot = nil
            localMutationGeneration = 0
            syncedGeneration = 0
            inFlightPushCount = 0
            isPushingAvatar = false
            localAvatarGeneration = 0
            syncedAvatarGeneration = 0
            lastPushedAvatarBase64 = nil
            remoteAvatarDocumentExists = nil
            isHydratedForActiveUser = false
            syncState = .idle
        }
        SharedStore.activateUserSession(uid: user.uid, in: defaults)
        currentAvatarBase64 = AvatarImageHelper.loadLocalAvatarBase64(
            forUID: user.uid,
            baseDirectory: avatarBaseDirectory,
            defaults: avatarBaseDirectory == nil ? defaults : nil
        )
    }

    /// Records a cold-launch or in-app deep-link station mutation so an in-flight `bootstrapAndListen`
    /// preserves and uploads the deep-linked station rather than overwriting it with stale remote state.
    func noteDeepLinkedStationMutation(forUID uid: String?, in defaults: UserDefaults = SharedStore.defaults) {
        if let uid, !uid.isEmpty {
            if activeUID == nil {
                activeUID = uid
            }
            SharedStore.persistActiveSessionToUserScope(uid: uid, in: defaults)
        }
        localMutationGeneration &+= 1
    }

    /// Marks that a local preference changed immediately (before debounce), preventing stale Firestore
    /// snapshot echoes from an earlier selection from reverting rapid back-to-back UI toggles.
    func noteLocalPreferenceMutation(in defaults: UserDefaults = SharedStore.defaults) {
        guard !isApplyingRemoteSnapshot else { return }
        localMutationGeneration &+= 1
        if let activeUID {
            SharedStore.persistActiveSessionToUserScope(uid: activeUID, in: defaults)
        }
    }

    /// Determines whether an incoming Firestore listener snapshot represents a genuine external update
    /// rather than a local/in-flight echo that would clobber newer rapid user selections.
    func shouldApplyIncomingRemoteSnapshot(
        _ remote: UserPreferencesSnapshot,
        hasPendingLocalWrites: Bool
    ) -> Bool {
        guard !hasPendingLocalWrites else { return false }
        guard !hasUnsyncedLocalMutations else { return false }
        if remote == lastSyncedSnapshot || remote == lastPushedSnapshot {
            return false
        }
        return true
    }

    /// Guards incoming `users/{uid}/media/avatar` listener snapshots so an offline, cache-miss, or not-yet-uploaded
    /// local profile photo is never erased by a `!snapshot.exists` callback or stale remote snapshot.
    func shouldApplyIncomingRemoteAvatar(
        remoteExists: Bool,
        remoteBase64: String,
        isFromCache: Bool = false,
        hasPendingLocalWrites: Bool,
        forUID uid: String,
        in defaults: UserDefaults = SharedStore.defaults
    ) -> Bool {
        guard !hasPendingLocalWrites, !isPushingAvatar else { return false }
        guard localAvatarGeneration <= syncedAvatarGeneration else { return false }

        if Self.hasPendingAvatarUpload(forUID: uid, in: defaults) {
            if remoteExists && !remoteBase64.isEmpty && remoteBase64 == currentAvatarBase64 {
                Self.setPendingAvatarUpload(false, forUID: uid, in: defaults)
            }
            return false
        }

        if Self.hasPendingAvatarDelete(forUID: uid, in: defaults) {
            if !remoteExists {
                Self.setPendingAvatarDelete(false, forUID: uid, in: defaults)
            }
            return false
        }

        // A cold or offline local Firestore cache miss (`isFromCache && !remoteExists`) is never proof
        // that the user deleted their avatar on the server.
        if !remoteExists && isFromCache {
            return false
        }

        return true
    }

    func stopSync() {
        removeListenersOnly()
        activeUID = nil
        lastSyncedSnapshot = nil
        lastPushedSnapshot = nil
        localMutationGeneration = 0
        syncedGeneration = 0
        inFlightPushCount = 0
        isPushingAvatar = false
        isUpdatingAvatar = false
        localAvatarGeneration = 0
        syncedAvatarGeneration = 0
        lastPushedAvatarBase64 = nil
        remoteAvatarDocumentExists = nil
        isHydratedForActiveUser = false
        currentAvatarBase64 = ""
        syncState = .idle
    }

    private func removeListenersOnly() {
        listenerHandle?.remove()
        listenerHandle = nil
        avatarListenerHandle?.remove()
        avatarListenerHandle = nil
    }

    func bootstrapAndListen(for user: AuthUser) async {
        activateLocalSession(for: user)

        guard FirebaseApp.app() != nil else {
            isHydratedForActiveUser = true
            return
        }

        syncState = .syncing
        let db = Firestore.firestore()
        let docRef = db.collection("users").document(user.uid)
        let avatarRef = docRef.collection("media").document("avatar")

        var legacyInlineAvatar = ""
        var preferencesError: Error?

        do {
            let snapshot = try await docRef.getDocument()
            guard activeUID == user.uid else { return }

            if snapshot.exists, let data = snapshot.data(), let remote = UserPreferencesSnapshot.from(firestoreData: data) {
                legacyInlineAvatar = (data["avatarBase64"] as? String) ?? ""

                if !hasUnsyncedLocalMutations {
                    applyRemotePreferences(remote)

                    let remoteEmail = data["email"] as? String ?? ""
                    let remoteDisplayName = data["displayName"] as? String ?? ""
                    if remoteEmail != user.email || remoteDisplayName != user.displayName {
                        try? await docRef.updateData(remote.firestoreMutableFields(for: user))
                    }
                } else {
                    lastSyncedSnapshot = remote
                    let localSnapshot = UserPreferencesSnapshot.from()
                    let pushGen = localMutationGeneration
                    lastPushedSnapshot = localSnapshot
                    try? await docRef.updateData(localSnapshot.firestoreMutableFields(for: user))
                    lastSyncedSnapshot = localSnapshot
                    syncedGeneration = max(syncedGeneration, pushGen)
                }
            } else {
                let localSnapshot = UserPreferencesSnapshot.from()
                let createGeneration = localMutationGeneration
                lastPushedSnapshot = localSnapshot
                try await docRef.setData(localSnapshot.firestoreCreateFields(for: user))
                lastSyncedSnapshot = localSnapshot
                syncedGeneration = max(syncedGeneration, createGeneration)
            }
        } catch {
            preferencesError = error
        }

        guard activeUID == user.uid else { return }

        // Hydrate or flush custom profile avatar independently so a preference error never blocks or wipes avatars.
        do {
            if Self.hasPendingAvatarUpload(forUID: user.uid), currentAvatarBase64.isEmpty {
                // Heal any orphaned pending flag if no local photo bytes exist so remote avatars can apply cleanly.
                Self.setPendingAvatarUpload(false, forUID: user.uid)
            }

            let avatarSnap = try await avatarRef.getDocument()
            guard activeUID == user.uid else { return }
            if !avatarSnap.metadata.isFromCache || avatarSnap.exists {
                remoteAvatarDocumentExists = avatarSnap.exists
            }

            if Self.hasPendingAvatarDelete(forUID: user.uid) {
                if avatarSnap.exists {
                    _ = await removeAvatar(for: user)
                } else if !avatarSnap.metadata.isFromCache {
                    Self.setPendingAvatarDelete(false, forUID: user.uid)
                }
            } else if Self.hasPendingAvatarUpload(forUID: user.uid), !currentAvatarBase64.isEmpty {
                if !isPushingAvatar {
                    _ = await pushAvatarToCloud(
                        base64: currentAvatarBase64,
                        for: user,
                        pushGeneration: localAvatarGeneration
                    )
                }
            } else if avatarSnap.exists,
                      let avatarData = avatarSnap.data(),
                      let remoteBase64 = avatarData["avatarBase64"] as? String,
                      !remoteBase64.isEmpty,
                      remoteBase64.count <= AvatarImageHelper.maxRemoteBase64Length {
                if !isPushingAvatar && localAvatarGeneration <= syncedAvatarGeneration {
                    applyRemoteAvatar(remoteBase64, forUID: user.uid)
                }
                if !legacyInlineAvatar.isEmpty {
                    try? await docRef.updateData([
                        "avatarBase64": FieldValue.delete(),
                        "updatedAt": FieldValue.serverTimestamp(),
                    ])
                }
            } else if !legacyInlineAvatar.isEmpty,
                      legacyInlineAvatar.count <= AvatarImageHelper.maxRemoteBase64Length {
                // One-time migration from legacy inline `users/{uid}.avatarBase64` -> `users/{uid}/media/avatar`
                if !isPushingAvatar && localAvatarGeneration <= syncedAvatarGeneration {
                    applyRemoteAvatar(legacyInlineAvatar, forUID: user.uid)
                }
                Self.setPendingAvatarUpload(true, forUID: user.uid)
                let migrated = await pushAvatarToCloud(
                    base64: legacyInlineAvatar,
                    for: user,
                    pushGeneration: localAvatarGeneration
                )
                if migrated {
                    try? await docRef.updateData([
                        "avatarBase64": FieldValue.delete(),
                        "updatedAt": FieldValue.serverTimestamp(),
                    ])
                }
            } else if !currentAvatarBase64.isEmpty && !isPushingAvatar {
                // Local disk cache had an offline-saved photo that hasn't reached Firestore yet
                Self.setPendingAvatarUpload(true, forUID: user.uid)
                _ = await pushAvatarToCloud(
                    base64: currentAvatarBase64,
                    for: user,
                    pushGeneration: localAvatarGeneration
                )
            }

            if let preferencesError {
                syncState = .error("Cloud sync unavailable: \(preferencesError.localizedDescription)")
            } else if case .error = syncState {
                // Keep any avatar push error reported during bootstrap
            } else {
                syncState = .synced(.now)
            }
        } catch {
            Self.avatarLogger.error("Avatar bootstrap read failed: \(error.localizedDescription, privacy: .public)")
            let reportedError = preferencesError ?? error
            syncState = .error("Cloud sync unavailable: \(reportedError.localizedDescription)")
        }

        guard activeUID == user.uid else { return }
        isHydratedForActiveUser = true

        listenerHandle?.remove()
        listenerHandle = docRef.addSnapshotListener { [weak self] snapshot, error in
            Task { @MainActor [weak self] in
                guard let self, self.activeUID == user.uid else { return }
                if let error {
                    self.syncState = .error("Cloud sync error: \(error.localizedDescription)")
                    return
                }
                guard let snapshot, snapshot.exists,
                      let data = snapshot.data(),
                      let remote = UserPreferencesSnapshot.from(firestoreData: data) else {
                    return
                }
                if self.shouldApplyIncomingRemoteSnapshot(
                    remote,
                    hasPendingLocalWrites: snapshot.metadata.hasPendingWrites
                ) {
                    self.applyRemotePreferences(remote)
                }
                self.syncState = .synced(.now)
            }
        }

        avatarListenerHandle?.remove()
        avatarListenerHandle = avatarRef.addSnapshotListener { [weak self] snapshot, error in
            Task { @MainActor [weak self] in
                guard let self, self.activeUID == user.uid else { return }
                if let error {
                    Self.avatarLogger.error("Avatar listener error: \(error.localizedDescription, privacy: .public)")
                    return
                }
                guard let snapshot, !snapshot.metadata.hasPendingWrites else {
                    return
                }
                if !snapshot.metadata.isFromCache || snapshot.exists {
                    self.remoteAvatarDocumentExists = snapshot.exists
                }

                let remoteBase64: String
                if snapshot.exists,
                   let data = snapshot.data(),
                   let raw = data["avatarBase64"] as? String {
                    guard raw.count <= AvatarImageHelper.maxRemoteBase64Length else { return }
                    remoteBase64 = raw
                } else {
                    remoteBase64 = ""
                }

                guard self.shouldApplyIncomingRemoteAvatar(
                    remoteExists: snapshot.exists,
                    remoteBase64: remoteBase64,
                    isFromCache: snapshot.metadata.isFromCache,
                    hasPendingLocalWrites: snapshot.metadata.hasPendingWrites,
                    forUID: user.uid
                ) else {
                    return
                }

                if snapshot.exists, !remoteBase64.isEmpty {
                    self.applyRemoteAvatar(remoteBase64, forUID: user.uid)
                } else if !snapshot.exists {
                    // Guard against pre-write queued `!snapshot.exists` echoes wiping a photo just pushed in this session.
                    if !self.currentAvatarBase64.isEmpty,
                       self.lastPushedAvatarBase64 == self.currentAvatarBase64 {
                        let checkGen = self.localAvatarGeneration
                        guard let serverSnap = try? await avatarRef.getDocument(source: .server),
                              self.activeUID == user.uid,
                              !self.isPushingAvatar,
                              self.localAvatarGeneration == checkGen,
                              !Self.hasPendingAvatarUpload(forUID: user.uid) else {
                            return
                        }
                        if serverSnap.exists,
                           let serverData = serverSnap.data(),
                           let serverBase64 = serverData["avatarBase64"] as? String,
                           !serverBase64.isEmpty,
                           serverBase64.count <= AvatarImageHelper.maxRemoteBase64Length {
                            self.remoteAvatarDocumentExists = true
                            self.applyRemoteAvatar(serverBase64, forUID: user.uid)
                            return
                        }
                        guard !serverSnap.exists else { return }
                    }
                    self.remoteAvatarDocumentExists = false
                    self.applyRemoteAvatar("", forUID: user.uid)
                }
            }
        }
    }

    func pushCurrentPreferences(for user: AuthUser, force: Bool = false) async {
        SharedStore.persistActiveSessionToUserScope(uid: user.uid)

        guard FirebaseApp.app() != nil else { return }
        guard !isApplyingRemoteSnapshot else { return }
        guard force || (activeUID == user.uid && isHydratedForActiveUser) else { return }

        let pushGeneration = localMutationGeneration
        let current = UserPreferencesSnapshot.from()
        if !force, current == lastSyncedSnapshot {
            syncedGeneration = max(syncedGeneration, pushGeneration)
            return
        }

        syncState = .syncing
        inFlightPushCount += 1
        lastPushedSnapshot = current
        defer {
            inFlightPushCount = max(0, inFlightPushCount - 1)
        }

        let docRef = Firestore.firestore().collection("users").document(user.uid)

        do {
            try await docRef.updateData(current.firestoreMutableFields(for: user, stripLegacyInlineAvatar: true))
            lastSyncedSnapshot = current
            syncedGeneration = max(syncedGeneration, pushGeneration)
            syncState = .synced(.now)
        } catch let nsError as NSError where nsError.domain == FirestoreErrorDomain &&
            (nsError.code == FirestoreErrorCode.notFound.rawValue || nsError.code == FirestoreErrorCode.permissionDenied.rawValue) {
            do {
                let existing = try await docRef.getDocument()
                if !existing.exists {
                    try await docRef.setData(current.firestoreCreateFields(for: user))
                    lastSyncedSnapshot = current
                    syncedGeneration = max(syncedGeneration, pushGeneration)
                    syncState = .synced(.now)
                } else {
                    syncState = .error("Cloud sync failed: \(nsError.localizedDescription)")
                }
            } catch {
                syncState = .error("Cloud sync failed: \(error.localizedDescription)")
            }
        } catch {
            syncState = .error("Cloud sync failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Dedicated Profile Avatar Persistence (App Group Disk + Backup + users/{uid}/media/avatar)

    /// Loads, downsamples, and saves a `PhotosPickerItem` inside the app-root `UserProfileSyncService`
    /// so dismissing or popping `AccountView` mid-import can never cancel or drop the photo save.
    func importAndSaveAvatar(
        from item: PhotosPickerItem,
        for user: AuthUser,
        in defaults: UserDefaults = SharedStore.defaults
    ) async -> Result<Bool, AvatarImportError> {
        isUpdatingAvatar = true
        defer { isUpdatingAvatar = false }

        do {
            var resolvedBase64: String?
            if let picked = try await item.loadTransferable(type: PickedAvatarImage.self) {
                if let direct = picked.compressedBase64, !direct.isEmpty {
                    resolvedBase64 = direct
                } else if let rawData = picked.rawData {
                    resolvedBase64 = AvatarImageHelper.makeCompressedBase64(from: rawData)
                }
            }

            if resolvedBase64 == nil,
               let fallbackData = try await item.loadTransferable(type: Data.self) {
                resolvedBase64 = AvatarImageHelper.makeCompressedBase64(from: fallbackData)
            }

            guard let compressed = resolvedBase64, !compressed.isEmpty else {
                Self.avatarLogger.error("Avatar import produced empty image output")
                return .failure(.compressionFailed)
            }

            Self.avatarLogger.info("Avatar compressed (\(compressed.count, privacy: .public) chars); saving locally & syncing")
            let syncedRemotely = await updateAvatar(base64: compressed, for: user, in: defaults)
            return .success(syncedRemotely)
        } catch {
            Self.avatarLogger.error("Avatar transferable load failed: \(error.localizedDescription, privacy: .public)")
            return .failure(.unreadableAsset)
        }
    }

    /// Retries any pending offline avatar upload or deletion when the app returns to foreground.
    func flushPendingAvatarIfNeeded(
        for user: AuthUser,
        in defaults: UserDefaults = SharedStore.defaults
    ) async {
        guard FirebaseApp.app() != nil, !isPushingAvatar, !isUpdatingAvatar else { return }
        if Self.hasPendingAvatarDelete(forUID: user.uid, in: defaults) {
            _ = await removeAvatar(for: user, in: defaults)
        } else if Self.hasPendingAvatarUpload(forUID: user.uid, in: defaults), !currentAvatarBase64.isEmpty {
            _ = await pushAvatarToCloud(
                base64: currentAvatarBase64,
                for: user,
                pushGeneration: localAvatarGeneration,
                in: defaults
            )
        }
    }

    /// Saves the compressed Base64 avatar immediately to the signed-in user's App Group disk cache and memory,
    /// marks it pending cloud upload so no listener snapshot can erase it, then syncs to `users/{uid}/media/avatar`.
    @discardableResult
    func updateAvatar(
        base64: String,
        for user: AuthUser,
        in defaults: UserDefaults = SharedStore.defaults,
        avatarBaseDirectory: URL? = nil
    ) async -> Bool {
        guard !base64.isEmpty, base64.count <= AvatarImageHelper.maxRemoteBase64Length else {
            return false
        }

        localAvatarGeneration &+= 1
        let pushGeneration = localAvatarGeneration
        lastPushedAvatarBase64 = base64

        Self.setPendingAvatarDelete(false, forUID: user.uid, in: defaults)
        Self.setPendingAvatarUpload(true, forUID: user.uid, in: defaults)
        let savedLocally = AvatarImageHelper.saveLocalAvatarBase64(
            base64,
            forUID: user.uid,
            baseDirectory: avatarBaseDirectory,
            defaults: avatarBaseDirectory == nil ? defaults : nil
        )
        Self.avatarLogger.info("Avatar saved locally (ok=\(savedLocally, privacy: .public), chars=\(base64.count, privacy: .public))")

        if activeUID == nil || activeUID == user.uid {
            currentAvatarBase64 = base64
        }

        guard FirebaseApp.app() != nil else {
            syncedAvatarGeneration = max(syncedAvatarGeneration, pushGeneration)
            return true
        }
        return await pushAvatarToCloud(
            base64: base64,
            for: user,
            pushGeneration: pushGeneration,
            in: defaults
        )
    }

    /// Removes the user's custom profile picture from local disk cache, memory, and `users/{uid}/media/avatar`.
    @discardableResult
    func removeAvatar(
        for user: AuthUser,
        in defaults: UserDefaults = SharedStore.defaults,
        avatarBaseDirectory: URL? = nil
    ) async -> Bool {
        localAvatarGeneration &+= 1
        let removeGeneration = localAvatarGeneration
        lastPushedAvatarBase64 = ""

        Self.setPendingAvatarUpload(false, forUID: user.uid, in: defaults)
        Self.setPendingAvatarDelete(true, forUID: user.uid, in: defaults)
        AvatarImageHelper.deleteLocalAvatar(
            forUID: user.uid,
            baseDirectory: avatarBaseDirectory,
            defaults: avatarBaseDirectory == nil ? defaults : nil
        )
        if activeUID == nil || activeUID == user.uid {
            currentAvatarBase64 = ""
        }

        guard FirebaseApp.app() != nil else {
            syncedAvatarGeneration = max(syncedAvatarGeneration, removeGeneration)
            return true
        }

        isPushingAvatar = true
        syncState = .syncing
        defer { isPushingAvatar = false }

        let userDocRef = Firestore.firestore().collection("users").document(user.uid)
        let avatarRef = userDocRef.collection("media").document("avatar")

        do {
            let probe = try await avatarRef.getDocument()
            if probe.exists {
                try await avatarRef.delete()
            }
            remoteAvatarDocumentExists = false
            syncedAvatarGeneration = max(syncedAvatarGeneration, removeGeneration)
            Self.setPendingAvatarDelete(false, forUID: user.uid, in: defaults)
            try? await userDocRef.updateData([
                "avatarBase64": FieldValue.delete(),
                "updatedAt": FieldValue.serverTimestamp(),
            ])
            syncState = .synced(.now)
            return true
        } catch {
            Self.avatarLogger.error("Cloud avatar removal failed: \(error.localizedDescription, privacy: .public)")
            syncState = .error("Cloud avatar removal failed: \(error.localizedDescription)")
            return false
        }
    }

    private func pushAvatarToCloud(
        base64: String,
        for user: AuthUser,
        pushGeneration: UInt64,
        in defaults: UserDefaults = SharedStore.defaults
    ) async -> Bool {
        isPushingAvatar = true
        syncState = .syncing
        defer { isPushingAvatar = false }

        let avatarRef = Firestore.firestore()
            .collection("users")
            .document(user.uid)
            .collection("media")
            .document("avatar")

        let createPayload: [String: Any] = [
            "uid": user.uid,
            "avatarBase64": base64,
            "createdAt": FieldValue.serverTimestamp(),
            "updatedAt": FieldValue.serverTimestamp(),
        ]
        let updatePayload: [String: Any] = [
            "avatarBase64": base64,
            "updatedAt": FieldValue.serverTimestamp(),
        ]

        do {
            let shouldUpdateExisting: Bool
            if let knownExists = remoteAvatarDocumentExists {
                shouldUpdateExisting = knownExists
            } else {
                let probe = try await avatarRef.getDocument()
                if !probe.metadata.isFromCache || probe.exists {
                    remoteAvatarDocumentExists = probe.exists
                }
                shouldUpdateExisting = probe.exists
            }

            if shouldUpdateExisting {
                do {
                    try await avatarRef.updateData(updatePayload)
                } catch let nsError as NSError where nsError.domain == FirestoreErrorDomain &&
                    (nsError.code == FirestoreErrorCode.notFound.rawValue ||
                     nsError.code == FirestoreErrorCode.permissionDenied.rawValue) {
                    // Document did not actually exist on server yet -> fall back to `create` (`setData`)
                    try await avatarRef.setData(createPayload)
                }
            } else {
                do {
                    try await avatarRef.setData(createPayload)
                } catch let nsError as NSError where nsError.domain == FirestoreErrorDomain &&
                    (nsError.code == FirestoreErrorCode.alreadyExists.rawValue ||
                     nsError.code == FirestoreErrorCode.permissionDenied.rawValue) {
                    // Document already existed on server (where `createdAt` is immutable) -> fall back to `update` (`updateData`)
                    try await avatarRef.updateData(updatePayload)
                }
            }

            remoteAvatarDocumentExists = true
            syncedAvatarGeneration = max(syncedAvatarGeneration, pushGeneration)
            if localAvatarGeneration <= syncedAvatarGeneration {
                Self.setPendingAvatarUpload(false, forUID: user.uid, in: defaults)
            }
            Self.setPendingAvatarDelete(false, forUID: user.uid, in: defaults)
            syncState = .synced(.now)
            Self.avatarLogger.info("Avatar synced to Firestore successfully")
            return true
        } catch {
            let nsError = error as NSError
            Self.avatarLogger.error(
                "Avatar Firestore sync failed (domain=\(nsError.domain, privacy: .public), code=\(nsError.code, privacy: .public)): \(error.localizedDescription, privacy: .public)"
            )
            syncState = .error("Photo saved on device; cloud sync failed: \(error.localizedDescription)")
            return false
        }
    }

    func deleteUserDocument(uid: String) async throws {
        stopSync()
        Self.setPendingAvatarUpload(false, forUID: uid)
        Self.setPendingAvatarDelete(false, forUID: uid)
        AvatarImageHelper.deleteLocalAvatar(forUID: uid)

        guard FirebaseApp.app() != nil else { return }
        let db = Firestore.firestore()
        let userDocRef = db.collection("users").document(uid)
        let avatarRef = userDocRef.collection("media").document("avatar")
        let messagesSnapshot = try? await userDocRef.collection("messages").limit(to: 50).getDocuments()

        let avatarSnap = try await avatarRef.getDocument()
        let userSnap = try await userDocRef.getDocument()
        let messageDocs = messagesSnapshot?.documents ?? []
        guard avatarSnap.exists || userSnap.exists || !messageDocs.isEmpty else { return }

        let batch = db.batch()
        if avatarSnap.exists {
            batch.deleteDocument(avatarRef)
        }
        for messageDoc in messageDocs {
            batch.deleteDocument(messageDoc.reference)
        }
        if userSnap.exists {
            batch.deleteDocument(userDocRef)
        }
        try await batch.commit()
    }

    private func applyRemotePreferences(_ remote: UserPreferencesSnapshot) {
        isApplyingRemoteSnapshot = true
        defer { isApplyingRemoteSnapshot = false }

        remote.apply(to: SharedStore.defaults)
        lastSyncedSnapshot = remote
        lastPushedSnapshot = remote
        syncedGeneration = localMutationGeneration
        SharedStore.reloadAllTransitWidgets()
    }

    private func applyRemoteAvatar(_ remoteBase64: String, forUID uid: String) {
        AvatarImageHelper.saveLocalAvatarBase64(remoteBase64, forUID: uid)
        if currentAvatarBase64 != remoteBase64 {
            currentAvatarBase64 = remoteBase64
        }
    }
}

import FirebaseCore
import FirebaseFirestore
import Foundation
import Observation
#if canImport(WidgetKit)
import WidgetKit
#endif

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

struct UserPreferencesSnapshot: Equatable, Sendable {
    static let allowedTransitMethods: Set<String> = ["1 Line", "2 Line", "All Rail"]
    static let allowedAppThemes: Set<String> = ["System", "Light", "Dark"]
    static let allowedDistanceUnits: Set<String> = ["miles", "kilometers"]
    static let allowedRefreshIntervals: Set<Int> = [0, 5, 10, 30, 60]
    static let allowedDismissDelays: Set<Int> = [0, 60, 120, 300, 600]
    static let maxSavedRoutesJsonLength = 16_384
    static let maxAvatarBase64Length = 98_304

    var selectedStationID: String
    var selectedStopID: String
    var selectedStopName: String
    var selectedNorthboundStopID: String
    var selectedSouthboundStopID: String
    var selectedTransitMethod: String
    var appTheme: String
    var distanceUnit: String
    var hapticsEnabled: Bool
    var autoRefreshInterval: Int
    var liveActivityDismissDelay: Int
    var savedRoutesJson: String
    var avatarBase64: String

    static func from(defaults: UserDefaults = SharedStore.defaults) -> UserPreferencesSnapshot {
        let rawMethod = defaults.string(forKey: SharedStore.selectedTransitMethodKey) ?? TransitMethod.line1.rawValue
        let rawTheme = defaults.string(forKey: SharedStore.appThemeKey) ?? AppTheme.system.rawValue
        let rawDistance = defaults.string(forKey: SharedStore.distanceUnitKey) ?? "miles"
        let hasHapticsKey = defaults.object(forKey: SharedStore.hapticsEnabledKey) != nil
        let rawHaptics = hasHapticsKey ? defaults.bool(forKey: SharedStore.hapticsEnabledKey) : true
        let hasRefreshKey = defaults.object(forKey: SharedStore.autoRefreshIntervalKey) != nil
        let rawRefresh = hasRefreshKey ? defaults.integer(forKey: SharedStore.autoRefreshIntervalKey) : 30
        let hasDismissKey = defaults.object(forKey: SharedStore.liveActivityDismissDelayKey) != nil
        let rawDismiss = hasDismissKey ? defaults.integer(forKey: SharedStore.liveActivityDismissDelayKey) : 120
        let rawRoutes = defaults.string(forKey: SharedStore.savedRoutesKey) ?? "[]"
        let rawAvatar = defaults.string(forKey: SharedStore.profileAvatarBase64Key) ?? ""

        return UserPreferencesSnapshot(
            selectedStationID: String((defaults.string(forKey: SharedStore.selectedStationIDKey) ?? "").prefix(80)),
            selectedStopID: String((defaults.string(forKey: SharedStore.selectedStopIDKey) ?? "").prefix(40)),
            selectedStopName: String((defaults.string(forKey: SharedStore.selectedStopNameKey) ?? "").prefix(80)),
            selectedNorthboundStopID: String((defaults.string(forKey: SharedStore.selectedNorthboundStopIDKey) ?? "").prefix(40)),
            selectedSouthboundStopID: String((defaults.string(forKey: SharedStore.selectedSouthboundStopIDKey) ?? "").prefix(40)),
            selectedTransitMethod: allowedTransitMethods.contains(rawMethod) ? rawMethod : TransitMethod.line1.rawValue,
            appTheme: allowedAppThemes.contains(rawTheme) ? rawTheme : AppTheme.system.rawValue,
            distanceUnit: allowedDistanceUnits.contains(rawDistance) ? rawDistance : "miles",
            hapticsEnabled: rawHaptics,
            autoRefreshInterval: allowedRefreshIntervals.contains(rawRefresh) ? rawRefresh : 30,
            liveActivityDismissDelay: allowedDismissDelays.contains(rawDismiss) ? rawDismiss : 120,
            savedRoutesJson: normalizeSavedRoutesJson(rawRoutes),
            avatarBase64: rawAvatar.count <= maxAvatarBase64Length ? rawAvatar : ""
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
              let hapticsEnabled = data["hapticsEnabled"] as? Bool,
              let autoRefreshInterval = data["autoRefreshInterval"] as? Int,
              let liveActivityDismissDelay = data["liveActivityDismissDelay"] as? Int,
              let savedRoutesJson = data["savedRoutesJson"] as? String else {
            return nil
        }

        let rawAvatar = data["avatarBase64"] as? String ?? ""

        return UserPreferencesSnapshot(
            selectedStationID: String(selectedStationID.prefix(80)),
            selectedStopID: String(selectedStopID.prefix(40)),
            selectedStopName: String(selectedStopName.prefix(80)),
            selectedNorthboundStopID: String(selectedNorthboundStopID.prefix(40)),
            selectedSouthboundStopID: String(selectedSouthboundStopID.prefix(40)),
            selectedTransitMethod: allowedTransitMethods.contains(selectedTransitMethod) ? selectedTransitMethod : TransitMethod.line1.rawValue,
            appTheme: allowedAppThemes.contains(appTheme) ? appTheme : AppTheme.system.rawValue,
            distanceUnit: allowedDistanceUnits.contains(distanceUnit) ? distanceUnit : "miles",
            hapticsEnabled: hapticsEnabled,
            autoRefreshInterval: allowedRefreshIntervals.contains(autoRefreshInterval) ? autoRefreshInterval : 30,
            liveActivityDismissDelay: allowedDismissDelays.contains(liveActivityDismissDelay) ? liveActivityDismissDelay : 120,
            savedRoutesJson: normalizeSavedRoutesJson(savedRoutesJson),
            avatarBase64: rawAvatar.count <= maxAvatarBase64Length ? rawAvatar : ""
        )
    }

    func apply(to defaults: UserDefaults = SharedStore.defaults) {
        defaults.set(selectedStationID, forKey: SharedStore.selectedStationIDKey)
        defaults.set(selectedStopID, forKey: SharedStore.selectedStopIDKey)
        defaults.set(selectedStopName, forKey: SharedStore.selectedStopNameKey)
        defaults.set(selectedNorthboundStopID, forKey: SharedStore.selectedNorthboundStopIDKey)
        defaults.set(selectedSouthboundStopID, forKey: SharedStore.selectedSouthboundStopIDKey)
        defaults.set(selectedTransitMethod, forKey: SharedStore.selectedTransitMethodKey)
        defaults.set(appTheme, forKey: SharedStore.appThemeKey)
        defaults.set(distanceUnit, forKey: SharedStore.distanceUnitKey)
        defaults.set(hapticsEnabled, forKey: SharedStore.hapticsEnabledKey)
        defaults.set(autoRefreshInterval, forKey: SharedStore.autoRefreshIntervalKey)
        defaults.set(liveActivityDismissDelay, forKey: SharedStore.liveActivityDismissDelayKey)
        defaults.set(savedRoutesJson, forKey: SharedStore.savedRoutesKey)
        defaults.set(avatarBase64, forKey: SharedStore.profileAvatarBase64Key)
    }

    func firestoreMutableFields(for user: AuthUser) -> [String: Any] {
        [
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
            "hapticsEnabled": hapticsEnabled,
            "autoRefreshInterval": autoRefreshInterval,
            "liveActivityDismissDelay": liveActivityDismissDelay,
            "savedRoutesJson": savedRoutesJson,
            "avatarBase64": avatarBase64,
            "updatedAt": FieldValue.serverTimestamp(),
        ]
    }

    func firestoreCreateFields(for user: AuthUser) -> [String: Any] {
        var fields = firestoreMutableFields(for: user)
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
    private(set) var syncState: CloudSyncState = .idle
    private(set) var isApplyingRemoteSnapshot = false

    @ObservationIgnored private nonisolated(unsafe) var listenerHandle: ListenerRegistration?
    private var activeUID: String?
    private var lastSyncedSnapshot: UserPreferencesSnapshot?

    nonisolated deinit {
        listenerHandle?.remove()
    }

    func stopSync() {
        listenerHandle?.remove()
        listenerHandle = nil
        activeUID = nil
        lastSyncedSnapshot = nil
        syncState = .idle
    }

    func bootstrapAndListen(for user: AuthUser) async {
        guard FirebaseApp.app() != nil else { return }

        if activeUID != user.uid {
            stopSync()
            activeUID = user.uid
        }

        syncState = .syncing
        let docRef = Firestore.firestore().collection("users").document(user.uid)

        do {
            let snapshot = try await docRef.getDocument()
            if snapshot.exists, let data = snapshot.data(), let remote = UserPreferencesSnapshot.from(firestoreData: data) {
                applyRemotePreferences(remote)

                let remoteEmail = data["email"] as? String ?? ""
                let remoteDisplayName = data["displayName"] as? String ?? ""
                if remoteEmail != user.email || remoteDisplayName != user.displayName {
                    try await docRef.updateData(remote.firestoreMutableFields(for: user))
                }
                syncState = .synced(.now)
            } else {
                let localSnapshot = UserPreferencesSnapshot.from()
                try await docRef.setData(localSnapshot.firestoreCreateFields(for: user))
                lastSyncedSnapshot = localSnapshot
                syncState = .synced(.now)
            }
        } catch {
            syncState = .error("Cloud sync unavailable: \(error.localizedDescription)")
        }

        listenerHandle?.remove()
        listenerHandle = docRef.addSnapshotListener { [weak self] snapshot, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let error {
                    self.syncState = .error("Cloud sync error: \(error.localizedDescription)")
                    return
                }
                guard let snapshot, snapshot.exists,
                      let data = snapshot.data(),
                      let remote = UserPreferencesSnapshot.from(firestoreData: data) else {
                    return
                }
                if remote != self.lastSyncedSnapshot {
                    self.applyRemotePreferences(remote)
                }
                self.syncState = .synced(.now)
            }
        }
    }

    func pushCurrentPreferences(for user: AuthUser, force: Bool = false) async {
        guard FirebaseApp.app() != nil else { return }
        guard !isApplyingRemoteSnapshot else { return }

        let current = UserPreferencesSnapshot.from()
        if !force, current == lastSyncedSnapshot {
            return
        }

        syncState = .syncing
        let docRef = Firestore.firestore().collection("users").document(user.uid)

        do {
            try await docRef.updateData(current.firestoreMutableFields(for: user))
            lastSyncedSnapshot = current
            syncState = .synced(.now)
        } catch let nsError as NSError where nsError.domain == FirestoreErrorDomain && nsError.code == FirestoreErrorCode.notFound.rawValue {
            do {
                try await docRef.setData(current.firestoreCreateFields(for: user))
                lastSyncedSnapshot = current
                syncState = .synced(.now)
            } catch {
                syncState = .error("Cloud sync failed: \(error.localizedDescription)")
            }
        } catch {
            syncState = .error("Cloud sync failed: \(error.localizedDescription)")
        }
    }

    func deleteUserDocument(uid: String) async throws {
        guard FirebaseApp.app() != nil else { return }
        stopSync()
        try await Firestore.firestore().collection("users").document(uid).delete()
    }

    private func applyRemotePreferences(_ remote: UserPreferencesSnapshot) {
        isApplyingRemoteSnapshot = true
        defer { isApplyingRemoteSnapshot = false }

        remote.apply(to: SharedStore.defaults)
        lastSyncedSnapshot = remote
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadTimelines(ofKind: "TransitWidget")
        #endif
    }
}

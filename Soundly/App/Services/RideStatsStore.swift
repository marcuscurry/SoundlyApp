import CoreLocation
import Foundation
import Observation

enum StationLeaderboardSortMode: String, CaseIterable, Identifiable, Sendable {
    case visits = "Visits"
    case boards = "Boards"
    case deboards = "Deboards"
    case allActivity = "Total"

    var id: String { rawValue }
}

struct CommutePairSummary: Equatable, Sendable {
    let originStationID: String
    let destinationStationID: String
    let tripCount: Int

    var originCompactName: String {
        RideDistanceFormatter.compactStationName(originStationID)
    }

    var destinationCompactName: String {
        RideDistanceFormatter.compactStationName(destinationStationID)
    }
}

/// Strictly on-device, per-user store and state machine for Link light rail trip & station ridership statistics.
///
/// Privacy & Architecture Invariants:
/// 1. Data is persisted strictly locally on the user's device (`Application Support/Soundly/RideStats/ride_stats_<uid>.json`)
///    and is NEVER uploaded to Cloud Firestore or Soundly backend proxies.
/// 2. Each signed-in account has its own isolated on-device file and tracking opt-in toggle (`user.<uid>.rideStatsTrackingEnabled`),
///    so signing out and signing into a different account never leaks trip history across riders on the same device.
/// 3. Location observations are processed only when the signed-in user has explicitly opted in (`isTrackingEnabled == true`).
/// 4. Full per-station and trip-log data is recorded regardless of Free/Pro tier so upgrading to Soundly Pro
///    reveals complete historical breakdowns without data loss.
@MainActor
@Observable
final class RideStatsStore {
    static let shared = RideStatsStore()

    // MARK: - Tuned Seattle Link Corridor Constants

    nonisolated static let stationCaptureRadiusMeters: CLLocationDistance = 220
    nonisolated static let exitCorridorFinalizeRadiusMeters: CLLocationDistance = 360
    nonisolated static let maxUsableHorizontalAccuracyMeters: CLLocationAccuracy = 160
    nonisolated static let maxOriginBoardingSpeedMetersPerSec: CLLocationSpeed = 10.5
    nonisolated static let maxPlausibleRailSpeedMetersPerSec: Double = 34.0
    nonisolated static let minTripTravelSeconds: TimeInterval = 45
    nonisolated static let maxSessionIdleSeconds: TimeInterval = 2.5 * 3600
    nonisolated static let stationDwellFinalizeSeconds: TimeInterval = 3.5 * 60
    nonisolated static let watchedDestinationDwellFinalizeSeconds: TimeInterval = 2.0 * 60
    nonisolated static let offCorridorWalkingFinalizeSeconds: TimeInterval = 90
    nonisolated static let passiveIdleFinalizeSeconds: TimeInterval = 15 * 60
    nonisolated static let visitDeduplicationCooldownSeconds: TimeInterval = 30 * 60

    // MARK: - Observable State

    private(set) var snapshot: RideStatsSnapshot
    private(set) var isTrackingEnabled: Bool
    private(set) var currentNearbyStationID: String?
    private(set) var activeUID: String?

    @ObservationIgnored private let explicitStorageURL: URL?
    @ObservationIgnored private let baseDirectory: URL?
    @ObservationIgnored private var storageURL: URL
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let fileManager: FileManager

    init(
        storageURL: URL? = nil,
        baseDirectory: URL? = nil,
        initialUID: String? = nil,
        defaults: UserDefaults = SharedStore.defaults,
        fileManager: FileManager = .default
    ) {
        self.explicitStorageURL = storageURL
        self.baseDirectory = baseDirectory
        self.defaults = defaults
        self.fileManager = fileManager

        if let storageURL {
            self.activeUID = initialUID
            self.storageURL = storageURL
            let optInKey = initialUID.map { SharedStore.rideStatsTrackingEnabledKey(forUID: $0) }
                ?? SharedStore.rideStatsTrackingEnabledKey
            self.isTrackingEnabled = defaults.bool(forKey: optInKey)
            self.snapshot = Self.loadSnapshot(from: storageURL, fileManager: fileManager)
        } else {
            let resolvedUID = Self.normalizedUID(initialUID ?? SharedStore.activeSignedInUID(in: defaults))
            self.activeUID = resolvedUID
            if let resolvedUID {
                Self.migrateLegacyStatsIfNeeded(
                    toUID: resolvedUID,
                    baseDirectory: baseDirectory,
                    defaults: defaults,
                    fileManager: fileManager
                )
                let userURL = Self.userStorageURL(
                    forUID: resolvedUID,
                    baseDirectory: baseDirectory,
                    fileManager: fileManager
                )
                self.storageURL = userURL
                let enabled = defaults.bool(forKey: SharedStore.rideStatsTrackingEnabledKey(forUID: resolvedUID))
                self.isTrackingEnabled = enabled
                defaults.set(enabled, forKey: SharedStore.rideStatsTrackingEnabledKey)
                self.snapshot = Self.loadSnapshot(from: userURL, fileManager: fileManager)
            } else {
                self.storageURL = Self.legacyStorageURL(baseDirectory: baseDirectory, fileManager: fileManager)
                self.isTrackingEnabled = false
                self.snapshot = .empty
            }
        }
    }

    nonisolated deinit {}

    nonisolated static func userStorageURL(
        forUID uid: String,
        baseDirectory: URL? = nil,
        fileManager: FileManager = .default
    ) -> URL {
        let rootDir = baseDirectory
            ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        let dir = rootDir
            .appendingPathComponent("Soundly", isDirectory: true)
            .appendingPathComponent("RideStats", isDirectory: true)
        let token = SharedStore.sanitizedUserToken(uid)
        return dir.appendingPathComponent("ride_stats_\(token).json", isDirectory: false)
    }

    nonisolated private static func legacyStorageURL(
        baseDirectory: URL? = nil,
        fileManager: FileManager = .default
    ) -> URL {
        let rootDir = baseDirectory
            ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        let dir = rootDir.appendingPathComponent("Soundly", isDirectory: true)
        return dir.appendingPathComponent("ride_stats_v1.json", isDirectory: false)
    }

    nonisolated private static func normalizedUID(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    /// One-time migration for pre-multi-account installs: moves `Soundly/ride_stats_v1.json` into the
    /// first signed-in user's per-UID file so existing trip history isn't lost, then removes the legacy file
    /// so subsequent accounts start completely clean.
    nonisolated private static func migrateLegacyStatsIfNeeded(
        toUID uid: String,
        baseDirectory: URL?,
        defaults: UserDefaults,
        fileManager: FileManager
    ) {
        let targetURL = userStorageURL(forUID: uid, baseDirectory: baseDirectory, fileManager: fileManager)
        let legacyURL = legacyStorageURL(baseDirectory: baseDirectory, fileManager: fileManager)
        guard !fileManager.fileExists(atPath: targetURL.path),
              fileManager.fileExists(atPath: legacyURL.path) else {
            return
        }

        let targetDir = targetURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: targetDir.path) {
            try? fileManager.createDirectory(at: targetDir, withIntermediateDirectories: true)
        }
        try? fileManager.moveItem(at: legacyURL, to: targetURL)

        let scopedOptInKey = SharedStore.rideStatsTrackingEnabledKey(forUID: uid)
        if defaults.object(forKey: scopedOptInKey) == nil,
           defaults.object(forKey: SharedStore.rideStatsTrackingEnabledKey) != nil {
            defaults.set(
                defaults.bool(forKey: SharedStore.rideStatsTrackingEnabledKey),
                forKey: scopedOptInKey
            )
        }
    }

    /// Moves any on-device guest Ride Stats file (`ride_stats_local-guest.json`) into `targetUID`'s
    /// stats file when a guest signs into an account that has no local stats file yet.
    nonisolated static func migrateGuestStatsIfNeeded(
        toUID rawTargetUID: String,
        baseDirectory: URL? = nil,
        fileManager: FileManager = .default
    ) {
        guard let targetUID = normalizedUID(rawTargetUID),
              targetUID != SharedStore.guestSessionUID else {
            return
        }
        let guestURL = userStorageURL(
            forUID: SharedStore.guestSessionUID,
            baseDirectory: baseDirectory,
            fileManager: fileManager
        )
        let targetURL = userStorageURL(
            forUID: targetUID,
            baseDirectory: baseDirectory,
            fileManager: fileManager
        )
        guard fileManager.fileExists(atPath: guestURL.path),
              !fileManager.fileExists(atPath: targetURL.path) else {
            return
        }
        let targetDir = targetURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: targetDir.path) {
            try? fileManager.createDirectory(at: targetDir, withIntermediateDirectories: true)
        }
        try? fileManager.moveItem(at: guestURL, to: targetURL)
    }

    // MARK: - Multi-User Session Switching & Account Deletion Cleanup

    /// Flushes and detaches the live `"local-guest"` store before moving `ride_stats_local-guest.json`
    /// into `targetUID`, preventing `setActiveUser` from re-writing `ride_stats_local-guest.json` back onto disk.
    func migrateGuestStatsToSignedInUser(targetUID rawTargetUID: String, now: Date = .now) {
        guard let targetUID = Self.normalizedUID(rawTargetUID),
              targetUID != SharedStore.guestSessionUID else {
            return
        }

        if explicitStorageURL == nil && activeUID == SharedStore.guestSessionUID {
            reconcilePendingSession(now: now, forceCommitIfReachedDestination: false)
            persistSnapshot()
            activeUID = nil
            currentNearbyStationID = nil
        }

        Self.migrateGuestStatsIfNeeded(toUID: targetUID)
        try? FileManager.default.removeItem(
            at: Self.userStorageURL(forUID: SharedStore.guestSessionUID)
        )
    }

    /// Switches the active on-device stats store to `uid` (or clears active in-memory state when `uid == nil` on sign-out).
    func setActiveUser(uid rawUID: String?, now: Date = .now) {
        guard explicitStorageURL == nil else {
            activeUID = Self.normalizedUID(rawUID)
            return
        }

        let nextUID = Self.normalizedUID(rawUID)
        guard activeUID != nextUID else { return }

        // Save outgoing user's settled session cleanly before switching files
        if activeUID != nil {
            reconcilePendingSession(now: now, forceCommitIfReachedDestination: false)
            persistSnapshot()
        }

        activeUID = nextUID
        currentNearbyStationID = nil

        if let nextUID {
            Self.migrateLegacyStatsIfNeeded(
                toUID: nextUID,
                baseDirectory: baseDirectory,
                defaults: defaults,
                fileManager: fileManager
            )
            let nextURL = Self.userStorageURL(
                forUID: nextUID,
                baseDirectory: baseDirectory,
                fileManager: fileManager
            )
            storageURL = nextURL
            let enabled = defaults.bool(forKey: SharedStore.rideStatsTrackingEnabledKey(forUID: nextUID))
            isTrackingEnabled = enabled
            defaults.set(enabled, forKey: SharedStore.rideStatsTrackingEnabledKey)
            snapshot = Self.loadSnapshot(from: nextURL, fileManager: fileManager)
        } else {
            isTrackingEnabled = false
            defaults.removeObject(forKey: SharedStore.rideStatsTrackingEnabledKey)
            snapshot = .empty
        }
    }

    /// Permanently deletes `uid`'s on-device Ride Stats file and opt-in flag (called on Delete Account).
    func purgeStats(forUID rawUID: String) {
        guard let targetUID = Self.normalizedUID(rawUID) else { return }
        if activeUID == targetUID {
            snapshot = .empty
            isTrackingEnabled = false
            currentNearbyStationID = nil
            activeUID = nil
            defaults.removeObject(forKey: SharedStore.rideStatsTrackingEnabledKey)
        }
        defaults.removeObject(forKey: SharedStore.rideStatsTrackingEnabledKey(forUID: targetUID))
        let targetURL = Self.userStorageURL(
            forUID: targetUID,
            baseDirectory: baseDirectory,
            fileManager: fileManager
        )
        try? fileManager.removeItem(at: targetURL)
    }

    private var canPersistCurrentScope: Bool {
        explicitStorageURL != nil || activeUID != nil
    }

    // MARK: - Opt-In Control

    func setTrackingEnabled(_ enabled: Bool, now: Date = .now) {
        guard canPersistCurrentScope else { return }
        guard isTrackingEnabled != enabled else { return }
        isTrackingEnabled = enabled

        if let activeUID {
            defaults.set(enabled, forKey: SharedStore.rideStatsTrackingEnabledKey(forUID: activeUID))
        }
        defaults.set(enabled, forKey: SharedStore.rideStatsTrackingEnabledKey)

        if !enabled {
            // Commit any completed ride leg before clearing active tracking state
            reconcilePendingSession(now: now, forceCommitIfReachedDestination: true)
            if snapshot.activeSession != nil {
                snapshot.activeSession = nil
                persistSnapshot()
            }
            currentNearbyStationID = nil
        }
    }

    // MARK: - Computed Summary Metrics (Free & Pro)

    var totalTrips: Int {
        snapshot.lifetimeTotalTrips
    }

    var totalDistanceMeters: Double {
        snapshot.lifetimeTotalDistanceMeters
    }

    var totalDurationSeconds: TimeInterval {
        snapshot.lifetimeTotalDurationSeconds
    }

    var totalStopsRidden: Int {
        snapshot.lifetimeTotalStopsRidden
    }

    var line1Trips: Int {
        snapshot.lifetimeLine1Trips
    }

    var line2Trips: Int {
        snapshot.lifetimeLine2Trips
    }

    var sharedCorridorTrips: Int {
        snapshot.lifetimeSharedCorridorTrips
    }

    var totalNetworkStationsCount: Int {
        TransitStation.allStationPairs.count
    }

    var uniqueVisitedStationsCount: Int {
        snapshot.stationStats.values.filter(\.hasDirectVisitOrStop).count
    }

    var networkExplorationFraction: Double {
        let total = max(1, totalNetworkStationsCount)
        return min(1.0, Double(uniqueVisitedStationsCount) / Double(total))
    }

    var recentTrips: [RecordedTransitTrip] {
        snapshot.trips
    }

    var firstRecordedTripDate: Date? {
        snapshot.trips.last?.startedAt
    }

    var liveSessionStatusText: String? {
        guard isTrackingEnabled else { return nil }
        if let session = snapshot.activeSession {
            let originShort = RideDistanceFormatter.compactStationName(session.originStationID)
            if let reached = session.lastReachedStationID, reached != session.originStationID {
                let reachedShort = RideDistanceFormatter.compactStationName(reached)
                return "In progress: \(originShort) → \(reachedShort)"
            }
            if currentNearbyStationID == session.originStationID {
                return "At \(originShort) Station"
            }
            return "Departed \(originShort) · Tracking ride"
        }
        if let nearby = currentNearbyStationID {
            return "Near \(RideDistanceFormatter.compactStationName(nearby))"
        }
        return nil
    }

    func rankedStations(by sortMode: StationLeaderboardSortMode) -> [StationRidershipStats] {
        let activeStations = snapshot.stationStats.values.filter { $0.totalActivityScore > 0 }
        return activeStations.sorted { lhs, rhs in
            let primaryComparison: Bool? = {
                switch sortMode {
                case .visits:
                    guard lhs.visitCount != rhs.visitCount else { return nil }
                    return lhs.visitCount > rhs.visitCount
                case .boards:
                    guard lhs.boardCount != rhs.boardCount else { return nil }
                    return lhs.boardCount > rhs.boardCount
                case .deboards:
                    guard lhs.deboardCount != rhs.deboardCount else { return nil }
                    return lhs.deboardCount > rhs.deboardCount
                case .allActivity:
                    guard lhs.totalActivityScore != rhs.totalActivityScore else { return nil }
                    return lhs.totalActivityScore > rhs.totalActivityScore
                }
            }()

            if let primaryComparison {
                return primaryComparison
            }
            if lhs.totalActivityScore != rhs.totalActivityScore {
                return lhs.totalActivityScore > rhs.totalActivityScore
            }
            return lhs.displayName < rhs.displayName
        }
    }

    var topCommutePair: CommutePairSummary? {
        guard !snapshot.trips.isEmpty else { return nil }
        var counts: [String: (origin: String, destination: String, count: Int)] = [:]
        for trip in snapshot.trips {
            let key = "\(trip.originStationID)|\(trip.destinationStationID)"
            let existing = counts[key]?.count ?? 0
            counts[key] = (trip.originStationID, trip.destinationStationID, existing + 1)
        }
        guard let best = counts.values.max(by: { $0.count < $1.count }) else { return nil }
        return CommutePairSummary(
            originStationID: best.origin,
            destinationStationID: best.destination,
            tripCount: best.count
        )
    }

    // MARK: - Location & Geofence Ingestion

    /// Processes a new `CLLocation` sample when tracking is enabled.
    func processLocation(
        _ location: CLLocation,
        watchedHint: (method: TransitMethod?, destinationID: String?)? = nil
    ) {
        guard canPersistCurrentScope, isTrackingEnabled else { return }
        guard location.horizontalAccuracy >= 0,
              location.horizontalAccuracy <= Self.maxUsableHorizontalAccuracyMeters else {
            return
        }

        let timestamp = location.timestamp
        guard let nearest = TransitStationPair.nearestStationPair(to: location, for: .allRail) else {
            return
        }

        let distance = nearest.distance(from: location)
        if distance <= Self.stationCaptureRadiusMeters {
            // Prevent freeway drive-bys (e.g. 60 mph on I-5/I-90) from initiating fake origin boardings
            if snapshot.activeSession == nil,
               location.speed >= Self.maxOriginBoardingSpeedMetersPerSec {
                return
            }
            currentNearbyStationID = nearest.id
            processStationObservation(
                stationID: nearest.id,
                at: timestamp,
                watchedHint: watchedHint
            )
        } else {
            currentNearbyStationID = nil
            processOffStationLocation(
                distanceToNearestStation: distance,
                speedMetersPerSecond: location.speed,
                at: timestamp
            )
        }
    }

    /// Processes a station geofence entry or validated station proximity match.
    func processStationObservation(
        stationID: String,
        at timestamp: Date,
        watchedHint: (method: TransitMethod?, destinationID: String?)? = nil
    ) {
        guard canPersistCurrentScope,
              isTrackingEnabled,
              TransitStation.stationPair(id: stationID) != nil else {
            return
        }

        currentNearbyStationID = stationID

        // First clean up any expired session from hours earlier
        if let existing = snapshot.activeSession {
            let referenceDate = existing.lastReachedAt ?? existing.lastOriginSeenAt
            if timestamp.timeIntervalSince(referenceDate) > Self.maxSessionIdleSeconds {
                if existing.lastReachedStationID != nil {
                    commitCandidateSession(existing)
                } else {
                    snapshot.activeSession = nil
                }
            }
        }

        // Case 1: No active session -> start candidate session at this origin station
        guard var session = snapshot.activeSession else {
            recordStationVisitIfNeeded(stationID: stationID, at: timestamp, forceNewTripArrival: false)
            snapshot.activeSession = ActiveRideCandidateSession(
                originStationID: stationID,
                originEnteredAt: timestamp,
                lastOriginSeenAt: timestamp,
                lastReachedStationID: nil,
                lastReachedAt: nil,
                observedStationIDs: [stationID],
                watchedMethodHint: watchedHint?.method,
                watchedDestinationHint: watchedHint?.destinationID
            )
            persistSnapshot()
            return
        }

        if let hintMethod = watchedHint?.method, session.watchedMethodHint == nil {
            session.watchedMethodHint = hintMethod
        }
        if let hintDest = watchedHint?.destinationID, session.watchedDestinationHint == nil {
            session.watchedDestinationHint = hintDest
        }

        // Case 2: Still waiting at origin station before reaching any other station
        if session.lastReachedStationID == nil && stationID == session.originStationID {
            session.lastOriginSeenAt = max(session.lastOriginSeenAt, timestamp)
            recordStationVisitIfNeeded(stationID: stationID, at: timestamp, forceNewTripArrival: false)
            snapshot.activeSession = session
            persistSnapshot()
            return
        }

        // Case 3: Dwelling at the currently reached destination station
        if session.lastReachedStationID == stationID, let firstReachedAt = session.lastReachedAt {
            let requiredDwell = (session.watchedDestinationHint == stationID)
                ? Self.watchedDestinationDwellFinalizeSeconds
                : Self.stationDwellFinalizeSeconds

            if timestamp.timeIntervalSince(firstReachedAt) >= requiredDwell {
                commitCandidateSession(session)
                // Start a fresh candidate at this station in case the user boards another train later,
                // without double-counting the arrival visit just recorded.
                snapshot.activeSession = ActiveRideCandidateSession(
                    originStationID: stationID,
                    originEnteredAt: timestamp,
                    lastOriginSeenAt: timestamp,
                    lastReachedStationID: nil,
                    lastReachedAt: nil,
                    observedStationIDs: [stationID],
                    watchedMethodHint: watchedHint?.method,
                    watchedDestinationHint: watchedHint?.destinationID
                )
            } else {
                snapshot.activeSession = session
            }
            persistSnapshot()
            return
        }

        // Case 4: Reached a different station (`stationID != session.lastReachedStationID`)
        // First check if a previous reached station already settled long ago (>= 15 min ago)
        if session.lastReachedStationID != nil,
           let prevReachedAt = session.lastReachedAt,
           timestamp.timeIntervalSince(prevReachedAt) >= Self.passiveIdleFinalizeSeconds {
            commitCandidateSession(session)
            // Now begin a brand-new session from `stationID`
            recordStationVisitIfNeeded(stationID: stationID, at: timestamp, forceNewTripArrival: false)
            snapshot.activeSession = ActiveRideCandidateSession(
                originStationID: stationID,
                originEnteredAt: timestamp,
                lastOriginSeenAt: timestamp,
                lastReachedStationID: nil,
                lastReachedAt: nil,
                observedStationIDs: [stationID],
                watchedMethodHint: watchedHint?.method,
                watchedDestinationHint: watchedHint?.destinationID
            )
            persistSnapshot()
            return
        }

        // Check if returning to origin after visiting another station, OR reversing direction along the line
        if let prevReachedID = session.lastReachedStationID,
           let prevReachedAt = session.lastReachedAt,
           isDirectionReversal(originID: session.originStationID, previousID: prevReachedID, nextID: stationID) {
            commitCandidateSession(session)
            var nextSession = ActiveRideCandidateSession(
                originStationID: prevReachedID,
                originEnteredAt: prevReachedAt,
                lastOriginSeenAt: prevReachedAt,
                lastReachedStationID: nil,
                lastReachedAt: nil,
                observedStationIDs: [prevReachedID],
                watchedMethodHint: watchedHint?.method,
                watchedDestinationHint: watchedHint?.destinationID
            )
            applyStationAdvance(to: &nextSession, newStationID: stationID, at: timestamp)
            snapshot.activeSession = nextSession
            persistSnapshot()
            return
        }

        // Validate minimum travel time & plausible rail speed from origin
        let elapsedFromOrigin = timestamp.timeIntervalSince(session.lastOriginSeenAt)
        guard elapsedFromOrigin >= Self.minTripTravelSeconds,
              let resolved = LinkCorridorCalculator.resolveTrip(
                  originStationID: session.originStationID,
                  destinationStationID: stationID,
                  preferredMethod: session.watchedMethodHint
              ) else {
            snapshot.activeSession = session
            persistSnapshot()
            return
        }

        let impliedSpeed = resolved.distanceMeters / max(1, elapsedFromOrigin)
        guard impliedSpeed <= Self.maxPlausibleRailSpeedMetersPerSec else {
            // Teleport / stale jump faster than a train can physically move; reset origin here
            recordStationVisitIfNeeded(stationID: stationID, at: timestamp, forceNewTripArrival: false)
            snapshot.activeSession = ActiveRideCandidateSession(
                originStationID: stationID,
                originEnteredAt: timestamp,
                lastOriginSeenAt: timestamp,
                lastReachedStationID: nil,
                lastReachedAt: nil,
                observedStationIDs: [stationID],
                watchedMethodHint: watchedHint?.method,
                watchedDestinationHint: watchedHint?.destinationID
            )
            persistSnapshot()
            return
        }

        applyStationAdvance(to: &session, newStationID: stationID, at: timestamp)
        snapshot.activeSession = session
        persistSnapshot()
    }

    /// Processes a location sample outside all station capture zones to detect walking away after deboarding.
    func processOffStationLocation(
        distanceToNearestStation: CLLocationDistance,
        speedMetersPerSecond: CLLocationSpeed,
        at timestamp: Date
    ) {
        guard canPersistCurrentScope, isTrackingEnabled, let session = snapshot.activeSession else { return }

        // Expire stale origin-only sessions if user left the station long ago without reaching another station
        if session.lastReachedStationID == nil {
            if distanceToNearestStation > Self.exitCorridorFinalizeRadiusMeters,
               timestamp.timeIntervalSince(session.lastOriginSeenAt) > 45 * 60 {
                snapshot.activeSession = nil
                persistSnapshot()
            }
            return
        }

        guard let reachedAt = session.lastReachedAt else { return }
        let sinceReached = timestamp.timeIntervalSince(reachedAt)

        // Finalize if passive idle timeout elapsed
        if sinceReached >= Self.passiveIdleFinalizeSeconds {
            commitCandidateSession(session)
            persistSnapshot()
            return
        }

        // Finalize if user has walked clear of the station (> 360m away) at non-train speed (< 6 m/s)
        let isWalkingOrStopped = speedMetersPerSecond < 6.0
        if distanceToNearestStation >= Self.exitCorridorFinalizeRadiusMeters,
           isWalkingOrStopped,
           sinceReached >= Self.offCorridorWalkingFinalizeSeconds {
            commitCandidateSession(session)
            persistSnapshot()
        }
    }

    /// Reconciles any pending in-progress ride when returning to foreground or opening Stats.
    func reconcilePendingSession(now: Date = .now, forceCommitIfReachedDestination: Bool = false) {
        guard canPersistCurrentScope, let session = snapshot.activeSession else { return }

        if let reachedAt = session.lastReachedAt, session.lastReachedStationID != nil {
            if forceCommitIfReachedDestination || now.timeIntervalSince(reachedAt) >= Self.passiveIdleFinalizeSeconds {
                commitCandidateSession(session)
                persistSnapshot()
            }
        } else if now.timeIntervalSince(session.lastOriginSeenAt) > Self.maxSessionIdleSeconds {
            snapshot.activeSession = nil
            persistSnapshot()
        }
    }

    /// Attaches an active watched train hint if the user taps the bell icon while waiting at their origin station.
    func attachWatchedTrainHint(
        boardingStationID: String,
        method: TransitMethod?,
        destinationStationID: String?,
        now: Date = .now
    ) {
        guard canPersistCurrentScope, isTrackingEnabled else { return }
        if var session = snapshot.activeSession, session.originStationID == boardingStationID {
            session.watchedMethodHint = method ?? session.watchedMethodHint
            session.watchedDestinationHint = destinationStationID ?? session.watchedDestinationHint
            snapshot.activeSession = session
            persistSnapshot()
        } else if snapshot.activeSession == nil, TransitStation.stationPair(id: boardingStationID) != nil {
            snapshot.activeSession = ActiveRideCandidateSession(
                originStationID: boardingStationID,
                originEnteredAt: now,
                lastOriginSeenAt: now,
                lastReachedStationID: nil,
                lastReachedAt: nil,
                observedStationIDs: [boardingStationID],
                watchedMethodHint: method,
                watchedDestinationHint: destinationStationID
            )
            persistSnapshot()
        }
    }

    // MARK: - Manual Entry, Deletion & Reset

    @discardableResult
    func logManualTrip(
        originStationID: String,
        destinationStationID: String,
        preferredMethod: TransitMethod?,
        startedAt: Date = .now
    ) -> RecordedTransitTrip? {
        guard canPersistCurrentScope else { return nil }
        guard let resolved = LinkCorridorCalculator.resolveTrip(
            originStationID: originStationID,
            destinationStationID: destinationStationID,
            preferredMethod: preferredMethod
        ) else {
            return nil
        }

        let endedAt = startedAt.addingTimeInterval(TimeInterval(resolved.estimatedRideMinutes * 60))
        let trip = RecordedTransitTrip(
            startedAt: startedAt,
            endedAt: endedAt,
            originStationID: resolved.originStationID,
            destinationStationID: resolved.destinationStationID,
            intermediateStationIDs: resolved.intermediateStationIDs,
            transitMethod: resolved.transitMethod,
            distanceMeters: resolved.distanceMeters,
            stopsCount: resolved.stopsCount,
            source: .manualEntry
        )

        recordStationVisitIfNeeded(stationID: trip.originStationID, at: startedAt, forceNewTripArrival: true)
        recordStationVisitIfNeeded(stationID: trip.destinationStationID, at: endedAt, forceNewTripArrival: true)
        appendCompletedTrip(trip)
        persistSnapshot()
        return trip
    }

    func deleteTrip(id: UUID) {
        guard canPersistCurrentScope,
              let index = snapshot.trips.firstIndex(where: { $0.id == id }) else { return }
        let removed = snapshot.trips.remove(at: index)

        snapshot.lifetimeTotalTrips = max(0, snapshot.lifetimeTotalTrips - 1)
        snapshot.lifetimeTotalDistanceMeters = max(0, snapshot.lifetimeTotalDistanceMeters - removed.distanceMeters)
        snapshot.lifetimeTotalDurationSeconds = max(0, snapshot.lifetimeTotalDurationSeconds - removed.durationSeconds)
        snapshot.lifetimeTotalStopsRidden = max(0, snapshot.lifetimeTotalStopsRidden - removed.stopsCount)

        switch removed.transitMethod {
        case .line1:
            snapshot.lifetimeLine1Trips = max(0, snapshot.lifetimeLine1Trips - 1)
        case .line2:
            snapshot.lifetimeLine2Trips = max(0, snapshot.lifetimeLine2Trips - 1)
        case .allRail:
            snapshot.lifetimeSharedCorridorTrips = max(0, snapshot.lifetimeSharedCorridorTrips - 1)
        }

        if var originStats = snapshot.stationStats[removed.originStationID] {
            originStats.boardCount = max(0, originStats.boardCount - 1)
            snapshot.stationStats[removed.originStationID] = originStats
        }
        if var destStats = snapshot.stationStats[removed.destinationStationID] {
            destStats.deboardCount = max(0, destStats.deboardCount - 1)
            snapshot.stationStats[removed.destinationStationID] = destStats
        }
        for midID in removed.intermediateStationIDs {
            if var midStats = snapshot.stationStats[midID] {
                midStats.passThroughCount = max(0, midStats.passThroughCount - 1)
                snapshot.stationStats[midID] = midStats
            }
        }

        persistSnapshot()
    }

    func resetAllStats() {
        snapshot = .empty
        currentNearbyStationID = nil
        if canPersistCurrentScope {
            try? fileManager.removeItem(at: storageURL)
        }
    }

    #if DEBUG
    func seedSampleSeattleStats(now: Date = .now) {
        let samples: [(origin: String, dest: String, method: TransitMethod, hoursAgo: Double)] = [
            ("Roosevelt Station", "Westlake Station", .line1, 74),
            ("Westlake Station", "Roosevelt Station", .line1, 65),
            ("Roosevelt Station", "Bellevue Downtown", .line2, 50),
            ("Bellevue Downtown", "Capitol Hill Station", .line2, 43),
            ("Capitol Hill Station", "Roosevelt Station", .line1, 41),
            ("Roosevelt Station", "SeaTac/Airport Station", .line1, 22),
            ("SeaTac/Airport Station", "University of Washington Station", .line1, 5),
        ]
        for item in samples {
            _ = logManualTrip(
                originStationID: item.origin,
                destinationStationID: item.dest,
                preferredMethod: item.method,
                startedAt: now.addingTimeInterval(-item.hoursAgo * 3600)
            )
        }
    }
    #endif

    // MARK: - Internal State Machine Helpers

    private func applyStationAdvance(
        to session: inout ActiveRideCandidateSession,
        newStationID: String,
        at timestamp: Date
    ) {
        session.lastReachedStationID = newStationID
        session.lastReachedAt = timestamp
        if session.observedStationIDs.last != newStationID {
            session.observedStationIDs.append(newStationID)
        }
    }

    private func isDirectionReversal(originID: String, previousID: String, nextID: String) -> Bool {
        if nextID == originID {
            return true
        }
        guard let leg1 = LinkCorridorCalculator.resolveTrip(originStationID: originID, destinationStationID: previousID),
              let full = LinkCorridorCalculator.resolveTrip(originStationID: originID, destinationStationID: nextID),
              let step = LinkCorridorCalculator.resolveTrip(originStationID: previousID, destinationStationID: nextID) else {
            return false
        }
        return full.stopsCount < (leg1.stopsCount + step.stopsCount)
    }

    private func commitCandidateSession(_ session: ActiveRideCandidateSession) {
        snapshot.activeSession = nil
        guard let destinationID = session.lastReachedStationID,
              let endedAt = session.lastReachedAt,
              destinationID != session.originStationID,
              let resolved = LinkCorridorCalculator.resolveTrip(
                  originStationID: session.originStationID,
                  destinationStationID: destinationID,
                  preferredMethod: inferredMethod(for: session)
              ) else {
            return
        }

        recordStationVisitIfNeeded(stationID: session.originStationID, at: session.originEnteredAt, forceNewTripArrival: false)
        recordStationVisitIfNeeded(stationID: destinationID, at: endedAt, forceNewTripArrival: true)

        let source: TripDetectionSource = (session.watchedMethodHint != nil || session.watchedDestinationHint != nil)
            ? .watchedTrainAssisted
            : .locationAutomatic

        let trip = RecordedTransitTrip(
            startedAt: session.lastOriginSeenAt,
            endedAt: endedAt,
            originStationID: resolved.originStationID,
            destinationStationID: resolved.destinationStationID,
            intermediateStationIDs: resolved.intermediateStationIDs,
            transitMethod: resolved.transitMethod,
            distanceMeters: resolved.distanceMeters,
            stopsCount: resolved.stopsCount,
            source: source
        )
        appendCompletedTrip(trip)
    }

    private func inferredMethod(for session: ActiveRideCandidateSession) -> TransitMethod? {
        if let hint = session.watchedMethodHint, hint == .line1 || hint == .line2 {
            return hint
        }
        for stationID in session.observedStationIDs {
            if let pair = TransitStation.stationPair(id: stationID) {
                if pair.isOnLine1 && !pair.isOnLine2 { return .line1 }
                if pair.isOnLine2 && !pair.isOnLine1 { return .line2 }
            }
        }
        return nil
    }

    private func appendCompletedTrip(_ trip: RecordedTransitTrip) {
        snapshot.lifetimeTotalTrips += 1
        snapshot.lifetimeTotalDistanceMeters += trip.distanceMeters
        snapshot.lifetimeTotalDurationSeconds += trip.durationSeconds
        snapshot.lifetimeTotalStopsRidden += trip.stopsCount

        switch trip.transitMethod {
        case .line1:
            snapshot.lifetimeLine1Trips += 1
        case .line2:
            snapshot.lifetimeLine2Trips += 1
        case .allRail:
            snapshot.lifetimeSharedCorridorTrips += 1
        }

        var originStats = snapshot.stationStats[trip.originStationID]
            ?? StationRidershipStats(stationID: trip.originStationID)
        originStats.boardCount += 1
        if originStats.visitCount == 0 {
            originStats.visitCount = 1
        }
        originStats.lastVisitedAt = maxDate(originStats.lastVisitedAt, trip.startedAt)
        snapshot.stationStats[trip.originStationID] = originStats

        var destStats = snapshot.stationStats[trip.destinationStationID]
            ?? StationRidershipStats(stationID: trip.destinationStationID)
        destStats.deboardCount += 1
        if destStats.visitCount == 0 {
            destStats.visitCount = 1
        }
        destStats.lastVisitedAt = maxDate(destStats.lastVisitedAt, trip.endedAt)
        snapshot.stationStats[trip.destinationStationID] = destStats

        for midID in trip.intermediateStationIDs {
            var midStats = snapshot.stationStats[midID] ?? StationRidershipStats(stationID: midID)
            midStats.passThroughCount += 1
            snapshot.stationStats[midID] = midStats
        }

        snapshot.trips.insert(trip, at: 0)
        snapshot.trips.sort { $0.startedAt > $1.startedAt }
        if snapshot.trips.count > RideStatsSnapshot.maxStoredRecentTrips {
            snapshot.trips = Array(snapshot.trips.prefix(RideStatsSnapshot.maxStoredRecentTrips))
        }
    }

    private func recordStationVisitIfNeeded(
        stationID: String,
        at timestamp: Date,
        forceNewTripArrival: Bool
    ) {
        let lastVisit = snapshot.lastVisitTimestampByStation[stationID]
        let shouldIncrement: Bool
        if let lastVisit {
            let delta = timestamp.timeIntervalSince(lastVisit)
            if forceNewTripArrival {
                shouldIncrement = delta >= 90
            } else {
                shouldIncrement = delta >= Self.visitDeduplicationCooldownSeconds
            }
        } else {
            shouldIncrement = true
        }

        var stats = snapshot.stationStats[stationID] ?? StationRidershipStats(stationID: stationID)
        if shouldIncrement {
            stats.visitCount += 1
            snapshot.lastVisitTimestampByStation[stationID] = timestamp
        }
        stats.lastVisitedAt = maxDate(stats.lastVisitedAt, timestamp)
        snapshot.stationStats[stationID] = stats
    }

    private func maxDate(_ lhs: Date?, _ rhs: Date) -> Date {
        guard let lhs else { return rhs }
        return max(lhs, rhs)
    }

    // MARK: - Persistence

    private static func loadSnapshot(from url: URL, fileManager: FileManager) -> RideStatsSnapshot {
        guard fileManager.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(RideStatsSnapshot.self, from: data) else {
            return .empty
        }
        return decoded
    }

    private func persistSnapshot() {
        guard canPersistCurrentScope else { return }
        let directory = storageURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: directory.path) {
            try? fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        if let encoded = try? JSONEncoder().encode(snapshot) {
            try? encoded.write(to: storageURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }
}

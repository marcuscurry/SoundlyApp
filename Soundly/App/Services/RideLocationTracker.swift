import CoreLocation
import Foundation
import Observation
import UIKit

/// Coordinates battery-efficient CoreLocation tracking (foreground updates + rolling 19-station
/// `CLCircularRegion` geofencing & significant-change monitoring when `"Always"` is granted)
/// strictly when the active signed-in user has opted into Ride Stats.
@MainActor
@Observable
final class RideLocationTracker: NSObject {
    static let shared = RideLocationTracker()

    nonisolated private static let regionIdentifierPrefix = "soundly.station."
    nonisolated private static let maxMonitoredStationRegions = 19
    nonisolated private static let geofenceRefreshDistanceThreshold: CLLocationDistance = 1_800

    private(set) var authorizationStatus: CLAuthorizationStatus
    private(set) var isReducedAccuracy: Bool
    private(set) var monitoredRegionCount: Int = 0

    @ObservationIgnored private let locationManager = CLLocationManager()
    @ObservationIgnored private let statsStore: RideStatsStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var isAppInForeground: Bool = true
    @ObservationIgnored private var lastGeofenceAnchorLocation: CLLocation?

    init(
        statsStore: RideStatsStore? = nil,
        defaults: UserDefaults = SharedStore.defaults
    ) {
        self.statsStore = statsStore ?? .shared
        self.defaults = defaults
        self.authorizationStatus = locationManager.authorizationStatus
        self.isReducedAccuracy = locationManager.accuracyAuthorization == .reducedAccuracy
        super.init()

        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        locationManager.distanceFilter = 45
        locationManager.pausesLocationUpdatesAutomatically = true
        locationManager.activityType = .otherNavigation
    }

    nonisolated deinit {}

    // MARK: - Authorization Helpers

    var isWhenInUseOrAlwaysAuthorized: Bool {
        authorizationStatus == .authorizedWhenInUse || authorizationStatus == .authorizedAlways
    }

    var isAlwaysAuthorized: Bool {
        authorizationStatus == .authorizedAlways
    }

    var trackingModeSummaryText: String {
        guard statsStore.isTrackingEnabled else {
            return "Off · Opt-in on-device tracking"
        }
        switch authorizationStatus {
        case .authorizedAlways:
            return "Active · Automatic background & foreground"
        case .authorizedWhenInUse:
            return "While Using App · Allow 'Always' for pocket rides"
        case .denied, .restricted:
            return "Paused · Location turned off in iOS Settings"
        case .notDetermined:
            return "Needs Location Permission"
        @unknown default:
            return "Location status unavailable"
        }
    }

    // MARK: - User & Session Actions

    /// Switches `RideStatsStore` to `uid`'s isolated on-device file and updates CoreLocation monitoring
    /// to match `uid`'s opt-in preference (stopping all monitoring immediately on sign-out).
    func handleActiveUserChange(uid: String?) {
        statsStore.setActiveUser(uid: uid)
        syncMonitoringState()
    }

    /// Stops all CoreLocation monitoring and clears active user state (used on sign-out and account deletion).
    func stopMonitoringAndDeactivate() {
        stopAllMonitoring()
        statsStore.setActiveUser(uid: nil)
    }

    func setTrackingEnabled(_ enabled: Bool) {
        statsStore.setTrackingEnabled(enabled)
        if enabled {
            if authorizationStatus == .notDetermined {
                locationManager.requestWhenInUseAuthorization()
            }
            syncMonitoringState()
        } else {
            stopAllMonitoring()
        }
    }

    func requestLocationPermissionOrSettings() {
        switch authorizationStatus {
        case .notDetermined:
            locationManager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse:
            requestAlwaysUpgradeOrOpenSettings()
        case .denied, .restricted, .authorizedAlways:
            openSystemSettings()
        @unknown default:
            openSystemSettings()
        }
    }

    func requestAlwaysUpgradeOrOpenSettings() {
        guard authorizationStatus == .authorizedWhenInUse else {
            if authorizationStatus == .notDetermined {
                locationManager.requestWhenInUseAuthorization()
            } else {
                openSystemSettings()
            }
            return
        }

        let alreadyPrompted = defaults.bool(forKey: SharedStore.rideStatsPromptedAlwaysKey)
        if !alreadyPrompted {
            defaults.set(true, forKey: SharedStore.rideStatsPromptedAlwaysKey)
            var didPresentSystemDialog = false
            let observer = NotificationCenter.default.addObserver(
                forName: UIApplication.willResignActiveNotification,
                object: nil,
                queue: .main
            ) { _ in
                didPresentSystemDialog = true
            }
            locationManager.requestAlwaysAuthorization()
            // If iOS suppresses the Always upgrade dialog (e.g. during a temporary "Allow Once" session),
            // fall back automatically to iOS Settings so tapping "Enable Always" never silently no-ops.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(650))
                NotificationCenter.default.removeObserver(observer)
                if !didPresentSystemDialog, self?.authorizationStatus != .authorizedAlways {
                    self?.openSystemSettings()
                }
            }
        } else {
            openSystemSettings()
        }
    }

    func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    // MARK: - App Lifecycle Hooks

    func handleScenePhaseChange(isActive: Bool) {
        isAppInForeground = isActive
        authorizationStatus = locationManager.authorizationStatus
        isReducedAccuracy = locationManager.accuracyAuthorization == .reducedAccuracy

        if isActive {
            statsStore.reconcilePendingSession()
        }
        syncMonitoringState()
    }

    func syncMonitoringState() {
        authorizationStatus = locationManager.authorizationStatus
        isReducedAccuracy = locationManager.accuracyAuthorization == .reducedAccuracy

        guard statsStore.activeUID != nil,
              statsStore.isTrackingEnabled,
              isWhenInUseOrAlwaysAuthorized else {
            stopAllMonitoring()
            return
        }

        if isAppInForeground {
            locationManager.startUpdatingLocation()
        } else {
            locationManager.stopUpdatingLocation()
        }

        if isAlwaysAuthorized && CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) {
            if CLLocationManager.significantLocationChangeMonitoringAvailable() {
                locationManager.startMonitoringSignificantLocationChanges()
            }
            refreshNearestStationGeofencesIfNeeded(around: locationManager.location, force: monitoredRegionCount == 0)
        } else {
            stopBackgroundGeofencingOnly()
        }
    }

    // MARK: - Internal Monitoring Management

    private func stopAllMonitoring() {
        locationManager.stopUpdatingLocation()
        stopBackgroundGeofencingOnly()
    }

    private func stopBackgroundGeofencingOnly() {
        if CLLocationManager.significantLocationChangeMonitoringAvailable() {
            locationManager.stopMonitoringSignificantLocationChanges()
        }
        for region in locationManager.monitoredRegions where region.identifier.hasPrefix(Self.regionIdentifierPrefix) {
            locationManager.stopMonitoring(for: region)
        }
        monitoredRegionCount = 0
        lastGeofenceAnchorLocation = nil
    }

    private func refreshNearestStationGeofencesIfNeeded(around candidateLocation: CLLocation?, force: Bool) {
        guard statsStore.activeUID != nil,
              statsStore.isTrackingEnabled,
              isAlwaysAuthorized,
              CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self) else {
            return
        }

        let anchor = candidateLocation ?? fallbackAnchorLocation()
        if !force,
           let lastAnchor = lastGeofenceAnchorLocation,
           anchor.distance(from: lastAnchor) < Self.geofenceRefreshDistanceThreshold,
           monitoredRegionCount > 0 {
            return
        }

        lastGeofenceAnchorLocation = anchor

        let nearestStations = TransitStation.allStationPairs
            .sorted { $0.distance(from: anchor) < $1.distance(from: anchor) }
            .prefix(Self.maxMonitoredStationRegions)

        let desiredIdentifiers = Set(nearestStations.map { Self.regionIdentifier(forStationID: $0.id) })

        for existing in locationManager.monitoredRegions where existing.identifier.hasPrefix(Self.regionIdentifierPrefix) {
            if !desiredIdentifiers.contains(existing.identifier) {
                locationManager.stopMonitoring(for: existing)
            }
        }

        let currentlyMonitoredIDs = Set(locationManager.monitoredRegions.map(\.identifier))
        let maxRadius = min(RideStatsStore.stationCaptureRadiusMeters, locationManager.maximumRegionMonitoringDistance)

        for station in nearestStations {
            let identifier = Self.regionIdentifier(forStationID: station.id)
            guard !currentlyMonitoredIDs.contains(identifier),
                  let center = station.centerCoordinate else {
                continue
            }
            let region = CLCircularRegion(
                center: center,
                radius: max(100, maxRadius),
                identifier: identifier
            )
            region.notifyOnEntry = true
            region.notifyOnExit = true
            locationManager.startMonitoring(for: region)
        }

        monitoredRegionCount = locationManager.monitoredRegions
            .filter { $0.identifier.hasPrefix(Self.regionIdentifierPrefix) }
            .count
    }

    private func fallbackAnchorLocation() -> CLLocation {
        if let selectedStationID = defaults.string(forKey: SharedStore.selectedStationIDKey),
           let selectedStation = TransitStation.stationPair(id: selectedStationID),
           let stationLocation = selectedStation.location {
            return stationLocation
        }
        return CLLocation(latitude: 47.6116, longitude: -122.3366)
    }

    private func currentWatchedTrainHint() -> (method: TransitMethod?, destinationID: String?)? {
        guard let activeWatch = TripWatchStore.shared.activeWatch else { return nil }
        switch activeWatch.source {
        case .home(_, let method):
            return (method, nil)
        case .savedRoute(let routeID, _):
            let rawRoutes = defaults.string(forKey: SharedStore.savedRoutesKey) ?? "[]"
            let matchedRoute = SavedRoute.decodeList(from: rawRoutes).first { $0.id == routeID }
            return (matchedRoute?.transitMethod ?? activeWatch.watchedArrival.transitMethod, matchedRoute?.destinationStationID)
        }
    }

    nonisolated static func regionIdentifier(forStationID stationID: String) -> String {
        "\(regionIdentifierPrefix)\(stationID)"
    }

    nonisolated static func stationID(fromRegionIdentifier identifier: String) -> String? {
        guard identifier.hasPrefix(regionIdentifierPrefix) else { return nil }
        let id = String(identifier.dropFirst(regionIdentifierPrefix.count))
        return id.isEmpty ? nil : id
    }
}

// MARK: - CLLocationManagerDelegate

extension RideLocationTracker: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            self.authorizationStatus = manager.authorizationStatus
            self.isReducedAccuracy = manager.accuracyAuthorization == .reducedAccuracy
            self.syncMonitoringState()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard !locations.isEmpty else { return }
        Task { @MainActor in
            guard self.statsStore.activeUID != nil, self.statsStore.isTrackingEnabled else { return }
            let hint = self.currentWatchedTrainHint()
            for loc in locations where abs(loc.timestamp.timeIntervalSinceNow) < 180 {
                self.statsStore.processLocation(loc, watchedHint: hint)
            }
            if let latest = locations.last {
                self.refreshNearestStationGeofencesIfNeeded(around: latest, force: false)
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        guard let stationID = Self.stationID(fromRegionIdentifier: region.identifier) else { return }
        Task { @MainActor in
            guard self.statsStore.activeUID != nil, self.statsStore.isTrackingEnabled else { return }
            let hint = self.currentWatchedTrainHint()
            self.statsStore.processStationObservation(stationID: stationID, at: .now, watchedHint: hint)
            if let pair = TransitStation.stationPair(id: stationID), let loc = pair.location {
                self.refreshNearestStationGeofencesIfNeeded(around: loc, force: false)
            }
            manager.requestLocation()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        guard Self.stationID(fromRegionIdentifier: region.identifier) != nil else { return }
        Task { @MainActor in
            guard self.statsStore.activeUID != nil, self.statsStore.isTrackingEnabled else { return }
            manager.requestLocation()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Ignore transient kCLErrorLocationUnknown during tunnel transits
    }
}

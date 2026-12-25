import Combine
import CoreLocation
import Foundation

@MainActor
final class UserLocationStore: NSObject, ObservableObject {
    @Published private(set) var authorizationStatus: CLAuthorizationStatus
    @Published private(set) var location: CLLocation?
    @Published private(set) var isRefiningLocation = false
    @Published private(set) var lastErrorMessage: String?

    static let targetHorizontalAccuracy: CLLocationAccuracy = 50

    private let locationManager = CLLocationManager()
    private var bestLocation: CLLocation?
    private var refinementTask: Task<Void, Never>?

    override init() {
        authorizationStatus = locationManager.authorizationStatus
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBest
        locationManager.distanceFilter = 10
        locationManager.pausesLocationUpdatesAutomatically = true
    }

    var isAuthorized: Bool {
        authorizationStatus == .authorizedWhenInUse || authorizationStatus == .authorizedAlways
    }

    func requestAuthorizationIfNeeded() {
        switch authorizationStatus {
        case .notDetermined:
            locationManager.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorizedWhenInUse:
            requestLocation()
        case .denied, .restricted:
            break
        @unknown default:
            break
        }
    }

    func requestLocation() {
        guard isAuthorized else { return }
        bestLocation = location?.isUsable == true ? location : nil
        lastErrorMessage = nil
        isRefiningLocation = true

        refinementTask?.cancel()
        locationManager.startUpdatingLocation()

        refinementTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }

            await MainActor.run {
                self?.finishLocationRefinement()
            }
        }
    }

    private func finishLocationRefinement() {
        locationManager.stopUpdatingLocation()
        refinementTask?.cancel()
        refinementTask = nil

        if let bestLocation {
            location = bestLocation
        }

        bestLocation = nil
        isRefiningLocation = false
    }

    nonisolated deinit {}
}

extension UserLocationStore: CLLocationManagerDelegate {
    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            authorizationStatus = manager.authorizationStatus
            if isAuthorized {
                requestLocation()
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let usableLocations = locations.filter(\.isUsable)
        guard !usableLocations.isEmpty else { return }
 
        Task { @MainActor in
            for candidateLocation in usableLocations {
                if bestLocation == nil || candidateLocation.horizontalAccuracy < bestLocation!.horizontalAccuracy {
                    bestLocation = candidateLocation
                }
            }
 
            lastErrorMessage = nil
 
            let isAccurateEnough = manager.accuracyAuthorization == .reducedAccuracy
                || (bestLocation?.horizontalAccuracy ?? Double.greatestFiniteMagnitude) <= Self.targetHorizontalAccuracy
 
            if let bestLocation, isAccurateEnough {
                location = bestLocation
                finishLocationRefinement()
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            finishLocationRefinement()
            lastErrorMessage = error.localizedDescription
        }
    }
}

private extension CLLocation {
    nonisolated var isUsable: Bool {
        horizontalAccuracy >= 0 && abs(timestamp.timeIntervalSinceNow) < 60
    }
}

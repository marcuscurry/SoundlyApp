import MapKit
import Network
import SwiftUI

/// Invisible map that sweeps the Link corridor at a few zoom levels once per launch so MapKit
/// fetches and caches tiles before the rider pans the Saved Routes map (avoids gray tiles / pop-in).
/// Uses the same style as `SeattleTransitMapCanvas` so cached tiles are reused.
struct MapTileWarmer: View {
    @State private var isReadyToMountMap = false

    var body: some View {
        Group {
            if isReadyToMountMap {
                MapTileWarmerRepresentable()
            } else {
                Color.clear
            }
        }
        .task {
            guard !isReadyToMountMap,
                  ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
            // Defer MKMapView + VectorKit Metal setup until launch and initial interactions settle.
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            isReadyToMountMap = true
        }
    }
}

private struct MapTileWarmerRepresentable: UIViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MKMapView {
        let map = MKMapView(frame: CGRect(x: 0, y: 0, width: 390, height: 780))
        let config = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        config.pointOfInterestFilter = .excludingAll
        config.showsTraffic = false
        map.preferredConfiguration = config
        map.isUserInteractionEnabled = false
        map.alpha = 0.01
        map.delegate = context.coordinator
        context.coordinator.start(map)
        return map
    }

    func updateUIView(_ uiView: MKMapView, context: Context) {}

    static func dismantleUIView(_ uiView: MKMapView, coordinator: Coordinator) {
        coordinator.cancel()
    }

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate {
        private static var didWarmThisLaunch = false
        private var task: Task<Void, Never>?

        // Link corridor (Federal Way → Lynnwood/Redmond) incl. margin.
        private let minLat = 47.30, maxLat = 47.83
        private let minLon = -122.42, maxLon = -122.08

        func cancel() { task?.cancel() }

        func start(_ map: MKMapView) {
            guard !Self.didWarmThisLaunch,
                  ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
            Self.didWarmThisLaunch = true

            task = Task { [weak map] in
                // Let launch and first screen finish first.
                try? await Task.sleep(for: .seconds(1.5))
                guard await Self.isNetworkSuitable() else { return }

                // Coarse → fine so overview tiles land first.
                for span in [0.30, 0.12, 0.05] {
                    for center in Self.centers(span: span, minLat: minLat, maxLat: maxLat, minLon: minLon, maxLon: maxLon) {
                        if Task.isCancelled { return }
                        guard let map else { return }
                        map.setRegion(
                            MKCoordinateRegion(
                                center: center,
                                span: MKCoordinateSpan(latitudeDelta: span, longitudeDelta: span)
                            ),
                            animated: false
                        )
                        try? await Task.sleep(for: .milliseconds(650))
                    }
                }
            }
        }

        private static func centers(
            span: Double, minLat: Double, maxLat: Double, minLon: Double, maxLon: Double
        ) -> [CLLocationCoordinate2D] {
            var result: [CLLocationCoordinate2D] = []
            let step = span * 0.8
            var lat = minLat + span / 2
            while lat - span / 2 < maxLat {
                var lon = minLon + span / 2
                while lon - span / 2 < maxLon {
                    result.append(CLLocationCoordinate2D(latitude: lat, longitude: lon))
                    lon += step
                }
                lat += step
            }
            return result
        }

        /// Skip warming on cellular/Low Data Mode to avoid spending the rider's data.
        private static func isNetworkSuitable() async -> Bool {
            await withCheckedContinuation { continuation in
                let monitor = NWPathMonitor()
                let queue = DispatchQueue(label: "soundly.tilewarmer.path")
                let box = ResumeOnce(continuation)
                monitor.pathUpdateHandler = { path in
                    let ok = path.status == .satisfied && !path.isConstrained && !path.isExpensive
                    monitor.cancel()
                    box.resume(ok)
                }
                monitor.start(queue: queue)
            }
        }

        nonisolated private final class ResumeOnce: @unchecked Sendable {
            private let lock = NSLock()
            private var continuation: CheckedContinuation<Bool, Never>?
            nonisolated init(_ c: CheckedContinuation<Bool, Never>) { continuation = c }
            nonisolated func resume(_ value: Bool) {
                lock.lock(); defer { lock.unlock() }
                continuation?.resume(returning: value)
                continuation = nil
            }
        }
    }
}

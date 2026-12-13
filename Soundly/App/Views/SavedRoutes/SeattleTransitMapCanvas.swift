import CoreLocation
import MapKit
import SwiftUI

/// High-craft Apple Maps canvas for Sound Transit Link Light Rail routes in Greater Seattle.
///
/// Features:
/// - Muted, POI-free Apple Maps base so rail lines read clearly like a dedicated transit map.
/// - Corridor-accurate waypoints + centripetal Catmull-Rom spline smoothing (no jagged cuts across water).
/// - Subtle full-system ghost spine for spatial context + dual-stroke cased active route polyline.
/// - Intermediate station ticks and custom Liquid Glass Origin ("BOARD") / Destination ("ARRIVE") callouts.
/// - Viewport-aware `.safeAreaPadding(.bottom, bottomSafePadding)` so routes frame cleanly above bottom cards.
struct SeattleTransitMapCanvas: View {
    let route: SavedRoute?
    var bottomSafePadding: CGFloat = 0
    var topSafePadding: CGFloat = 0
    var isInteractive: Bool = true
    /// Increment to request an animated re-center on the route (driven by an external button).
    var recenterTrigger: Int = 0
    /// Reports whether the user has moved far enough from the route for a re-center to be useful.
    var onNeedsRecenterChange: ((Bool) -> Void)?

    /// How far (pts) to let the map's legal/logo area sit below `bottomSafePadding`, so the
    /// Apple Maps logo hugs the bottom instead of floating above the card carousel.
    private static let logoDrop: CGFloat = 80
    private var mapBottomPadding: CGFloat { max(0, bottomSafePadding - Self.logoDrop) }
    @Environment(\.colorScheme) private var colorScheme

    private static let defaultSeattleRegion = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 47.6120, longitude: -122.3180),
        span: MKCoordinateSpan(latitudeDelta: 0.19, longitudeDelta: 0.19)
    )

    private static let greaterSeattleBounds = MKCoordinateRegion(
        center: CLLocationCoordinate2D(latitude: 47.5750, longitude: -122.2450),
        span: MKCoordinateSpan(latitudeDelta: 0.72, longitudeDelta: 0.62)
    )

    @State private var cameraPosition: MapCameraPosition = .region(defaultSeattleRegion)
    @State private var visibleRegion: MKCoordinateRegion?

    /// True when the user has panned/zoomed far enough from the framed route that a recenter is useful.
    private var shouldShowRecenter: Bool {
        guard isInteractive, route != nil, let visible = visibleRegion else { return false }
        let target = targetRegion()
        let dLat = abs(visible.center.latitude - target.center.latitude) / max(visible.span.latitudeDelta, 1e-6)
        let dLon = abs(visible.center.longitude - target.center.longitude) / max(visible.span.longitudeDelta, 1e-6)
        let zoomRatio = visible.span.latitudeDelta / max(target.span.latitudeDelta, 1e-6)
        return dLat > 0.3 || dLon > 0.3 || zoomRatio > 2.2 || zoomRatio < 0.45
    }

    // Precomputed smoothed full-system tracks for subtle network context
    private static let smoothedLine1Spine: [CLLocationCoordinate2D] = buildCorridorSpline(
        stations: TransitStation.line1StationPairs
    )

    private static let smoothedLine2Spine: [CLLocationCoordinate2D] = buildCorridorSpline(
        stations: TransitStation.line2StationPairs
    )

    /// Canonical north-to-south station slice so polyline geometry and midpoint arrow anchors
    /// stay 100% stable (never torn down or redrawn) when swapping route direction.
    private var canonicalStationsSlice: [TransitStationPair] {
        guard let route else { return [] }
        let stations = TransitStation.stationPairs(for: route.transitMethod)
        guard let originIndex = stations.firstIndex(where: { $0.id == route.originStationID }),
              let destinationIndex = stations.firstIndex(where: { $0.id == route.destinationStationID }),
              originIndex != destinationIndex else {
            return []
        }

        let low = min(originIndex, destinationIndex)
        let high = max(originIndex, destinationIndex)
        return Array(stations[low...high])
    }

    private var isTravelingReverseOfCanonical: Bool {
        guard let route else { return false }
        let stations = TransitStation.stationPairs(for: route.transitMethod)
        guard let originIndex = stations.firstIndex(where: { $0.id == route.originStationID }),
              let destinationIndex = stations.firstIndex(where: { $0.id == route.destinationStationID }) else {
            return false
        }
        return originIndex > destinationIndex
    }

    private var activeSmoothedRouteCoordinates: [CLLocationCoordinate2D] {
        guard canonicalStationsSlice.count >= 2 else { return [] }
        return Self.cachedSpline(stations: canonicalStationsSlice)
    }

    private static let splineCache = SplineCache()

    private final class SplineCache: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String: [CLLocationCoordinate2D]] = [:]
        func value(for key: String, build: () -> [CLLocationCoordinate2D]) -> [CLLocationCoordinate2D] {
            lock.lock(); defer { lock.unlock() }
            if let hit = storage[key] { return hit }
            let built = build()
            storage[key] = built
            return built
        }
    }

    private static func cachedSpline(stations: [TransitStationPair]) -> [CLLocationCoordinate2D] {
        let key = stations.map(\.id).joined(separator: "|")
        return splineCache.value(for: key) { buildCorridorSpline(stations: stations) }
    }

    /// Call at launch (off the main thread) so the first visit to the map tab doesn't compute splines.
    static func prewarm() {
        _ = smoothedLine1Spine
        _ = smoothedLine2Spine
    }

    private var intermediateStations: [TransitStationPair] {
        guard canonicalStationsSlice.count > 2 else { return [] }
        return Array(canonicalStationsSlice.dropFirst().dropLast())
    }

    private struct EndpointMapMarker: Identifiable {
        let id: String
        let roleLabel: String
        let stationName: String
        let coordinate: CLLocationCoordinate2D
        let isDestination: Bool
    }

    private struct DirectionChevronMarker: Identifiable {
        let id: String
        let coordinate: CLLocationCoordinate2D
        let headingDegrees: Double
    }

    private var originStation: TransitStationPair? {
        route?.originStation
    }

    private var destinationStation: TransitStationPair? {
        route?.destinationStation
    }

    /// Keyed stably by `(route.id, station.id)` and ordered deterministically so swapping direction
    /// morphs BOARD <-> ARRIVE badges in-place at each station without removing/re-adding pins.
    private var endpointMarkers: [EndpointMapMarker] {
        guard let route,
              let first = canonicalStationsSlice.first,
              let last = canonicalStationsSlice.last,
              first.id != last.id else {
            return []
        }

        return [first, last].compactMap { station in
            guard let coord = station.location?.coordinate else { return nil }
            let isDest = (station.id == route.destinationStationID)
            return EndpointMapMarker(
                id: "\(route.id)-station-\(station.id)",
                roleLabel: isDest ? "ARRIVE" : "BOARD",
                stationName: Self.compactStationName(station.name),
                coordinate: coord,
                isDestination: isDest
            )
        }
    }

    /// Anchored to stable positions on `canonicalStationsSlice` so swapping direction smoothly
    /// rotates the arrow 180° in-place without jumping or reloading the annotation.
    private var directionChevronMarkers: [DirectionChevronMarker] {
        guard let route else { return [] }
        let coords = activeSmoothedRouteCoordinates
        guard coords.count >= 4 else { return [] }

        let fractions: [Double] = canonicalStationsSlice.count >= 5 ? [0.34, 0.66] : [0.50]
        return fractions.enumerated().compactMap { offset, fraction in
            let idx = min(max(1, Int(Double(coords.count - 1) * fraction)), coords.count - 2)
            let fromPt = isTravelingReverseOfCanonical ? coords[idx + 1] : coords[idx - 1]
            let toPt = isTravelingReverseOfCanonical ? coords[idx - 1] : coords[idx + 1]
            let midLatRadians = ((fromPt.latitude + toPt.latitude) * 0.5) * .pi / 180.0
            let dx = (toPt.longitude - fromPt.longitude) * cos(midLatRadians)
            let dy = toPt.latitude - fromPt.latitude
            guard abs(dx) > 1e-7 || abs(dy) > 1e-7 else { return nil }

            let heading = atan2(dx, dy) * 180.0 / .pi
            return DirectionChevronMarker(
                id: "\(route.id)-flow-\(offset)",
                coordinate: coords[idx],
                headingDegrees: heading
            )
        }
    }

    private var routeCoreColor: Color {
        Self.lineColor(for: route?.transitMethod ?? .line1)
    }

    private var routeCasingColor: Color {
        colorScheme == .dark
            ? Color.black.opacity(0.88)
            : Color.white.opacity(0.96)
    }

    private var ghostSpineColor: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.18)
            : Color.primary.opacity(0.16)
    }

    var body: some View {
        Map(
            position: $cameraPosition,
            bounds: MapCameraBounds(
                centerCoordinateBounds: Self.greaterSeattleBounds,
                minimumDistance: 2_000,
                maximumDistance: 180_000
            ),
            interactionModes: isInteractive ? .all : []
        ) {
            // 1. Subtle background rail network context (1 Line & 2 Line ghost spines)
            if Self.smoothedLine1Spine.count >= 2 {
                MapPolyline(coordinates: Self.smoothedLine1Spine)
                    .stroke(
                        ghostSpineColor,
                        style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round)
                    )
            }

            if Self.smoothedLine2Spine.count >= 2 {
                MapPolyline(coordinates: Self.smoothedLine2Spine)
                    .stroke(
                        ghostSpineColor,
                        style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round)
                    )
            }

            // 2. Active route corridor: outer glow + crisp casing + vibrant Sound Transit core
            if activeSmoothedRouteCoordinates.count >= 2 {
                MapPolyline(coordinates: activeSmoothedRouteCoordinates)
                    .stroke(
                        routeCoreColor.opacity(colorScheme == .dark ? 0.34 : 0.22),
                        style: StrokeStyle(lineWidth: 14, lineCap: .round, lineJoin: .round)
                    )

                MapPolyline(coordinates: activeSmoothedRouteCoordinates)
                    .stroke(
                        routeCasingColor,
                        style: StrokeStyle(lineWidth: 9.5, lineCap: .round, lineJoin: .round)
                    )

                MapPolyline(coordinates: activeSmoothedRouteCoordinates)
                    .stroke(
                        routeCoreColor,
                        style: StrokeStyle(lineWidth: 5.5, lineCap: .round, lineJoin: .round)
                    )
            }

            // 3. Intermediate station ticks along the rider's trip
            ForEach(intermediateStations) { station in
                if let coord = station.location?.coordinate {
                    Annotation("", coordinate: coord, anchor: .center) {
                        Circle()
                            .fill(colorScheme == .dark ? Color(.systemGray6) : .white)
                            .frame(width: 8.5, height: 8.5)
                            .overlay {
                                Circle()
                                    .strokeBorder(routeCoreColor, lineWidth: 2.2)
                            }
                            .shadow(color: .black.opacity(0.22), radius: 2, y: 1)
                            .id("\(route?.id ?? "route")-mid-\(station.id)")
                    }
                }
            }

            // 4. Directional flow arrows along the active corridor (flip 180° immediately on Swap)
            ForEach(directionChevronMarkers) { arrow in
                Annotation("", coordinate: arrow.coordinate, anchor: .center) {
                    ZStack {
                        Circle()
                            .fill(routeCoreColor)
                            .frame(width: 17, height: 17)
                            .overlay {
                                Circle()
                                    .strokeBorder(routeCasingColor, lineWidth: 2)
                            }
                            .shadow(color: .black.opacity(0.22), radius: 2, y: 1)

                        Image(systemName: "location.north.fill")
                            .font(.system(size: 8.5, weight: .black))
                            .foregroundStyle(.white)
                            .rotationEffect(.degrees(arrow.headingDegrees))
                            .animation(.smooth(duration: 0.32), value: arrow.headingDegrees)
                    }
                }
            }

            // 5. Origin ("BOARD") & Destination ("ARRIVE") station roundels + callout pills
            ForEach(endpointMarkers) { marker in
                Annotation("", coordinate: marker.coordinate, anchor: .bottom) {
                    TransitEndpointCalloutPin(
                        roleLabel: marker.roleLabel,
                        stationName: marker.stationName,
                        accentColor: routeCoreColor,
                        isDestination: marker.isDestination
                    )
                }
            }
        }
        .mapStyle(
            .standard(
                elevation: .flat,
                emphasis: .muted,
                pointsOfInterest: .excludingAll,
                showsTraffic: false
            )
        )
        .mapControls {
            // Keep map canvas clean without cluttered default floating compass/pitch buttons
        }
        .safeAreaPadding(.top, topSafePadding)
        .safeAreaPadding(.bottom, mapBottomPadding)
        // Apply padding instantly (no layout animation) and let only the camera animate,
        // so entering/leaving map mode doesn't double-animate the map.
        .transaction(value: bottomSafePadding) { $0.animation = nil }
        .onMapCameraChange(frequency: .onEnd) { context in
            visibleRegion = context.region
        }
        .onChange(of: shouldShowRecenter) { _, newValue in
            onNeedsRecenterChange?(newValue)
        }
        .onChange(of: recenterTrigger) {
            updateCamera(animated: true)
        }
        .onAppear {
            updateCamera(animated: false)
        }
        .onChange(of: route) {
            updateCamera(animated: true)
        }
        .onChange(of: Int(bottomSafePadding / 24)) {
            updateCamera(animated: true)
        }
    }

    private func updateCamera(animated: Bool) {
        let region = targetRegion()
        if animated {
            withAnimation(.smooth(duration: 0.5)) {
                cameraPosition = .region(region)
            }
        } else {
            cameraPosition = .region(region)
        }
    }

    private func targetRegion() -> MKCoordinateRegion {
        let coords = activeSmoothedRouteCoordinates.isEmpty
            ? [originStation?.location?.coordinate, destinationStation?.location?.coordinate].compactMap { $0 }
            : activeSmoothedRouteCoordinates

        let targetRegion: MKCoordinateRegion
        if coords.count >= 2 {
            let lats = coords.map(\.latitude)
            let lons = coords.map(\.longitude)
            let minLat = lats.min() ?? 47.60
            let maxLat = lats.max() ?? 47.62
            let minLon = lons.min() ?? -122.34
            let maxLon = lons.max() ?? -122.31

            let latSpan = max((maxLat - minLat) * 1.48, 0.032)
            let lonSpan = max((maxLon - minLon) * 1.55, 0.038)

            // Extra slight upward breathing room for endpoint callout pills anchored above pins.
            // Compensate for the reduced bottom padding (logo drop) so the route stays framed above the cards.
            let logoCompensation = bottomSafePadding > 0 ? latSpan * 0.07 : 0
            let center = CLLocationCoordinate2D(
                latitude: (minLat + maxLat) / 2.0 + latSpan * 0.05 - logoCompensation,
                longitude: (minLon + maxLon) / 2.0
            )
            targetRegion = MKCoordinateRegion(
                center: center,
                span: MKCoordinateSpan(latitudeDelta: latSpan, longitudeDelta: lonSpan)
            )
        } else if let single = coords.first {
            targetRegion = MKCoordinateRegion(
                center: single,
                span: MKCoordinateSpan(latitudeDelta: 0.05, longitudeDelta: 0.05)
            )
        } else {
            targetRegion = Self.defaultSeattleRegion
        }
        return targetRegion
    }

    static func lineColor(for method: TransitMethod) -> Color {
        switch method {
        case .line1:
            return Color(red: 0.16, green: 0.66, blue: 0.22)
        case .line2:
            return Color(red: 0.0, green: 0.56, blue: 0.88)
        case .allRail:
            return Color.accentColor
        }
    }

    static func compactStationName(_ fullName: String) -> String {
        fullName
            .replacingOccurrences(of: " International Boulevard Station", with: " Intl Blvd")
            .replacingOccurrences(of: "International District/Chinatown Station", with: "Intl District")
            .replacingOccurrences(of: "University of Washington Station", with: "UW")
            .replacingOccurrences(of: "Federal Way Downtown Station", with: "Federal Way")
            .replacingOccurrences(of: " Station", with: "")
    }

    // MARK: - Corridor Waypoints & Centripetal Catmull-Rom Spline

    /// Injects authentic Sound Transit guideway waypoints between station pairs where tracks curve
    /// around water, tunnels, or highway alignments (e.g. Portage Bay, Downtown Tunnel, I-90 Bridge, SR-518).
    private static let segmentGuidewayWaypoints: [String: [CLLocationCoordinate2D]] = [
        "University of Washington Station->Capitol Hill Station": [
            CLLocationCoordinate2D(latitude: 47.6438, longitude: -122.3052),
            CLLocationCoordinate2D(latitude: 47.6320, longitude: -122.3158),
        ],
        "Capitol Hill Station->Westlake Station": [
            CLLocationCoordinate2D(latitude: 47.6145, longitude: -122.3238),
            CLLocationCoordinate2D(latitude: 47.6128, longitude: -122.3315),
        ],
        "Westlake Station->Symphony Station": [
            CLLocationCoordinate2D(latitude: 47.6098, longitude: -122.3368),
        ],
        "Pioneer Square Station->International District/Chinatown Station": [
            CLLocationCoordinate2D(latitude: 47.6002, longitude: -122.3302),
        ],
        "SODO Station->Beacon Hill Station": [
            CLLocationCoordinate2D(latitude: 47.5794, longitude: -122.3210),
        ],
        "Rainier Beach Station->Tukwila International Boulevard Station": [
            CLLocationCoordinate2D(latitude: 47.5045, longitude: -122.2718),
            CLLocationCoordinate2D(latitude: 47.4820, longitude: -122.2715),
            CLLocationCoordinate2D(latitude: 47.4652, longitude: -122.2740),
        ],
        "International District/Chinatown Station->Judkins Park": [
            CLLocationCoordinate2D(latitude: 47.5930, longitude: -122.3235),
            CLLocationCoordinate2D(latitude: 47.5906, longitude: -122.3130),
        ],
        "Judkins Park->Mercer Island": [
            CLLocationCoordinate2D(latitude: 47.5901, longitude: -122.2885),
            CLLocationCoordinate2D(latitude: 47.5897, longitude: -122.2640),
        ],
        "Mercer Island->South Bellevue": [
            CLLocationCoordinate2D(latitude: 47.5830, longitude: -122.2205),
            CLLocationCoordinate2D(latitude: 47.5804, longitude: -122.2035),
        ],
        "South Bellevue->Bellevue Downtown": [
            CLLocationCoordinate2D(latitude: 47.5985, longitude: -122.1892),
            CLLocationCoordinate2D(latitude: 47.6080, longitude: -122.1878),
        ],
        "Spring District->Overlake Village": [
            CLLocationCoordinate2D(latitude: 47.6262, longitude: -122.1542),
            CLLocationCoordinate2D(latitude: 47.6308, longitude: -122.1445),
        ],
        "Redmond Technology->Marymoor Village": [
            CLLocationCoordinate2D(latitude: 47.6555, longitude: -122.1215),
        ],
    ]

    private static func buildCorridorSpline(stations: [TransitStationPair]) -> [CLLocationCoordinate2D] {
        guard stations.count >= 2 else {
            return stations.compactMap { $0.location?.coordinate }
        }

        var controlPoints: [CLLocationCoordinate2D] = []
        for idx in 0..<stations.count {
            guard let currentCoord = stations[idx].location?.coordinate else { continue }
            controlPoints.append(currentCoord)

            if idx + 1 < stations.count {
                let fromID = stations[idx].id
                let toID = stations[idx + 1].id
                if let forwardWaypoints = segmentGuidewayWaypoints["\(fromID)->\(toID)"] {
                    controlPoints.append(contentsOf: forwardWaypoints)
                } else if let reverseWaypoints = segmentGuidewayWaypoints["\(toID)->\(fromID)"] {
                    controlPoints.append(contentsOf: reverseWaypoints.reversed())
                }
            }
        }

        return catmullRomSmooth(points: controlPoints, subdivisions: 6)
    }

    /// Centripetal Catmull-Rom spline (`alpha = 0.5`) so rail curves never self-intersect or overshoot.
    private static func catmullRomSmooth(
        points: [CLLocationCoordinate2D],
        subdivisions: Int
    ) -> [CLLocationCoordinate2D] {
        guard points.count >= 3, subdivisions > 1 else { return points }

        var result: [CLLocationCoordinate2D] = []
        result.reserveCapacity((points.count - 1) * subdivisions + 1)

        for i in 0..<(points.count - 1) {
            let p0 = i == 0 ? extrapolateStart(p1: points[0], p2: points[1]) : points[i - 1]
            let p1 = points[i]
            let p2 = points[i + 1]
            let p3 = (i + 2 < points.count)
                ? points[i + 2]
                : extrapolateEnd(p1: points[points.count - 2], p2: points[points.count - 1])

            let t0: Double = 0.0
            let t1 = t0 + knotInterval(from: p0, to: p1)
            let t2 = t1 + knotInterval(from: p1, to: p2)
            let t3 = t2 + knotInterval(from: p2, to: p3)

            for step in 0..<subdivisions {
                let fraction = Double(step) / Double(subdivisions)
                let t = t1 + fraction * (t2 - t1)

                let a1 = lerp(p0, p1, (t - t0) / max(t1 - t0, 1e-9))
                let a2 = lerp(p1, p2, (t - t1) / max(t2 - t1, 1e-9))
                let a3 = lerp(p2, p3, (t - t2) / max(t3 - t2, 1e-9))

                let b1 = lerp(a1, a2, (t - t0) / max(t2 - t0, 1e-9))
                let b2 = lerp(a2, a3, (t - t1) / max(t3 - t1, 1e-9))

                let c = lerp(b1, b2, (t - t1) / max(t2 - t1, 1e-9))
                result.append(c)
            }
        }

        if let last = points.last {
            result.append(last)
        }
        return result
    }

    private static func knotInterval(
        from a: CLLocationCoordinate2D,
        to b: CLLocationCoordinate2D
    ) -> Double {
        let dLat = b.latitude - a.latitude
        let dLon = b.longitude - a.longitude
        let distSq = dLat * dLat + dLon * dLon
        return max(pow(distSq, 0.25), 1e-5)
    }

    private static func lerp(
        _ a: CLLocationCoordinate2D,
        _ b: CLLocationCoordinate2D,
        _ t: Double
    ) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(
            latitude: a.latitude + (b.latitude - a.latitude) * t,
            longitude: a.longitude + (b.longitude - a.longitude) * t
        )
    }

    private static func extrapolateStart(
        p1: CLLocationCoordinate2D,
        p2: CLLocationCoordinate2D
    ) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(
            latitude: 2 * p1.latitude - p2.latitude,
            longitude: 2 * p1.longitude - p2.longitude
        )
    }

    private static func extrapolateEnd(
        p1: CLLocationCoordinate2D,
        p2: CLLocationCoordinate2D
    ) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(
            latitude: 2 * p2.latitude - p1.latitude,
            longitude: 2 * p2.longitude - p1.longitude
        )
    }
}

private struct TransitEndpointCalloutPin: View {
    let roleLabel: String
    let stationName: String
    let accentColor: Color
    let isDestination: Bool

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 5) {
                Text(roleLabel)
                    .font(.system(size: 9, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                    .contentTransition(.interpolate)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 2)
                    .background(isDestination ? Color.primary : accentColor, in: Capsule())

                Text(stationName)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .animation(.smooth(duration: 0.30), value: isDestination)
            .padding(.leading, 5)
            .padding(.trailing, 9)
            .padding(.vertical, 4)
            .background(.ultraThickMaterial, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.8)
            }
            .shadow(color: .black.opacity(0.18), radius: 6, y: 3)

            ZStack {
                Circle()
                    .fill(accentColor.opacity(0.26))
                    .frame(width: 22, height: 22)

                Circle()
                    .fill(isDestination ? Color.primary : accentColor)
                    .frame(width: 13, height: 13)
                    .overlay {
                        Circle()
                            .strokeBorder(.white, lineWidth: 2.6)
                    }
                    .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                    .animation(.smooth(duration: 0.30), value: isDestination)
            }
        }
    }
}

import CoreLocation
import SwiftUI

struct RideStatsView: View {
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @Environment(\.scenePhase) private var scenePhase

    private var statsStore = RideStatsStore.shared
    private var locationTracker = RideLocationTracker.shared

    @AppStorage(SharedStore.distanceUnitKey, store: SharedStore.defaults) private var distanceUnitRaw = "miles"

    @State private var leaderboardSort: StationLeaderboardSortMode = .visits
    @State private var showAllStations = false
    @State private var showAllTrips = false
    @State private var isShowingManualLogSheet = false
    @State private var isShowingResetConfirmation = false

    private static let link1Green = Color(red: 0.16, green: 0.66, blue: 0.22)
    private static let link2Blue = Color(red: 0.0, green: 0.56, blue: 0.88)

    private var distanceUnit: RideDistanceUnit {
        RideDistanceUnit.from(rawValue: distanceUnitRaw)
    }

    private var trackingToggleBinding: Binding<Bool> {
        Binding(
            get: { statsStore.isTrackingEnabled },
            set: { enabled in
                HapticFeedback.playImpact(style: .light)
                locationTracker.setTrackingEnabled(enabled)
            }
        )
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 20) {
                trackingControlCard

                summaryMetricsGrid

                if statsStore.totalTrips > 0 {
                    lineDistributionCard
                }

                if subscriptionManager.isPro {
                    proStationLeaderboardSection
                    proTripHistorySection
                } else {
                    proLockedBreakdownCard
                }

                privacyAndResetFooter
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Ride Stats")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                #if DEBUG
                if subscriptionManager.showDebugTierPill {
                    DebugTierQuickTogglePill()
                }
                #endif

                Button {
                    HapticFeedback.playImpact(style: .light)
                    isShowingManualLogSheet = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus")
                            .font(.caption.weight(.bold))
                        Text("Log")
                            .font(.footnote.weight(.semibold))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .liquidGlassCapsule(interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Log a Link trip manually")
            }
        }
        .sheet(isPresented: $isShowingManualLogSheet) {
            ManualTripLogSheet()
        }
        .confirmationDialog(
            "Reset all recorded Link trips and station visit counts on this iPhone?",
            isPresented: $isShowingResetConfirmation,
            titleVisibility: .visible
        ) {
            Button("Reset All Ride Stats", role: .destructive) {
                HapticFeedback.playNotification(type: .warning)
                statsStore.resetAllStats()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently clears your on-device trip history, distance totals, and station counts.")
        }
        .onAppear {
            statsStore.reconcilePendingSession()
            locationTracker.syncMonitoringState()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                statsStore.reconcilePendingSession()
                locationTracker.syncMonitoringState()
            }
        }
    }

    // MARK: - 1. Opt-In & Location Permission Card

    private var trackingControlCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill((statsStore.isTrackingEnabled ? Color.accentColor : Color.secondary).opacity(0.16))
                        .frame(width: 42, height: 42)
                    Image(systemName: statsStore.isTrackingEnabled ? "location.north.line.fill" : "location.slash.fill")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(statsStore.isTrackingEnabled ? Color.accentColor : Color.secondary)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text("Location Ride Tracking")
                        .font(.headline)
                        .foregroundStyle(.primary)

                    HStack(spacing: 5) {
                        Image(systemName: "lock.shield.fill")
                            .font(.caption2)
                            .foregroundStyle(.green)
                        Text("Strictly on-device · Never uploaded")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 8)

                Toggle("Location Ride Tracking", isOn: trackingToggleBinding)
                    .labelsHidden()
            }

            if statsStore.isTrackingEnabled {
                trackingPermissionBanner
            } else {
                Text("Turn on to automatically count your Sound Transit Link trips, rail \(distanceUnit.fullUnitLabel.lowercased()), and station visits/boards/deboards using low-power station geofences.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let liveStatus = statsStore.liveSessionStatusText {
                HStack(spacing: 8) {
                    Circle()
                        .fill(.green)
                        .frame(width: 7, height: 7)
                    Text(liveStatus)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.green.opacity(0.12), in: Capsule())
            }
        }
        .padding(18)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    @ViewBuilder
    private var trackingPermissionBanner: some View {
        switch locationTracker.authorizationStatus {
        case .notDetermined:
            permissionCalloutRow(
                icon: "location.circle.fill",
                tint: .accentColor,
                title: "Allow Location Access",
                subtitle: "Needed to detect when you board and exit Link stations.",
                buttonTitle: "Allow"
            ) {
                HapticFeedback.playImpact(style: .light)
                locationTracker.requestLocationPermissionOrSettings()
            }

        case .authorizedWhenInUse:
            permissionCalloutRow(
                icon: "iphone.radiowaves.left.and.right",
                tint: .blue,
                title: "Tracking While App Is Open",
                subtitle: "Switch Location to \"Always\" so pocket & locked-screen rides count automatically.",
                buttonTitle: "Enable Always"
            ) {
                HapticFeedback.playImpact(style: .light)
                locationTracker.requestAlwaysUpgradeOrOpenSettings()
            }

        case .authorizedAlways:
            if locationTracker.isReducedAccuracy {
                permissionCalloutRow(
                    icon: "scope",
                    tint: .orange,
                    title: "Turn On Precise Location",
                    subtitle: "Approximate location is too wide to distinguish nearby Downtown Link stations.",
                    buttonTitle: "Settings"
                ) {
                    HapticFeedback.playImpact(style: .light)
                    locationTracker.openSystemSettings()
                }
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.green)
                    Text("Passive station geofencing active (1 & 2 Line)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .padding(.top, 2)
            }

        case .denied, .restricted:
            permissionCalloutRow(
                icon: "location.slash.fill",
                tint: .orange,
                title: "Location Turned Off in iOS Settings",
                subtitle: "Enable Location for Soundly to resume automatic station & ride detection.",
                buttonTitle: "Settings"
            ) {
                HapticFeedback.playImpact(style: .light)
                locationTracker.openSystemSettings()
            }

        @unknown default:
            EmptyView()
        }
    }

    private func permissionCalloutRow(
        icon: String,
        tint: Color,
        title: String,
        subtitle: String,
        buttonTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(tint)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 6)

            Button(action: action) {
                Text(buttonTitle)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .liquidGlassCapsule(tint: tint, interactive: true)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - 2. Free Top-Level Summary Grid

    private var summaryMetricsGrid: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Overview")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    HapticFeedback.playImpact(style: .light)
                    distanceUnitRaw = (distanceUnit == .miles)
                        ? RideDistanceUnit.kilometers.rawValue
                        : RideDistanceUnit.miles.rawValue
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.left.arrow.right")
                            .font(.system(size: 10, weight: .bold))
                        Text(distanceUnit.fullUnitLabel)
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color(.secondarySystemBackground), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Switch distance unit between miles and kilometers")
            }
            .padding(.horizontal, 4)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                metricTile(
                    title: "Total Trips",
                    value: "\(statsStore.totalTrips)",
                    subtitle: firstRideSubtitle,
                    systemImage: "tram.fill",
                    tint: .accentColor
                )

                metricTile(
                    title: "Distance Covered",
                    value: RideDistanceFormatter.formattedWithUnit(
                        meters: statsStore.totalDistanceMeters,
                        unit: distanceUnit
                    ),
                    subtitle: RideDistanceFormatter.formattedSecondaryConversion(
                        meters: statsStore.totalDistanceMeters,
                        primaryUnit: distanceUnit
                    ),
                    systemImage: "point.topleft.down.curvedto.point.bottomright.up",
                    tint: Self.link2Blue
                )

                networkCoverageTile

                metricTile(
                    title: "Ride Time & Stops",
                    value: RideDistanceFormatter.formattedDuration(seconds: statsStore.totalDurationSeconds),
                    subtitle: "\(statsStore.totalStopsRidden) \(statsStore.totalStopsRidden == 1 ? "stop" : "stops") ridden",
                    systemImage: "clock.fill",
                    tint: .indigo
                )
            }
        }
    }

    private var firstRideSubtitle: String {
        if let firstDate = statsStore.firstRecordedTripDate {
            return "Since \(firstDate.formatted(.dateTime.month(.abbreviated).day()))"
        }
        return "No rides logged yet"
    }

    private func metricTile(
        title: String,
        value: String,
        subtitle: String,
        systemImage: String,
        tint: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(tint.opacity(0.16))
                        .frame(width: 28, height: 28)
                    Image(systemName: systemImage)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(tint)
                }
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Text(value)
                .font(.system(.title2, design: .rounded, weight: .bold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .contentTransition(.numericText())

            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var networkCoverageTile: some View {
        let visited = statsStore.uniqueVisitedStationsCount
        let total = statsStore.totalNetworkStationsCount
        let pct = Int((statsStore.networkExplorationFraction * 100).rounded())

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(Color.teal.opacity(0.16))
                        .frame(width: 28, height: 28)
                    Image(systemName: "mappin.and.ellipse")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.teal)
                }
                Text("Stations Visited")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("\(visited)")
                    .font(.system(.title2, design: .rounded, weight: .bold))
                    .foregroundStyle(.primary)
                    .contentTransition(.numericText())
                Text("/ \(total)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 4) {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.08))
                        Capsule()
                            .fill(Color.teal)
                            .frame(width: max(visited > 0 ? 8 : 0, geo.size.width * statsStore.networkExplorationFraction))
                    }
                }
                .frame(height: 5)

                Text("\(pct)% of Link network")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    // MARK: - 3. Line Split Bar (Free)

    private var lineDistributionCard: some View {
        let total = max(1, statsStore.totalTrips)
        let l1Frac = Double(statsStore.line1Trips) / Double(total)
        let l2Frac = Double(statsStore.line2Trips) / Double(total)
        let sharedFrac = Double(statsStore.sharedCorridorTrips) / Double(total)

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Line Split")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(statsStore.totalTrips) \(statsStore.totalTrips == 1 ? "ride" : "rides")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            GeometryReader { geo in
                HStack(spacing: 3) {
                    if statsStore.line1Trips > 0 {
                        Capsule()
                            .fill(Self.link1Green)
                            .frame(width: max(12, geo.size.width * l1Frac))
                    }
                    if statsStore.line2Trips > 0 {
                        Capsule()
                            .fill(Self.link2Blue)
                            .frame(width: max(12, geo.size.width * l2Frac))
                    }
                    if statsStore.sharedCorridorTrips > 0 {
                        Capsule()
                            .fill(Color.teal)
                            .frame(width: max(12, geo.size.width * sharedFrac))
                    }
                }
            }
            .frame(height: 10)

            HStack(spacing: 14) {
                lineLegendDot(title: "1 Line", count: statsStore.line1Trips, color: Self.link1Green)
                lineLegendDot(title: "2 Line", count: statsStore.line2Trips, color: Self.link2Blue)
                if statsStore.sharedCorridorTrips > 0 {
                    lineLegendDot(title: "Shared / Transfer", count: statsStore.sharedCorridorTrips, color: .teal)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func lineLegendDot(title: String, count: Int, color: Color) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text("\(title): \(count)")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - 4. Soundly Pro: Station Leaderboard & Breakdown

    private var proStationLeaderboardSection: some View {
        let ranked = statsStore.rankedStations(by: leaderboardSort)
        let displayed = showAllStations ? ranked : Array(ranked.prefix(6))
        let maxMetricValue = max(1, ranked.first.map { metricValue(for: $0, mode: leaderboardSort) } ?? 1)

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Station Breakdown")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if ProAccessRules.isPaywallEnabled {
                    ProFeatureBadge()
                }
            }
            .padding(.horizontal, 4)

            if let topPair = statsStore.topCommutePair {
                HStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(Color.accentColor.opacity(0.16))
                            .frame(width: 36, height: 36)
                        Image(systemName: "trophy.fill")
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(.tint)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Most Frequent Route")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text("\(topPair.originCompactName) → \(topPair.destinationCompactName)")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.primary)
                    }
                    Spacer()
                    Text("\(topPair.tripCount)×")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(.tint)
                }
                .padding(14)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }

            SlidingLiquidGlassPicker(
                items: StationLeaderboardSortMode.allCases.map { mode in
                    SlidingLiquidGlassPicker.Item(title: mode.rawValue, value: mode)
                },
                selection: $leaderboardSort,
                height: 36
            )

            if ranked.isEmpty {
                emptySectionPlaceholder(
                    icon: "building.2.crop.circle",
                    title: "No Station Activity Yet",
                    subtitle: "Visit a Link station with Ride Tracking enabled or tap + Log to record a ride."
                )
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(displayed.enumerated()), id: \.element.id) { index, station in
                        stationLeaderboardRow(
                            rank: index + 1,
                            stats: station,
                            maxMetricValue: maxMetricValue
                        )

                        if index < displayed.count - 1 {
                            Divider().padding(.leading, 52)
                        }
                    }

                    if ranked.count > 6 {
                        Divider()
                        Button {
                            HapticFeedback.playImpact(style: .light)
                            withAnimation(.smooth(duration: 0.25)) {
                                showAllStations.toggle()
                            }
                        } label: {
                            Text(showAllStations ? "Show Top 6 Stations" : "Show All \(ranked.count) Stations")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tint)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
        }
    }

    private func metricValue(for stats: StationRidershipStats, mode: StationLeaderboardSortMode) -> Int {
        switch mode {
        case .visits:
            return stats.visitCount
        case .boards:
            return stats.boardCount
        case .deboards:
            return stats.deboardCount
        case .allActivity:
            return stats.totalActivityScore
        }
    }

    private func stationLeaderboardRow(
        rank: Int,
        stats: StationRidershipStats,
        maxMetricValue: Int
    ) -> some View {
        let pair = stats.stationPair
        let currentMetric = metricValue(for: stats, mode: leaderboardSort)
        let barFraction = min(1.0, Double(currentMetric) / Double(max(1, maxMetricValue)))

        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Text("#\(rank)")
                    .font(.system(.caption, design: .rounded, weight: .heavy))
                    .foregroundStyle(rank <= 3 ? Color.accentColor : Color.secondary)
                    .frame(width: 28, alignment: .leading)

                Text(stats.compactName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if let pair {
                    HStack(spacing: 3) {
                        if pair.isOnLine1 {
                            lineBadgeCircle("1", color: Self.link1Green, size: 15)
                        }
                        if pair.isOnLine2 {
                            lineBadgeCircle("2", color: Self.link2Blue, size: 15)
                        }
                    }
                }

                Spacer(minLength: 4)

                if let lastVisited = stats.lastVisitedAt {
                    Text(lastVisited.formatted(.relative(presentation: .named)))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.06))
                    Capsule()
                        .fill(Color.accentColor.opacity(0.75))
                        .frame(width: max(currentMetric > 0 ? 8 : 0, geo.size.width * barFraction))
                }
            }
            .frame(height: 5)
            .padding(.leading, 38)

            HStack(spacing: 8) {
                stationMiniCounter(label: "Visits", count: stats.visitCount, icon: "mappin.circle.fill", tint: .teal)
                stationMiniCounter(label: "Boards", count: stats.boardCount, icon: "arrow.up.right.circle.fill", tint: Self.link1Green)
                stationMiniCounter(label: "Deboards", count: stats.deboardCount, icon: "arrow.down.right.circle.fill", tint: Self.link2Blue)
                if stats.passThroughCount > 0 {
                    stationMiniCounter(label: "Thru", count: stats.passThroughCount, icon: "tram.fill", tint: .secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 38)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }

    private func stationMiniCounter(label: String, count: Int, icon: String, tint: Color) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(tint)
            Text("\(count) \(label)")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - 5. Soundly Pro: Detailed Trip History Log

    private var proTripHistorySection: some View {
        let trips = statsStore.recentTrips
        let displayedTrips = showAllTrips ? trips : Array(trips.prefix(8))

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Recent Trips")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if !trips.isEmpty {
                    Text("Hold a trip to delete")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 4)

            if trips.isEmpty {
                emptySectionPlaceholder(
                    icon: "tram.circle",
                    title: "No Recorded Rides Yet",
                    subtitle: "Completed Link rides appear here with route distance, stops, and travel duration."
                )
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(displayedTrips.enumerated()), id: \.element.id) { index, trip in
                        tripHistoryRow(trip)
                            .contextMenu {
                                Button(role: .destructive) {
                                    HapticFeedback.playImpact(style: .light)
                                    statsStore.deleteTrip(id: trip.id)
                                } label: {
                                    Label("Delete Trip", systemImage: "trash")
                                }
                            }

                        if index < displayedTrips.count - 1 {
                            Divider().padding(.leading, 54)
                        }
                    }

                    if trips.count > 8 {
                        Divider()
                        Button {
                            HapticFeedback.playImpact(style: .light)
                            withAnimation(.smooth(duration: 0.25)) {
                                showAllTrips.toggle()
                            }
                        } label: {
                            Text(showAllTrips ? "Show Recent 8 Trips" : "Show All \(trips.count) Trips")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tint)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
        }
    }

    private func tripHistoryRow(_ trip: RecordedTransitTrip) -> some View {
        HStack(spacing: 12) {
            tripLineBadge(for: trip.transitMethod)

            VStack(alignment: .leading, spacing: 3) {
                Text(trip.routeSummaryTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text(trip.startedAt.formatted(.dateTime.month(.abbreviated).day().hour().minute()))
                    Text("·")
                    Text("\(trip.stopsCount) \(trip.stopsCount == 1 ? "stop" : "stops")")
                    Text("·")
                    Image(systemName: trip.source.systemImage)
                        .font(.system(size: 9))
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 2) {
                Text(RideDistanceFormatter.formattedWithUnit(meters: trip.distanceMeters, unit: distanceUnit))
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.primary)
                Text("\(trip.durationMinutes) min")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func tripLineBadge(for method: TransitMethod) -> some View {
        switch method {
        case .line1:
            lineBadgeCircle("1", color: Self.link1Green, size: 30)
        case .line2:
            lineBadgeCircle("2", color: Self.link2Blue, size: 30)
        case .allRail:
            ZStack {
                Circle()
                    .fill(Color.teal)
                    .frame(width: 30, height: 30)
                Image(systemName: "tram.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
            }
        }
    }

    private func lineBadgeCircle(_ number: String, color: Color, size: CGFloat) -> some View {
        ZStack {
            Circle()
                .fill(color)
                .frame(width: size, height: size)
            Text(number)
                .font(.system(size: size * 0.52, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)
        }
    }

    // MARK: - 6. Free Tier Locked Soundly Pro Preview Card

    private var proLockedBreakdownCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Image(systemName: "chart.bar.xaxis")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.tint)
                Text("Station Leaderboard & Trip Log")
                    .font(.headline)
                    .foregroundStyle(.primary)
                Spacer()
                ProFeatureBadge()
            }

            Text("See per-station visits, boards, deboards, your top Link corridor, and a full chronological ride log. Soundly records station history privately on device whenever tracking is enabled—upgrade anytime to view your full breakdown.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            // Blurred preview rows
            VStack(spacing: 10) {
                previewTeaserStationRow(rank: "#1", name: "Westlake", visits: "24 Visits", boards: "12 Boards", deboards: "12 Deboards")
                previewTeaserStationRow(rank: "#2", name: "Roosevelt", visits: "19 Visits", boards: "10 Boards", deboards: "9 Deboards")
                previewTeaserStationRow(rank: "#3", name: "Bellevue Downtown", visits: "8 Visits", boards: "4 Boards", deboards: "4 Deboards")
            }
            .padding(12)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .blur(radius: 3.5)
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            Button {
                HapticFeedback.playImpact(style: .light)
                subscriptionManager.presentPaywall(trigger: .rideStats)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.subheadline.weight(.semibold))
                    Text("Unlock Detailed Stats with Soundly Pro")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .liquidGlassCapsule(tint: .accentColor, interactive: true)
            }
            .buttonStyle(.plain)
        }
        .padding(20)
        .background(
            LinearGradient(
                colors: [
                    Color(.secondarySystemBackground),
                    Color.accentColor.opacity(0.14),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
        )
    }

    private func previewTeaserStationRow(rank: String, name: String, visits: String, boards: String, deboards: String) -> some View {
        HStack(spacing: 8) {
            Text(rank)
                .font(.caption.bold())
                .foregroundStyle(.tint)
            Text(name)
                .font(.caption.weight(.semibold))
            Spacer()
            Text("\(visits) · \(boards) · \(deboards)")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func emptySectionPlaceholder(icon: String, title: String, subtitle: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(.secondary)
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    // MARK: - 7. Privacy Note, Debug Seed & Reset Footer

    private var privacyAndResetFooter: some View {
        VStack(alignment: .leading, spacing: 12) {
            #if DEBUG
            Button {
                HapticFeedback.playImpact(style: .light)
                statsStore.seedSampleSeattleStats()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "hammer.fill")
                        .foregroundStyle(.purple)
                    Text("Seed Sample Seattle Trips (Debug)")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: "plus.circle.fill")
                        .foregroundStyle(.purple)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .buttonStyle(.plain)
            #endif

            if statsStore.totalTrips > 0 || statsStore.uniqueVisitedStationsCount > 0 {
                Button {
                    HapticFeedback.playImpact(style: .light)
                    isShowingResetConfirmation = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "trash")
                            .foregroundStyle(.red)
                        Text("Reset Ride Stats")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.red)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            Text("Your trip history and station counts stay strictly on this iPhone. Soundly never uploads location history or ride logs to cloud servers.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 8)
                .padding(.top, 2)
        }
    }
}

// MARK: - Manual Trip Log Sheet

private struct ManualTripLogSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SharedStore.distanceUnitKey, store: SharedStore.defaults) private var distanceUnitRaw = "miles"

    @State private var selectedLine: TransitMethod = .line1
    @State private var originStationID: String = "Westlake Station"
    @State private var destinationStationID: String = "University of Washington Station"
    @State private var rideDate: Date = .now

    private var availableStations: [TransitStationPair] {
        TransitStation.stationPairs(for: selectedLine)
    }

    private var distanceUnit: RideDistanceUnit {
        RideDistanceUnit.from(rawValue: distanceUnitRaw)
    }

    private var previewTrip: ResolvedCorridorTrip? {
        LinkCorridorCalculator.resolveTrip(
            originStationID: originStationID,
            destinationStationID: destinationStationID,
            preferredMethod: selectedLine
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Line & Stations") {
                    Picker("Link Line", selection: $selectedLine) {
                        Text("1 Line").tag(TransitMethod.line1)
                        Text("2 Line").tag(TransitMethod.line2)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: selectedLine) { _, newLine in
                        let validIDs = Set(TransitStation.stationPairs(for: newLine).map(\.id))
                        if !validIDs.contains(originStationID), let first = availableStations.first {
                            originStationID = first.id
                        }
                        if !validIDs.contains(destinationStationID) || destinationStationID == originStationID {
                            destinationStationID = availableStations.dropFirst().first?.id ?? originStationID
                        }
                    }

                    Picker("Boarded At", selection: $originStationID) {
                        ForEach(availableStations) { station in
                            Text(station.name).tag(station.id)
                        }
                    }

                    Picker("Deboarded At", selection: $destinationStationID) {
                        ForEach(availableStations) { station in
                            Text(station.name).tag(station.id)
                        }
                    }

                    DatePicker("Departure Time", selection: $rideDate, in: ...Date.now)
                }

                if let previewTrip {
                    Section("Trip Preview") {
                        LabeledContent(
                            "Rail Distance",
                            value: RideDistanceFormatter.formattedWithUnit(
                                meters: previewTrip.distanceMeters,
                                unit: distanceUnit
                            )
                        )
                        LabeledContent("Stops", value: "\(previewTrip.stopsCount)")
                        LabeledContent("Est. Ride Time", value: "\(previewTrip.estimatedRideMinutes) min")
                    }
                } else {
                    Section {
                        Text("Choose two different stations to log a trip.")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
            }
            .navigationTitle("Log Link Trip")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        HapticFeedback.playNotification(type: .success)
                        RideStatsStore.shared.logManualTrip(
                            originStationID: originStationID,
                            destinationStationID: destinationStationID,
                            preferredMethod: selectedLine,
                            startedAt: rideDate
                        )
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(previewTrip == nil)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

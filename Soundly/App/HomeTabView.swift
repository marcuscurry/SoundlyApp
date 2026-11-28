import CoreLocation
import SwiftUI

private let visibleArrivalLimit = 5
private let liveArrivalRefreshNanoseconds: UInt64 = 30 * 1_000_000_000
private let nearbyPreviewRefreshNanoseconds: UInt64 = 60 * 1_000_000_000
private let demoShowcaseRotationNanoseconds: UInt64 = 5 * 1_000_000_000

// HomeTabView is the app's main transit screen.
// It either shows a landing page when no station is selected, or live arrivals when one is selected.
struct HomeTabView: View {
    // These values are passed in from ContentView. This view reads them but does not own them.
    let selectedArrivalStopIDs: [String]
    let selectedStationPair: TransitStationPair?
    let selectedStationDisplayName: String
    let selectedStopID: String

    // `@Binding` means Home can edit a value owned by ContentView.
    // The transit-method Picker uses this to update shared app state.
    @Binding var selectedTransitMethodRawValue: String

    let selectedMethod: TransitMethod
    let arrivals: [Arrival]
    let activeAlerts: [TransitAlert]
    let groupedArrivalSections: [ArrivalSection]

    // These state-like values are owned by ContentView but displayed here.
    let isLoading: Bool
    let errorMessage: String?
    let isShowingStaleArrivals: Bool
    let lastUpdatedAt: Date?

    // Nearby preview appears at the top of both landing and selected-station states.
    let nearbyLinePreview: NearbyLinePreview?
    let nearbyLinePreviewMessage: String?
    let quickStartStations: [TransitStationPair]
    let isShowingNearestQuickStart: Bool

    // Task keys tell SwiftUI when to rerun async work.
    let reloadKey: String
    let nearbyLineReloadKey: String

    // Callback functions let this view request work without knowing how it is implemented.
    let onLoadArrivals: (_ showLoading: Bool) async -> Void
    let onRequestLocationAuthorization: () -> Void
    let onLoadNearbyLinePreview: () async -> Void
    let onAdvanceDemoPreview: (_ advance: Bool) async -> Void
    let onSelectStation: (TransitStationPair) -> Void

    @Environment(SubscriptionManager.self) private var subscriptionManager
    @State private var trackedArrivalID: String?
    @AppStorage(SharedStore.autoRefreshIntervalKey, store: SharedStore.defaults) private var autoRefreshInterval = 30
    @State private var isAlertsExpanded = false
    @State private var isProfilePillExpanded = false
    @State private var isShowingStationPicker = false
    @State private var headerDestination: HomeHeaderDestination?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                homeTopHeader

                ZStack {
                    // The selectedArrivalStopIDs array is empty until the user chooses a station.
                    if selectedArrivalStopIDs.isEmpty {
                        landingPage
                    } else {
                        arrivalsList
                    }

                    if isProfilePillExpanded {
                        Color.black.opacity(0.001)
                            .ignoresSafeArea()
                            .onTapGesture {
                                withAnimation(.spring(response: 0.26, dampingFraction: 0.84)) {
                                    isProfilePillExpanded = false
                                }
                            }
                    }
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: $isShowingStationPicker) {
                StationPickerView()
            }
            .navigationDestination(item: $headerDestination) { destination in
                switch destination {
                case .account:
                    AccountView()
                case .settings:
                    SettingsTabView(
                        selectedTransitMethodRawValue: $selectedTransitMethodRawValue,
                        selectedArrivalStopIDs: selectedArrivalStopIDs,
                        selectedStationPair: selectedStationPair,
                        selectedStationDisplayName: selectedStationDisplayName,
                        selectedStopID: selectedStopID
                    )
                }
            }
            .task(id: reloadKey) {
                // The key changes when the selected station or transit method changes.
                // That causes SwiftUI to cancel any old refresh loop and start a fresh one.
                await refreshArrivalsWhileVisible()
            }
            .task {
                // Ask for location permission independently of loading station arrivals.
                onRequestLocationAuthorization()
            }
            .task(id: nearbyLineReloadKey) {
                // Location can refine over time, so this refreshes the nearby preview as accuracy improves.
                await refreshNearbyPreviewWhileVisible()
            }
            .task(id: shouldRunDemoShowcase) {
                guard shouldRunDemoShowcase else { return }
                await rotateDemoShowcaseWhileVisible()
            }
        }
    }

    private var homeTopHeader: some View {
        HStack(alignment: .center, spacing: 12) {
            if !isProfilePillExpanded {
                Text("Soundly")
                    .font(.largeTitle.bold())
                    .transition(.opacity)
            } else {
                Text("Soundly")
                    .font(.title2.bold())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }

            Spacer(minLength: 8)

            #if DEBUG
            if !isProfilePillExpanded && subscriptionManager.showDebugTierPill {
                DebugTierQuickTogglePill()
                    .transition(.opacity)
            }
            #endif

            ExpandingProfilePillMenu(isExpanded: $isProfilePillExpanded) { destination in
                headerDestination = destination
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    private func refreshArrivalsWhileVisible() async {
        guard !selectedArrivalStopIDs.isEmpty else {
            await onLoadArrivals(true)
            return
        }

        var shouldShowLoading = arrivals.isEmpty
        while !Task.isCancelled {
            await onLoadArrivals(shouldShowLoading)
            shouldShowLoading = false
            let effectiveInterval = ProAccessRules.effectiveAutoRefreshInterval(
                autoRefreshInterval,
                isPro: subscriptionManager.isPro
            )
            if effectiveInterval > 0 {
                try? await Task.sleep(nanoseconds: UInt64(effectiveInterval) * 1_000_000_000)
            } else {
                // Off: pause refresh loop briefly
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    private var shouldRunDemoShowcase: Bool {
        selectedArrivalStopIDs.isEmpty && !isShowingNearestQuickStart
    }

    private func refreshNearbyPreviewWhileVisible() async {
        while !Task.isCancelled {
            await onLoadNearbyLinePreview()
            try? await Task.sleep(nanoseconds: nearbyPreviewRefreshNanoseconds)
        }
    }

    private func rotateDemoShowcaseWhileVisible() async {
        await onAdvanceDemoPreview(false)
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: demoShowcaseRotationNanoseconds)
            guard !Task.isCancelled else { break }
            await onAdvanceDemoPreview(true)
        }
    }

    private var landingPage: some View {
        // ScrollView lets the landing content fit on small screens.
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                NearbyLineWindowCard(
                    preview: nearbyLinePreview,
                    message: nearbyLinePreviewMessage,
                    onChangeStation: {
                        isShowingStationPicker = true
                    }
                )

                VStack(alignment: .leading, spacing: 12) {
                    Image(systemName: "point.bottomleft.forward.to.point.topright.scurvepath")
                        .font(.system(size: 36, weight: .semibold))
                        .foregroundStyle(.tint)

                    Text("Track Seattle Link trains around you.")
                        .font(.largeTitle.bold())

                    Text("Soundly gives you a fast, focused view of Link arrivals, then lets you save a station for deeper live arrivals and widgets.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 24, style: .continuous))

                VStack(alignment: .leading, spacing: 12) {
                    // NavigationLink pushes StationPickerView onto this tab's NavigationStack.
                    NavigationLink {
                        StationPickerView()
                    } label: {
                        Label("Choose a station", systemImage: "mappin.and.ellipse")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .liquidGlassCapsule(tint: .accentColor, interactive: true)
                    }
                    .buttonStyle(.plain)

                    Text("Choose a 1 Line or 2 Line station to save it for the app and widget.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Quick Start")
                            .font(.title3.bold())
                        Spacer()
                        Text(isShowingNearestQuickStart ? "Nearest station" : "Major hubs")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    ForEach(quickStartStations) { station in
                        Button {
                            onSelectStation(station)
                        } label: {
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: isShowingNearestQuickStart ? "location.fill" : "tram.fill")
                                    .font(.title3)
                                    .foregroundStyle(.tint)
                                    .frame(width: 28)

                                VStack(alignment: .leading, spacing: 4) {
                                    Text(station.name)
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    Text(station.directionSummaryText)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                Image(systemName: "arrow.right.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(.tint)
                            }
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    Text("Why Soundly")
                        .font(.title3.bold())

                    LandingFeatureCard(
                        title: "Live arrivals",
                        description: "See the next trains in minutes, with scheduled and real-time updates in one place.",
                        systemImage: "clock.badge.checkmark"
                    )

                    LandingFeatureCard(
                        title: "Focused for Link",
                        description: "The 1.0 release supports Link 1 Line and 2 Line stations so visible choices return useful arrivals.",
                        systemImage: "line.3.horizontal.decrease.circle"
                    )

                    LandingFeatureCard(
                        title: "Soundly Pro commuter tools",
                        description: "Upgrade anytime for Home Screen widgets, Dynamic Island countdowns, and unlimited saved routes.",
                        systemImage: "square.grid.2x2"
                    )
                }
            }
            .padding()
        }
    }

    private var nearestDetectedStation: TransitStationPair? {
        guard isShowingNearestQuickStart else { return nil }
        return quickStartStations.first
    }

    private var arrivalsList: some View {
        List {
            if let nearestStation = nearestDetectedStation {
                let isAlreadySelected = selectedStationPair?.id == nearestStation.id
                let distanceLabel: String? = (nearbyLinePreview?.isDemoShowcase == false && nearbyLinePreview?.station.id == nearestStation.id)
                    ? nearbyLinePreview?.distanceText
                    : nil

                Section {
                    Button {
                        guard !isAlreadySelected else { return }
                        HapticFeedback.playImpact(style: .medium)
                        onSelectStation(nearestStation)
                    } label: {
                        HStack(spacing: 10) {
                            ZStack {
                                Circle()
                                    .fill(Color.accentColor.opacity(0.15))
                                    .frame(width: 32, height: 32)
                                Image(systemName: "location.fill")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.tint)
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    Text("NEAREST STATION")
                                        .font(.system(size: 10, weight: .heavy, design: .rounded))
                                        .foregroundStyle(.secondary)
                                    if let distanceLabel {
                                        Text("· \(distanceLabel)")
                                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                                            .foregroundStyle(.secondary)
                                    }
                                }

                                Text(nearestStation.name)
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                            }

                            Spacer(minLength: 6)

                            if isAlreadySelected {
                                HStack(spacing: 4) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.caption2.weight(.bold))
                                    Text("Selected")
                                        .font(.caption.weight(.semibold))
                                }
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.primary.opacity(0.06), in: Capsule())
                            } else {
                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.triangle.2.circlepath")
                                        .font(.caption2.weight(.bold))
                                    Text("Select")
                                        .font(.caption.weight(.bold))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .liquidGlassCapsule(tint: .accentColor, interactive: true)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .liquidGlassCard(cornerRadius: 20)
                    }
                    .buttonStyle(.plain)
                    .disabled(isAlreadySelected)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    .listRowBackground(Color.clear)
                }
            }

            Section {
                // Show a summary of arrivals for the selected station, or keep nearby preview when none selected.
                if let selectedStationPair = selectedStationPair {
                    // Build a preview using a limited number of arrivals (e.g., 3 each direction).
                    let northbound = arrivals.filter { $0.routeDirection == .primary }.prefix(3)
                    let southbound = arrivals.filter { $0.routeDirection == .secondary }.prefix(3)
                    NearbyLineWindowCard(
                        preview: NearbyLinePreview(
                            station: selectedStationPair,
                            northboundArrivals: Array(northbound),
                            southboundArrivals: Array(southbound),
                            distanceMeters: nil
                        ),
                        message: nil,
                        onChangeStation: {
                            isShowingStationPicker = true
                        }
                    )
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .listRowBackground(Color.clear)
                } else {
                    NearbyLineWindowCard(
                        preview: nearbyLinePreview?.isDemoShowcase == true ? nil : nearbyLinePreview,
                        message: nearbyLinePreviewMessage,
                        onChangeStation: {
                            isShowingStationPicker = true
                        }
                    )
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .listRowBackground(Color.clear)
                }
            }

            Section {
                // This custom filter bar mimics the screenshot's top row of rounded text filters.
                TransitMethodFilterBar(selectedTransitMethodRawValue: $selectedTransitMethodRawValue)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            }
            .listRowBackground(Color.clear)



            if let errorMessage {
                // Error section appears only when there is something useful to tell the user.
                Section("Status") {
                    Label(errorMessage, systemImage: isShowingStaleArrivals ? "clock.badge.exclamationmark" : "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }

            // Arrival list has three visual states:
            // 1. loading with no data yet,
            // 2. no matching arrivals,
            // 3. grouped arrivals.
            if isLoading && arrivals.isEmpty {
                Section("Upcoming Arrivals") {
                    HStack {
                        ProgressView()
                        Text("Loading arrivals...")
                    }
                }
            } else if arrivals.isEmpty {
                Section("Upcoming Arrivals") {
                    if selectedMethod.isCurrentlyClosedForNight {
                        VStack(alignment: .center, spacing: 16) {
                            Image(systemName: "moon.stars.fill")
                                .font(.system(size: 44))
                                .foregroundStyle(.purple)
                                .padding(.top, 16)
                            Text("\(selectedMethod.rawValue) Service Closed")
                                .font(.headline)
                            Text("This line is currently closed for the night. Service is scheduled to resume at \(selectedMethod.serviceResumeTimeText).")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 16)
                                .padding(.bottom, 16)
                        }
                        .frame(maxWidth: .infinity)
                    } else {
                        Text("No matching Link arrivals are posted for this station in the next hour. Pull to refresh or choose another station.")
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                ForEach(groupedArrivalSections) { arrivalSection in
                    let visibleArrivals = Array(arrivalSection.arrivals.prefix(visibleArrivalLimit).enumerated())
                    Section {
                        ForEach(visibleArrivals, id: \.offset) { _, arrival in
                            let isWatching = trackedArrivalID == arrival.id && subscriptionManager.isPro
                            ArrivalManifestRow(
                                arrival: arrival,
                                isWatching: isWatching
                            )
                            .opacity(isShowingStaleArrivals ? 0.6 : 1.0)
                            .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 16))
                            .listRowBackground(Color.clear)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button {
                                    toggleWatchArrival(arrival)
                                } label: {
                                    if isWatching {
                                        Label("Stop", systemImage: "bell.slash.fill")
                                    } else if subscriptionManager.isPro {
                                        Label("Watch", systemImage: "bell.badge.fill")
                                    } else {
                                        Label("Watch (Pro)", systemImage: "lock.fill")
                                    }
                                }
                                .tint(isWatching ? .orange : .accentColor)
                            }
                        }
                    } header: {
                        ArrivalManifestHeader(
                            title: arrivalSection.title,
                            count: visibleArrivals.count
                        )
                    }
                }
            }

            if !activeAlerts.isEmpty {
                Section {
                    DisclosureGroup(isExpanded: $isAlertsExpanded) {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(activeAlerts) { alert in
                                DisclosureGroup {
                                    Text(alert.descriptionText)
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .padding(.vertical, 4)
                                } label: {
                                    HStack(alignment: .top, spacing: 8) {
                                        Image(systemName: alert.isHolidayAlert ? "calendar" : "exclamationmark.triangle.fill")
                                            .foregroundStyle(alert.isHolidayAlert ? .blue : .orange)
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(alert.summaryText)
                                                .font(.subheadline)
                                                .bold()
                                            if let reason = alert.reason {
                                                Text("Reason: \(reason.capitalized)")
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                    }
                                }
                                if alert.id != activeAlerts.last?.id {
                                    Divider()
                                        .padding(.vertical, 4)
                                }
                            }
                        }
                        .padding(.top, 8)
                    } label: {
                        Label {
                            Text("Service Alerts (\(activeAlerts.count))")
                                .font(.headline)
                                .bold()
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                    }
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
            }

            Section {
                EmptyView()
            } header: {
                // Header shows freshness metadata without taking up a full row.
                HStack {
                    Text(isShowingStaleArrivals ? "Showing Last Update" : "Last Updated")
                    Spacer()
                    if let lastUpdatedAt {
                        Text(lastUpdatedAt.formatted(date: .omitted, time: .shortened))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("Pull to refresh live arrivals for your selected station.")
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        }
        .contentMargins(.top, 4, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .background(Color.clear)
        .animation(.spring(response: 0.34, dampingFraction: 0.86), value: isShowingNearestQuickStart)
        .overlay {
            if isLoading && !arrivals.isEmpty {
                // If we already have data, keep it visible and show a small overlay while refreshing.
                ProgressView()
                    .padding()
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .refreshable {
            await onLoadArrivals(true)
        }
    }

    private func toggleWatchArrival(_ arrival: Arrival) {
        guard subscriptionManager.isPro else {
            HapticFeedback.playImpact(style: .light)
            subscriptionManager.presentPaywall(trigger: .liveActivity)
            return
        }
        HapticFeedback.playNotification(type: .success)
        if trackedArrivalID == arrival.id {
            LiveActivityManager.shared.stopAllActivities()
            trackedArrivalID = nil
        } else {
            LiveActivityManager.shared.startActivity(for: arrival, stationName: selectedStationDisplayName)
            trackedArrivalID = arrival.id
        }
    }
}

struct ArrivalSection: Identifiable {
    let title: String
    let arrivals: [Arrival]

    var id: String { title }
}

struct NearbyLinePreview {
    let station: TransitStationPair
    let northboundArrivals: [Arrival]
    let southboundArrivals: [Arrival]
    let distanceMeters: CLLocationDistance?
    var isDemoShowcase: Bool = false

    var distanceText: String? {
        guard let distanceMeters else { return nil }
        let unitPreference = SharedStore.defaults.string(forKey: SharedStore.distanceUnitKey) ?? "miles"
        if unitPreference == "kilometers" {
            let kmMeasurement = Measurement(value: distanceMeters / 1000.0, unit: UnitLength.kilometers)
            return kmMeasurement.formatted(.measurement(width: .abbreviated, usage: .road))
        } else {
            let miMeasurement = Measurement(value: distanceMeters / 1_609.344, unit: UnitLength.miles)
            return miMeasurement.formatted(.measurement(width: .abbreviated, usage: .road))
        }
    }

    var subtitleText: String {
        if isDemoShowcase {
            return "Live demo · Shuffling Seattle & Eastside stops"
        }
        if let distanceText {
            return "\(distanceText) away"
        }
        return station.directionSummaryText
    }
}

private struct NearbyLineWindowCard: View {
    @Environment(\.colorScheme) private var colorScheme
    let preview: NearbyLinePreview?
    let message: String?
    var selectedStopID: String? = nil
    var onChangeStation: (() -> Void)? = nil

    private var isLine2OnlyStation: Bool {
        guard let station = preview?.station else { return false }
        return station.isOnLine2 && !station.isOnLine1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(.secondarySystemBackground),
                                Color.accentColor.opacity(0.16),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )

                HStack(spacing: 32) {
                    LightRailTrackView()
                    LightRailTrackView()
                }
                .padding(.horizontal, 30)
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .opacity(colorScheme == .dark ? 0.08 : 0.35)

                VStack(alignment: .leading, spacing: 18) {
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            if let preview {
                                Text(preview.station.name)
                                    .font(.title2.bold())
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                                    .contentTransition(.interpolate)
                                Text(preview.subtitleText)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            } else {
                                Text("Live arrivals by location")
                                    .font(.title2.bold())
                                Text("See the next northbound and southbound trains around you.")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Spacer(minLength: 0)

                        if preview?.isDemoShowcase == true {
                            Text("DEMO")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.tint)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(.ultraThinMaterial, in: Capsule())
                        } else if let onChangeStation {
                            Button {
                                HapticFeedback.playImpact(style: .light)
                                onChangeStation()
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "mappin.and.ellipse")
                                        .font(.caption2.weight(.bold))
                                    Text("Change")
                                        .font(.caption.weight(.semibold))
                                }
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .liquidGlassCapsule(interactive: true)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Change selected station")
                        }
                    }

                    HStack(spacing: 16) {
                        let isClosed = isLine2OnlyStation
                            ? TransitMethod.line2.isCurrentlyClosedForNight
                            : TransitMethod.line1.isCurrentlyClosedForNight
                        let isNorthEndpoint = preview?.station.northboundStop.stopID == selectedStopID
                        let isSouthEndpoint = preview?.station.southboundStop.stopID == selectedStopID
                        DirectionArrivalCard(
                            title: "Northbound",
                            destination: "to Lynnwood",
                            arrivals: preview?.northboundArrivals ?? [],
                            isClosed: isClosed,
                            isEndpoint: isNorthEndpoint
                        )
                        DirectionArrivalCard(
                            title: isLine2OnlyStation ? "Eastbound" : "Southbound",
                            destination: isLine2OnlyStation ? "to Redmond" : "to Federal Way",
                            arrivals: preview?.southboundArrivals ?? [],
                            isClosed: isClosed,
                            isEndpoint: isSouthEndpoint
                        )
                    }
                }
                .padding(22)
                .animation(.smooth(duration: 0.35), value: preview?.station.id)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 270)

            if let message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct LightRailTrackView: View {
    var body: some View {
        ZStack {
            HStack(spacing: 18) {
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [.white.opacity(0.96), .white.opacity(0.72)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 5)
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [.white.opacity(0.96), .white.opacity(0.72)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: 5)
            }

            VStack(spacing: 13) {
                ForEach(0..<11, id: \.self) { _ in
                    Capsule()
                        .fill(.white.opacity(0.46))
                        .frame(width: 40, height: 4)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct DirectionArrivalCard: View {
    let title: String
    let destination: String
    let arrivals: [Arrival]
    var isClosed: Bool = false
    var isEndpoint: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            if !arrivals.isEmpty {
                coloredArrivalTimesText { summaryMinutesText(for: $0) }
                    .font(.title2.bold())
                    .contentTransition(.numericText())
                    .animation(.smooth(duration: 0.25), value: arrivals.map { summaryMinutesText(for: $0) }.joined(separator: ","))
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
                    .allowsTightening(true)

                Text(destinationText)
                    .font(.subheadline)
                    .lineLimit(2)
            } else {
                Text(isClosed ? "Service Ended" : "No trains")
                    .font(.title3.bold())
                Text(destination)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if !isClosed && (title == "Northbound" || title == "Southbound") {
                    Text("next hour")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if isEndpoint {
                    Text("End of line")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func summaryMinutesText(for arrival: Arrival) -> String {
        arrival.minutesUntilArrival == 0 ? "Now" : arrival.relativeMinutesText
    }

    private var destinationText: String {
        let destinations = arrivals
            .map(\.tripHeadsign)
            .reduce(into: [String]()) { uniqueDestinations, headsign in
                if !uniqueDestinations.contains(where: { $0.caseInsensitiveCompare(headsign) == .orderedSame }) {
                    uniqueDestinations.append(headsign)
                }
            }

        return destinations.prefix(2).joined(separator: " / ").isEmpty ? destination : destinations.prefix(2).joined(separator: " / ")
    }

    private func coloredArrivalTimesText(text: (Arrival) -> String) -> Text {
        arrivals.enumerated().reduce(Text("")) { partialText, item in
            let separator = item.offset == 0 ? Text("") : Text(", ").foregroundStyle(.secondary)
            let arrivalText = Text(text(item.element))
                .foregroundStyle(item.element.transitMethod?.lineColor ?? Color.secondary)
            return partialText + separator + arrivalText
        }
    }
}

private struct LandingFeatureCard: View {
    let title: String
    let description: String
    let systemImage: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
        .padding(16)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

private struct TransitMethodFilterBar: View {
    @Binding var selectedTransitMethodRawValue: String

    private let items: [SlidingLiquidGlassPicker<String>.Item] = [
        .init(title: "All", value: TransitMethod.allRail.rawValue),
        .init(title: "1 Line", value: TransitMethod.line1.rawValue, tint: Color(red: 0.18, green: 0.62, blue: 0.16).opacity(0.28)),
        .init(title: "2 Line", value: TransitMethod.line2.rawValue, tint: Color(red: 0.0, green: 0.56, blue: 0.84).opacity(0.28)),
    ]

    var body: some View {
        SlidingLiquidGlassPicker(
            items: items,
            selection: $selectedTransitMethodRawValue,
            height: 38
        )
    }
}

private struct ArrivalManifestHeader: View {
    let title: String
    let count: Int

    var body: some View {
        HStack {
            Text(title)
                .font(.title3.bold())
                .foregroundStyle(.primary)
                .textCase(nil)

            Spacer()

            Text("\(count) \(count == 1 ? "TRAIN" : "TRAINS")")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(nil)
        }
        .padding(.top, 8)
    }
}

private struct ArrivalManifestRow: View {
    let arrival: Arrival
    let isWatching: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    lineBadge

                    if isWatching {
                        HStack(spacing: 3) {
                            Image(systemName: "bell.badge.fill")
                                .font(.system(size: 9, weight: .bold))
                            Text("WATCHING")
                                .font(.system(size: 9, weight: .heavy, design: .rounded))
                        }
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                    }
                }

                Text("To \(arrival.tripHeadsign)")
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if let locationText = arrival.estimatedLocationText {
                    Text(locationText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if let statusText = arrival.statusText {
                    Text(statusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 12)

            VStack(alignment: .trailing, spacing: 3) {
                Text(arrival.relativeMinutesText)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
                    .animation(.smooth(duration: 0.25), value: arrival.relativeMinutesText)
                Text(arrival.clockTimeText)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
                    .animation(.smooth(duration: 0.25), value: arrival.clockTimeText)
            }
        }
        .padding(.vertical, 8)
    }

    private var lineBadge: some View {
        Text(arrival.transitMethod?.rawValue ?? arrival.routeLabel)
            .font(.caption.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(arrival.transitMethod?.lineColor ?? Color(.secondaryLabel), in: Capsule())
            .lineLimit(1)
    }
}

private extension TransitMethod {
    var lineColor: Color {
        switch self {
        case .line1:
            return Color(UIColor { traitCollection in
                if traitCollection.userInterfaceStyle == .dark {
                    return UIColor(red: 67.0 / 255.0, green: 174.0 / 255.0, blue: 43.0 / 255.0, alpha: 1.0)
                } else {
                    return UIColor(red: 34.0 / 255.0, green: 110.0 / 255.0, blue: 20.0 / 255.0, alpha: 1.0)
                }
            })
        case .line2:
            return Color(UIColor { traitCollection in
                if traitCollection.userInterfaceStyle == .dark {
                    return UIColor(red: 0.0 / 255.0, green: 160.0 / 255.0, blue: 223.0 / 255.0, alpha: 1.0)
                } else {
                    return UIColor(red: 0.0 / 255.0, green: 102.0 / 255.0, blue: 153.0 / 255.0, alpha: 1.0)
                }
            })
        case .allRail:
            return Color.accentColor
        }
    }
}

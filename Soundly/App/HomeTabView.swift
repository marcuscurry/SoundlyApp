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
    var nearestStationDistanceMeters: CLLocationDistance? = nil
    let quickStartStations: [TransitStationPair]
    var quickSwitchStations: [TransitStationPair] = []
    let isShowingNearestQuickStart: Bool
    var locationAuthorizationStatus: CLAuthorizationStatus = .notDetermined
    var isRefiningLocation: Bool = false
    var isActiveTab: Bool = true

    // Task keys tell SwiftUI when to rerun async work.
    let reloadKey: String
    let nearbyLineReloadKey: String

    // Callback functions let this view request work without knowing how it is implemented.
    let onLoadArrivals: (_ showLoading: Bool) async -> Void
    let onPullToRefresh: () async -> Void
    let onRequestLocationAuthorization: () -> Void
    let onLoadNearbyLinePreview: () async -> Void
    let onAdvanceDemoPreview: (_ advance: Bool) async -> Void
    let onSelectStation: (TransitStationPair) -> Void

    @Environment(SubscriptionManager.self) private var subscriptionManager
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @AppStorage(SharedStore.departureAlertLeadMinutesKey, store: SharedStore.defaults)
    private var departureAlertLeadMinutes = SharedStore.defaultDepartureLeadMinutes
    @AppStorage(SharedStore.autoRefreshIntervalKey, store: SharedStore.defaults)
    private var storedAutoRefreshInterval = -1
    private var watchStore = TripWatchStore.shared
    private var tipStore = OnboardingTipStore.shared
    @State private var isAlertsExpanded = false
    @State private var alertGeometry = HomeAlertGeometryStore()
    @State private var isAlertHeaderScrolledOffscreen = false
    @State private var isProfilePillExpanded = false
    @State private var isShowingStationPicker = false
    @State private var headerDestination: HomeHeaderDestination?
    @State private var isSwipeGuideReady = false
    @State private var swipeGuidePeekOffset: CGFloat = 0
    @State private var hasPlayedSwipePeekAnimation = false
    @State private var pendingWatchToggleTask: Task<Void, Never>?
    @State private var pendingAutoSelectNearestStation = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                homeTopHeader

                ZStack(alignment: .bottom) {
                    // The selectedArrivalStopIDs array is empty until the user chooses a station.
                    if selectedArrivalStopIDs.isEmpty {
                        landingPage
                    } else {
                        arrivalsList
                    }

                    if isAlertsExpanded && isAlertHeaderScrolledOffscreen && !activeAlerts.isEmpty {
                        VStack {
                            floatingServiceAlertClosePill
                            Spacer(minLength: 0)
                        }
                        .padding(.top, 6)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    floatingHomeWatchGuideOverlay

                    if activeHomeGuideTip == .homeFeedbackAndReporting {
                        VStack {
                            floatingHomeFeedbackGuideBubble
                            Spacer(minLength: 0)
                        }
                        .transition(.move(edge: .top).combined(with: .opacity))
                    } else if activeHomeGuideTip == .milestoneFirstWatchRideStats {
                        VStack {
                            floatingHomeRideStatsMilestoneBubble
                            Spacer(minLength: 0)
                        }
                        .transition(.move(edge: .top).combined(with: .opacity))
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
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.frame(in: .global).minY
                } action: { topY in
                    alertGeometry.homeContentGlobalTopY = topY
                }
            }
            .simultaneousGesture(
                SpatialTapGesture(coordinateSpace: .global)
                    .onEnded { value in
                        guard isAlertsExpanded else { return }
                        if alertGeometry.alertCardGlobalFrame != .zero && alertGeometry.alertCardGlobalFrame.contains(value.location) {
                            return
                        }
                        if alertGeometry.floatingAlertDismissGlobalFrame != .zero && alertGeometry.floatingAlertDismissGlobalFrame.contains(value.location) {
                            return
                        }
                        collapseAlertsDropdown()
                    },
                including: isAlertsExpanded ? .all : .subviews
            )
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(isPresented: $isShowingStationPicker) {
                StationPickerView()
            }
            .navigationDestination(item: $headerDestination) { destination in
                switch destination {
                case .account:
                    AccountView()
                case .settings:
                    SettingsTabView()
                case .customization:
                    CustomizationSettingsView()
                case .rideStats:
                    RideStatsView()
                case .alertsAndPermissions:
                    NotificationsAndTrackingSettingsView()
                case .commuteAlerts:
                    CommuteAlertsView()
                }
            }
            .onOpenURL { url in
                if ProDeepLink.isHomeURL(url) || ProDeepLink.stationID(from: url) != nil {
                    isShowingStationPicker = false
                    headerDestination = nil
                    isProfilePillExpanded = false
                }
            }
            .task(id: effectiveRefreshTaskKey) {
                guard scenePhase == .active else { return }
                // Re-runs when the selected station, foreground phase, or effective auto-refresh interval changes.
                await refreshArrivalsWhileVisible()
            }
            .task {
                // Ask for location permission independently of loading station arrivals.
                onRequestLocationAuthorization()
            }
            .task(id: "\(nearbyLineReloadKey)-\(shouldPollNearbyPreview)-\(scenePhase == .active)") {
                guard scenePhase == .active, shouldPollNearbyPreview else { return }
                // Only poll nearby-station arrivals when no station pair is selected yet (e.g. Landing Page).
                await refreshNearbyPreviewWhileVisible()
            }
            .task(id: "\(shouldRunDemoShowcase)-\(scenePhase == .active)") {
                guard scenePhase == .active, shouldRunDemoShowcase else { return }
                await rotateDemoShowcaseWhileVisible()
            }
            .onChange(of: selectedArrivalStopIDs) { _, newStopIDs in
                if !newStopIDs.isEmpty {
                    tipStore.dismiss(.homePickStation)
                }
            }
            .onChange(of: tipStore.pendingProQuickAction) { _, newAction in
                handlePendingProQuickActionIfApplicable(newAction)
            }
            .onChange(of: tipStore.pendingTourNavigation) { _, newRequest in
                handlePendingHomeTourNavigation(newRequest)
            }
            .onChange(of: isActiveTab) { _, active in
                if active {
                    handlePendingProQuickActionIfApplicable(tipStore.pendingProQuickAction)
                    handlePendingHomeTourNavigation(tipStore.pendingTourNavigation)
                }
            }
            .onChange(of: isLoading) { _, nowLoading in
                if !nowLoading {
                    tipStore.reconcileHomeRewindFallback(
                        hasSelectedStation: !selectedArrivalStopIDs.isEmpty,
                        hasArrivals: !arrivals.isEmpty,
                        isLoadingArrivals: false
                    )
                }
            }
            .onChange(of: isAlertsExpanded) { _, expanded in
                if !expanded {
                    isAlertHeaderScrolledOffscreen = false
                }
            }
            .onAppear {
                handlePendingProQuickActionIfApplicable(tipStore.pendingProQuickAction)
                handlePendingHomeTourNavigation(tipStore.pendingTourNavigation)
            }
            .task(id: "\(selectedArrivalStopIDs.isEmpty)-\(arrivals.isEmpty)-\(tipStore.isDismissed(.homeQuickSwitchAndScroll))-\(tipStore.isDismissed(.homeSwipeToWatch))") {
                guard !selectedArrivalStopIDs.isEmpty,
                      !arrivals.isEmpty,
                      tipStore.isDismissed(.homeQuickSwitchAndScroll),
                      !tipStore.isDismissed(.homeSwipeToWatch) else {
                    isSwipeGuideReady = false
                    return
                }
                // Advance immediately in guided flow so tapping "Next" on Step 2 reveals Step 3 without lag.
                withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                    isSwipeGuideReady = true
                }
                await playOneTimeSwipePeekIfNeeded()
            }
        }
    }

    private var homeTopHeader: some View {
        ZStack {
            Text("SOUNDLY")
                .font(.system(size: 23, weight: .heavy))
                .tracking(5.5)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .opacity(isProfilePillExpanded ? 0 : 1)
                .scaleEffect(isProfilePillExpanded ? 0.95 : 1)
                .animation(.spring(response: 0.32, dampingFraction: 0.82), value: isProfilePillExpanded)
                .allowsHitTesting(false)
                .accessibilityLabel("Soundly")
                .accessibilityAddTraits(.isHeader)
                .accessibilityHidden(isProfilePillExpanded)

            HStack(alignment: .center, spacing: 12) {
                #if DEBUG
                if !isProfilePillExpanded && subscriptionManager.showDebugTierPill {
                    DebugTierQuickTogglePill()
                        .transition(.opacity)
                }
                #endif

                Spacer(minLength: 8)

                ExpandingProfilePillMenu(isExpanded: $isProfilePillExpanded) { destination in
                    tipStore.dismiss(.homeFeedbackAndReporting)
                    tipStore.dismiss(.milestoneFirstWatchRideStats)
                    headerDestination = destination
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    private var effectiveRefreshInterval: Int {
        if storedAutoRefreshInterval < 0 {
            return subscriptionManager.isPro ? 5 : 30
        }
        return ProAccessRules.effectiveAutoRefreshInterval(
            storedAutoRefreshInterval,
            isPro: subscriptionManager.isPro
        )
    }

    private var effectiveRefreshTaskKey: String {
        "\(reloadKey)-\(effectiveRefreshInterval)-\(scenePhase == .active)"
    }

    private var shouldPollNearbyPreview: Bool {
        selectedStationPair == nil
    }

    private func refreshArrivalsWhileVisible() async {
        guard !selectedArrivalStopIDs.isEmpty else {
            await onLoadArrivals(true)
            return
        }

        let interval = effectiveRefreshInterval
        let initialShowLoading = arrivals.isEmpty
        await onLoadArrivals(initialShowLoading)

        // Off (0): load once when the station mounts, then stop auto-polling.
        guard interval > 0 else { return }

        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: UInt64(interval) * 1_000_000_000)
            guard !Task.isCancelled else { break }
            await onLoadArrivals(false)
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

    private var resolvedNearestDistanceLabel: String? {
        guard let nearestStation = nearestDetectedStation else { return nil }
        return nearestStationDistanceMeters.map {
            NearbyLinePreview.formattedDistanceText(meters: $0)
        } ?? ((nearbyLinePreview?.isDemoShowcase == false && nearbyLinePreview?.station.id == nearestStation.id)
            ? nearbyLinePreview?.distanceText
            : nil)
    }

    private func handleTapLocationPermissionCard() {
        HapticFeedback.playImpact(style: .medium)
        switch locationAuthorizationStatus {
        case .denied, .restricted:
            pendingAutoSelectNearestStation = true
            if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                openURL(settingsURL)
            }
        case .notDetermined:
            pendingAutoSelectNearestStation = true
            onRequestLocationAuthorization()
        case .authorizedAlways, .authorizedWhenInUse:
            pendingAutoSelectNearestStation = true
            onRequestLocationAuthorization()
        @unknown default:
            onRequestLocationAuthorization()
        }
    }

    private var landingPage: some View {
        // ScrollView lets the landing content fit on small screens.
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 12) {
                    if let nearestStation = nearestDetectedStation {
                        NearestStationBannerCard(
                            mode: .detected(
                                stationName: nearestStation.name,
                                distanceLabel: resolvedNearestDistanceLabel,
                                isSelected: false
                            ),
                            action: {
                                tipStore.dismiss(.homePickStation)
                                HapticFeedback.playImpact(style: .medium)
                                onSelectStation(nearestStation)
                            }
                        )
                    } else if locationAuthorizationStatus == .authorizedAlways || locationAuthorizationStatus == .authorizedWhenInUse {
                        NearestStationBannerCard(
                            mode: isRefiningLocation ? .locating : .retryLocate,
                            action: {
                                onRequestLocationAuthorization()
                            }
                        )
                    } else {
                        NearestStationBannerCard(
                            mode: .needsPermission(
                                isDenied: locationAuthorizationStatus == .denied || locationAuthorizationStatus == .restricted
                            ),
                            action: handleTapLocationPermissionCard
                        )
                    }

                    NearbyLineWindowCard(
                        preview: nearbyLinePreview,
                        message: (locationAuthorizationStatus == .authorizedAlways || locationAuthorizationStatus == .authorizedWhenInUse)
                            ? nearbyLinePreviewMessage
                            : nil,
                        onChangeStation: {
                            isShowingStationPicker = true
                        }
                    )

                    if shouldDisplayHomeWhatsNewCard {
                        SoundlyWhatsNewCard(
                            release: ReleaseInfo.currentWhatsNew,
                            onSelectFeature: { action in
                                tipStore.triggerWhatsNewAction(action)
                            },
                            onDismiss: {
                                tipStore.dismissWhatsNewCard()
                            }
                        )
                    }
                }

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
                        Text("Major hubs")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    ForEach(Array(TransitStation.hubStationPairs.enumerated()), id: \.element.id) { index, station in
                        Button {
                            tipStore.dismiss(.homePickStation)
                            onSelectStation(station)
                        } label: {
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: "tram.fill")
                                    .font(.title3)
                                    .foregroundStyle(.tint)
                                    .frame(width: 28)

                                VStack(alignment: .leading, spacing: 4) {
                                    Text(station.name)
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text(station.directionSummaryText)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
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

                        if index == 0 && activeHomeGuideTip == .homePickStation {
                            SoundlyGuideBubble(
                                title: "Choose Your Station",
                                message: "Pick a station above for live arrivals in both directions, or tap Choose a station to browse every 1 Line and 2 Line stop.",
                                systemImage: "location.fill",
                                stepIndex: 1,
                                totalSteps: SoundlyGuideTip.totalGuidedSteps,
                                pointerEdge: .top,
                                pointerAlignment: .leading,
                                actionTitle: "Next",
                                onSkipTour: {
                                    tipStore.skipFirstTimeGuidedTour()
                                },
                                onDismiss: {
                                    tipStore.advanceGuidedTour(
                                        from: .homePickStation,
                                        hasSelectedStation: !selectedArrivalStopIDs.isEmpty
                                    )
                                }
                            )
                            .padding(.top, 2)
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 16)
        }
        .scrollBounceBehavior(.always, axes: .vertical)
        .refreshable {
            await onPullToRefresh()
        }
        .onChange(of: nearestDetectedStation?.id) { _, newID in
            guard pendingAutoSelectNearestStation,
                  selectedArrivalStopIDs.isEmpty,
                  let newID,
                  let station = nearestDetectedStation,
                  station.id == newID else {
                return
            }
            pendingAutoSelectNearestStation = false
            tipStore.dismiss(.homePickStation)
            HapticFeedback.playNotification(type: .success)
            onSelectStation(station)
        }
    }

    private var nearestDetectedStation: TransitStationPair? {
        guard isShowingNearestQuickStart else { return nil }
        return quickStartStations.first
    }

    private var arrivalsList: some View {
        ScrollViewReader { scrollProxy in
            List {
                if let nearestStation = nearestDetectedStation {
                    let isAlreadySelected = selectedStationPair?.id == nearestStation.id

                    Section {
                        NearestStationBannerCard(
                            mode: .detected(
                                stationName: nearestStation.name,
                                distanceLabel: resolvedNearestDistanceLabel,
                                isSelected: isAlreadySelected
                            ),
                            action: {
                                guard !isAlreadySelected else { return }
                                HapticFeedback.playImpact(style: .medium)
                                onSelectStation(nearestStation)
                            }
                        )
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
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
                            selectedStopID: selectedStopID,
                            quickSwitchStations: quickSwitchStations,
                            onChangeStation: {
                                tipStore.dismiss(.homePickStation)
                                isShowingStationPicker = true
                            },
                            onQuickSelectStation: { station in
                                tipStore.dismiss(.homePickStation)
                                HapticFeedback.playNotification(type: .success)
                                onSelectStation(station)
                            },
                            onSelectDirection: { direction in
                                tipStore.dismiss(.homeQuickSwitchAndScroll)
                                scrollToDirectionSection(direction, using: scrollProxy)
                            }
                        )
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                        .listRowBackground(Color.clear)
                    } else {
                        NearbyLineWindowCard(
                            preview: nearbyLinePreview?.isDemoShowcase == true ? nil : nearbyLinePreview,
                            message: nearbyLinePreviewMessage,
                            quickSwitchStations: quickSwitchStations,
                            onChangeStation: {
                                tipStore.dismiss(.homePickStation)
                                isShowingStationPicker = true
                            },
                            onQuickSelectStation: { station in
                                tipStore.dismiss(.homePickStation)
                                HapticFeedback.playNotification(type: .success)
                                onSelectStation(station)
                            }
                        )
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                        .listRowBackground(Color.clear)
                    }

                    if activeHomeGuideTip == .homePickStation {
                        SoundlyGuideBubble(
                            title: "Choose or Switch Stations",
                            message: "View live arrivals in both directions here, or tap Change anytime to select another 1 Line or 2 Line station.",
                            systemImage: "mappin.and.ellipse",
                            stepIndex: 1,
                            totalSteps: SoundlyGuideTip.totalGuidedSteps,
                            pointerEdge: .top,
                            pointerAlignment: .trailing,
                            actionTitle: "Next",
                            onSkipTour: {
                                tipStore.skipFirstTimeGuidedTour()
                            },
                            onDismiss: {
                                tipStore.advanceGuidedTour(
                                    from: .homePickStation,
                                    hasSelectedStation: !selectedArrivalStopIDs.isEmpty
                                )
                            }
                        )
                        .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 8, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    } else if activeHomeGuideTip == .homeQuickSwitchAndScroll {
                        SoundlyGuideBubble(
                            title: "Tap a Direction Box",
                            message: "Tap either direction box above to jump straight to those upcoming arrivals.",
                            systemImage: "hand.tap.fill",
                            stepIndex: 2,
                            totalSteps: SoundlyGuideTip.totalGuidedSteps,
                            pointerEdge: .top,
                            pointerAlignment: .leading,
                            actionTitle: "Next",
                            onBack: {
                                tipStore.rewindGuidedTour(from: .homeQuickSwitchAndScroll)
                            },
                            onSkipTour: {
                                tipStore.skipFirstTimeGuidedTour()
                            },
                            onDismiss: {
                                tipStore.advanceGuidedTour(from: .homeQuickSwitchAndScroll)
                                if arrivals.isEmpty && !tipStore.isDismissed(.savedRoutesMapAndSwap) {
                                    // If service is closed / no arrivals on screen right now, step straight to Saved Routes!
                                    tipStore.advanceGuidedTour(from: .homeSwipeToWatch)
                                }
                            }
                        )
                        .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 8, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    } else if shouldDisplayHomeWhatsNewCard {
                        SoundlyWhatsNewCard(
                            release: ReleaseInfo.currentWhatsNew,
                            onSelectFeature: { action in
                                tipStore.triggerWhatsNewAction(action)
                            },
                            onDismiss: {
                                tipStore.dismissWhatsNewCard()
                            }
                        )
                        .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 8, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }
                }

            Section {
                // This custom filter bar mimics the screenshot's top row of rounded text filters.
                TransitMethodFilterBar(selectedTransitMethodRawValue: $selectedTransitMethodRawValue)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .listRowSeparator(.hidden)
            }
            .listRowBackground(Color.clear)

            if !activeAlerts.isEmpty {
                Section {
                    ServiceAlertsBannerCard(
                        alerts: activeAlerts,
                        isExpanded: $isAlertsExpanded,
                        onFrameChange: { frame in
                            // Fires on every scroll / animation frame. Storing geometry in a plain reference box
                            // avoids invalidating HomeTabView ~60-120x per second during scrolling and pull-to-refresh.
                            alertGeometry.alertCardGlobalFrame = frame
                            let offscreen = isAlertsExpanded && frame.minY < (alertGeometry.homeContentGlobalTopY + 6)
                            if isAlertHeaderScrolledOffscreen != offscreen {
                                isAlertHeaderScrolledOffscreen = offscreen
                            }
                        },
                        onCardDisappear: {
                            alertGeometry.alertCardGlobalFrame = .zero
                            if isAlertsExpanded, !isAlertHeaderScrolledOffscreen {
                                isAlertHeaderScrolledOffscreen = true
                            }
                        }
                    )
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 6, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }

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
                ForEach(Array(groupedArrivalSections.enumerated()), id: \.element.id) { sectionIndex, arrivalSection in
                    arrivalSectionView(for: arrivalSection, isFirstNonEmptySection: sectionIndex == firstNonEmptySectionIndex)
                }
            }

            Section {
                EmptyView()
            } header: {
                // Header shows freshness metadata without taking up a full row.
                HStack(spacing: 6) {
                    Text(isShowingStaleArrivals ? "Showing Last Update" : "Last Updated")
                    if isLoading && !arrivals.isEmpty {
                        ProgressView()
                            .controlSize(.mini)
                    }
                    Spacer()
                    if let lastUpdatedAt {
                        Text(lastUpdatedAt.formatted(date: .omitted, time: .shortened))
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("Pull to refresh live arrivals for your selected station.")
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            }
            .scrollBounceBehavior(.always, axes: .vertical)
            .refreshable {
                // Native UIRefreshControl renders the pull-to-refresh spinner at the top.
                await onPullToRefresh()
            }
            .contentMargins(.top, 4, for: .scrollContent)
            .scrollIndicators(.hidden)
            .scrollContentBackground(.hidden)
            .background(Color.clear)
            .animation(.spring(response: 0.34, dampingFraction: 0.86), value: isShowingNearestQuickStart)
            .animation(.spring(response: 0.28, dampingFraction: 0.90), value: isAlertsExpanded)
            .onChange(of: selectedStationDisplayName) {
                isAlertsExpanded = false
                if case .home(let watchedStation, _) = watchStore.activeWatch?.source,
                   watchedStation != selectedStationDisplayName {
                    watchStore.cancelActiveWatch()
                }
            }
            .onChange(of: activeAlerts.isEmpty) { _, isEmpty in
                if isEmpty {
                    isAlertsExpanded = false
                }
            }
            .onDisappear {
                pendingWatchToggleTask?.cancel()
                pendingWatchToggleTask = nil
            }
        }
    }

    private func collapseAlertsDropdown() {
        guard isAlertsExpanded else { return }
        HapticFeedback.playImpact(style: .light)
        withAnimation(.spring(response: 0.28, dampingFraction: 0.90)) {
            isAlertsExpanded = false
            isAlertHeaderScrolledOffscreen = false
        }
    }

    @ViewBuilder
    private var floatingServiceAlertClosePill: some View {
        if let leadAlert = activeAlerts.first {
            let tint = ServiceAlertsBannerCard.tintColor(for: leadAlert)
            let label = activeAlerts.count > 1
                ? "Hide \(activeAlerts.count) Service Alerts"
                : "Hide Service Alert"
            Button {
                collapseAlertsDropdown()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: ServiceAlertsBannerCard.iconName(for: leadAlert))
                        .font(.caption.weight(.bold))
                        .foregroundStyle(tint)
                    Text(label)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.primary)
                    Image(systemName: "chevron.up")
                        .font(.system(size: 10, weight: .heavy))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .liquidGlassCapsule(interactive: true)
                .overlay {
                    Capsule()
                        .strokeBorder(tint.opacity(0.35), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            .buttonStyle(.plain)
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { frame in
                alertGeometry.floatingAlertDismissGlobalFrame = frame
            }
            .onDisappear {
                alertGeometry.floatingAlertDismissGlobalFrame = .zero
            }
            .accessibilityLabel(label)
            .accessibilityHint("Collapses the expanded service alert dropdown")
        }
    }

    private func scrollToDirectionSection(_ direction: RouteDirection, using scrollProxy: ScrollViewProxy) {
        guard let targetSection = groupedArrivalSections.first(where: { $0.direction == direction }) else {
            return
        }
        HapticFeedback.playImpact(style: .light)
        withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) {
            scrollProxy.scrollTo(targetSection.scrollAnchorID, anchor: .top)
        }
    }

    private var activeHomeGuideTip: SoundlyGuideTip? {
        let hasActiveHomeWatch: Bool = {
            guard let active = watchStore.activeWatch else { return false }
            if case .home = active.source {
                return true
            }
            return false
        }()

        return tipStore.activeHomeTip(
            hasSelectedStation: !selectedArrivalStopIDs.isEmpty,
            hasArrivals: !arrivals.isEmpty,
            isSwipeReady: isSwipeGuideReady,
            isPro: subscriptionManager.isPro,
            hasActiveWatch: hasActiveHomeWatch,
            hasPendingArrivalFeedback: watchStore.pendingArrivalFeedback != nil
        )
    }

    private var shouldDisplayHomeWhatsNewCard: Bool {
        tipStore.shouldShowWhatsNewCard &&
        activeHomeGuideTip == nil &&
        watchStore.pendingArrivalFeedback == nil
    }

    private var effectiveDepartureLeadMinutes: Int {
        SharedStore.allowedDepartureLeadMinutes.contains(departureAlertLeadMinutes)
            ? departureAlertLeadMinutes
            : SharedStore.defaultDepartureLeadMinutes
    }

    private func handlePendingHomeTourNavigation(_ request: GuidedTourNavigationRequest?) {
        guard isActiveTab, let request else { return }
        switch request {
        case .openHomeStationPicker:
            _ = tipStore.consumePendingTourNavigation()
            isShowingStationPicker = true
        case .switchToHomeTab:
            _ = tipStore.consumePendingTourNavigation()
            isShowingStationPicker = false
            headerDestination = nil
            hasPlayedSwipePeekAnimation = false
            tipStore.reconcileHomeRewindFallback(
                hasSelectedStation: !selectedArrivalStopIDs.isEmpty,
                hasArrivals: !arrivals.isEmpty,
                isLoadingArrivals: isLoading
            )
        case .openCommuteAlerts:
            _ = tipStore.consumePendingTourNavigation()
            isShowingStationPicker = false
            headerDestination = .commuteAlerts
        case .openRideStats:
            _ = tipStore.consumePendingTourNavigation()
            isShowingStationPicker = false
            headerDestination = .rideStats
        case .openAlertsAndPermissions:
            _ = tipStore.consumePendingTourNavigation()
            isShowingStationPicker = false
            headerDestination = .alertsAndPermissions
        case .switchToSavedRoutesTab:
            break
        }
    }

    private var firstNonEmptySectionIndex: Int? {
        groupedArrivalSections.firstIndex(where: { !$0.arrivals.isEmpty })
    }

    private func handlePendingProQuickActionIfApplicable(_ action: ProWelcomeQuickAction?) {
        guard isActiveTab, let action else { return }
        switch action {
        case .styleHomeScreenWidget:
            _ = tipStore.consumePendingProQuickAction()
            isShowingStationPicker = false
            headerDestination = .customization
        case .tryDynamicIslandOnHome:
            _ = tipStore.consumePendingProQuickAction()
            headerDestination = nil
            isShowingStationPicker = false
            isSwipeGuideReady = true
            Task { @MainActor in
                await playOneTimeSwipePeekIfNeeded(force: true)
            }
        case .openRoutesAndCustomIcons:
            break
        }
    }

    private func playOneTimeSwipePeekIfNeeded(force: Bool = false) async {
        guard force || !hasPlayedSwipePeekAnimation else { return }
        hasPlayedSwipePeekAnimation = true
        try? await Task.sleep(nanoseconds: 250_000_000)
        guard !Task.isCancelled else { return }
        withAnimation(.spring(response: 0.34, dampingFraction: 0.72)) {
            swipeGuidePeekOffset = -22
        }
        try? await Task.sleep(nanoseconds: 520_000_000)
        withAnimation(.spring(response: 0.38, dampingFraction: 0.80)) {
            swipeGuidePeekOffset = 0
        }
    }

    @ViewBuilder
    private var floatingHomeWatchGuideOverlay: some View {
        if !selectedArrivalStopIDs.isEmpty {
            if let permissionWarning = watchStore.notificationPermissionWarning,
               watchStore.activeWatch != nil {
                Button {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                        openURL(url)
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "bell.slash.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.orange)
                        Text(permissionWarning)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 4)
                        Image(systemName: "arrow.up.right")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.orange)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .liquidGlassCard(cornerRadius: 18)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if activeHomeGuideTip == .proLiveActivityPinned || activeHomeGuideTip == .departureLeadTimePrePrompt {
                let isDedicatedLeadPrompt = (activeHomeGuideTip == .departureLeadTimePrePrompt)
                let leadMins = effectiveDepartureLeadMinutes
                SoundlyGuideBubble(
                    title: isDedicatedLeadPrompt
                        ? "\(leadMins)m Departure Alert Scheduled"
                        : "Pinned to Dynamic Island · \(leadMins)m Alert",
                    messageText: isDedicatedLeadPrompt
                        ? Text("Soundly notifies you ")
                            + Text("\(leadMins) min").fontWeight(.semibold)
                            + Text(" before departure. Tune ")
                            + Text("2m / 5m / 10m / 15m").fontWeight(.semibold)
                            + Text(" lead time anytime in Settings → Alerts & Permissions.")
                        : Text("Live countdown active on your Lock Screen & Dynamic Island, with a ")
                            + Text("\(leadMins)m").fontWeight(.semibold)
                            + Text(" “Leave Soon” alert (tune ")
                            + Text("2m / 5m / 10m / 15m").fontWeight(.semibold)
                            + Text(" in Settings → Alerts & Permissions)."),
                    systemImage: "bell.badge.fill",
                    tint: Color(red: 0.14, green: 0.62, blue: 0.42),
                    secondaryAction: GuideSecondaryAction(
                        title: "Tune Lead Time",
                        systemImage: "slider.horizontal.3",
                        action: {
                            tipStore.dismiss(.proLiveActivityPinned)
                            tipStore.dismiss(.departureLeadTimePrePrompt)
                            headerDestination = .alertsAndPermissions
                        }
                    ),
                    pointerEdge: .none,
                    onDismiss: {
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                            tipStore.dismiss(.proLiveActivityPinned)
                            tipStore.dismiss(.departureLeadTimePrePrompt)
                        }
                    }
                )
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .task {
                    try? await Task.sleep(nanoseconds: 8_000_000_000)
                    guard !Task.isCancelled else { return }
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                        tipStore.dismiss(.proLiveActivityPinned)
                        tipStore.dismiss(.departureLeadTimePrePrompt)
                    }
                }
            } else if activeHomeGuideTip == .homeSwipeToWatch {
                SoundlyGuideBubble(
                    title: "Swipe Left to Watch a Train",
                    message: "Swipe left on any arrival row for a departure alert, live Dynamic Island countdown, and a 1-tap arrival accuracy check.",
                    systemImage: "bell.and.waves.left.and.right.fill",
                    stepIndex: 3,
                    totalSteps: SoundlyGuideTip.totalGuidedSteps,
                    pointerEdge: .none,
                    actionTitle: "Next",
                    onBack: {
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                            tipStore.rewindGuidedTour(from: .homeSwipeToWatch)
                        }
                    },
                    onSkipTour: {
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                            tipStore.skipFirstTimeGuidedTour()
                        }
                    },
                    onDismiss: {
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                            tipStore.advanceGuidedTour(from: .homeSwipeToWatch)
                        }
                    }
                )
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    private var floatingHomeFeedbackGuideBubble: some View {
        SoundlyGuideBubble(
            title: "Feedback & ETA Accuracy",
            message: "Spotted an off ETA, bug, or have a feature idea? Share it anytime:",
            systemImage: "bubble.left.and.exclamationmark.bubble.right.fill",
            highlights: [
                GuideHighlightItem(
                    id: "feedback-shake-screenshot",
                    systemImage: "iphone.radiowaves.left.and.right",
                    title: "Shake or Screenshot",
                    detail: "Shake your iPhone or take a screenshot for a quick bug-report banner with station diagnostics."
                ),
                GuideHighlightItem(
                    id: "feedback-arrival-accuracy",
                    systemImage: "clock.badge.checkmark.fill",
                    title: "1-Tap Arrival Accuracy",
                    detail: "When a watched train arrives, rate whether it was On Time, Early, Late, or Didn't Show."
                ),
                GuideHighlightItem(
                    id: "feedback-settings-menu",
                    systemImage: "gearshape.fill",
                    title: "Settings → Feedback & Bug Report",
                    detailText: Text("Open the menu above → ")
                        + Text("Settings").fontWeight(.semibold)
                        + Text(" → ")
                        + Text("Feedback & Bug Report").fontWeight(.semibold)
                        + Text(" anytime.")
                ),
            ],
            stepIndex: 5,
            totalSteps: SoundlyGuideTip.totalGuidedSteps,
            pointerEdge: .top,
            pointerAlignment: .farTrailing,
            actionTitle: "Finish",
            onBack: {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                    tipStore.rewindGuidedTour(from: .homeFeedbackAndReporting)
                }
            },
            onDismiss: {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                    tipStore.advanceGuidedTour(from: .homeFeedbackAndReporting)
                }
            }
        )
        .padding(.horizontal, 16)
        .padding(.top, 2)
    }

    private var floatingHomeRideStatsMilestoneBubble: some View {
        SoundlyGuideBubble(
            title: "Track Your Link Ride Stats",
            messageText: Text("First watched train complete! Open ")
                + Text("Account → Ride Stats").fontWeight(.semibold)
                + Text(" above to enable private, strictly on-device station geofencing for automatic trip & rail distance totals."),
            systemImage: "chart.bar.xaxis",
            tint: .indigo,
            secondaryAction: GuideSecondaryAction(
                title: "Open Ride Stats",
                systemImage: "chart.bar.fill",
                action: {
                    tipStore.dismiss(.milestoneFirstWatchRideStats)
                    headerDestination = .rideStats
                }
            ),
            pointerEdge: .top,
            pointerAlignment: .farTrailing,
            onDismiss: {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                    tipStore.dismiss(.milestoneFirstWatchRideStats)
                }
            }
        )
        .padding(.horizontal, 16)
        .padding(.top, 2)
    }

    @ViewBuilder
    private func arrivalSectionView(
        for arrivalSection: ArrivalSection,
        isFirstNonEmptySection: Bool = false
    ) -> some View {
        let visibleArrivals = keyedVisibleArrivals(from: arrivalSection.arrivals)
        Section {
            ForEach(Array(visibleArrivals.enumerated()), id: \.element.id) { rowIndex, keyed in
                let arrival = keyed.arrival
                let isFirstRowOfBoard = isFirstNonEmptySection && rowIndex == 0
                let isWatching = watchStore.isWatchingHomeArrival(arrival, stationName: selectedStationDisplayName)
                ArrivalManifestRow(
                    arrival: arrival,
                    isWatching: isWatching,
                    peekOffsetX: isFirstRowOfBoard ? swipeGuidePeekOffset : 0
                )
                .opacity(isShowingStaleArrivals ? 0.6 : 1.0)
                .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 16))
                .listRowBackground(Color.clear)
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    let actionTitle = isWatching ? "Stop" : "Watch"
                    let actionIcon = isWatching ? "bell.slash.fill" : "bell.badge.fill"
                    Button {
                        scheduleWatchToggleAfterSwipeDismiss(for: arrival, currentlyWatching: isWatching)
                    } label: {
                        Label(actionTitle, systemImage: actionIcon)
                    }
                    .tint(isWatching ? .orange : .accentColor)
                }
            }
        } header: {
            ArrivalManifestHeader(
                title: arrivalSection.title,
                count: visibleArrivals.count
            )
            .id(arrivalSection.scrollAnchorID)
        }
    }

    private struct KeyedArrival: Identifiable {
        let id: String
        let arrival: Arrival
    }

    private func keyedVisibleArrivals(from source: [Arrival]) -> [KeyedArrival] {
        var seenCounts: [String: Int] = [:]
        return source.prefix(visibleArrivalLimit).map { arrival in
            let base = arrival.stableWatchKey
            let occurrence = seenCounts[base, default: 0]
            seenCounts[base] = occurrence + 1
            let uniqueID = occurrence == 0 ? base : "\(base)#\(occurrence)"
            return KeyedArrival(id: uniqueID, arrival: arrival)
        }
    }

    /// Waits for UIKit's `UISwipeActionController` to finish collapsing the trailing swipe drawer (~220ms)
    /// before mutating `@Observable` watch state and rebinding `.swipeActions`, preventing mid-swipe cell jumps.
    private func scheduleWatchToggleAfterSwipeDismiss(for arrival: Arrival, currentlyWatching: Bool) {
        pendingWatchToggleTask?.cancel()
        let stationName = selectedStationDisplayName
        let isPro = subscriptionManager.isPro
        pendingWatchToggleTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 220_000_000)
            guard !Task.isCancelled else { return }

            if !tipStore.isDismissed(.homeSwipeToWatch) {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    tipStore.dismiss(.homeSwipeToWatch)
                }
            }

            withAnimation(.easeInOut(duration: 0.18)) {
                watchStore.toggleHomeWatch(
                    arrival: arrival,
                    stationName: stationName,
                    isPro: isPro
                )
            }
        }
    }
}

struct ArrivalSection: Identifiable {
    let title: String
    var direction: RouteDirection? = nil
    let arrivals: [Arrival]

    var id: String { title }
    var scrollAnchorID: String { "arrival-section-\(title)" }
}

@MainActor
private final class HomeAlertGeometryStore {
    var alertCardGlobalFrame: CGRect = .zero
    var floatingAlertDismissGlobalFrame: CGRect = .zero
    var homeContentGlobalTopY: CGFloat = 0

    nonisolated deinit {}
}

struct NearbyLinePreview {
    let station: TransitStationPair
    let northboundArrivals: [Arrival]
    let southboundArrivals: [Arrival]
    let distanceMeters: CLLocationDistance?
    var isDemoShowcase: Bool = false

    var distanceText: String? {
        guard let distanceMeters else { return nil }
        return Self.formattedDistanceText(meters: distanceMeters)
    }

    static func formattedDistanceText(meters distanceMeters: CLLocationDistance) -> String {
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
    var quickSwitchStations: [TransitStationPair] = []
    var onChangeStation: (() -> Void)? = nil
    var onQuickSelectStation: ((TransitStationPair) -> Void)? = nil
    var onSelectDirection: ((RouteDirection) -> Void)? = nil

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
                                    .lineLimit(2)
                                    .minimumScaleFactor(0.85)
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
                            .contextMenu {
                                if !quickSwitchStations.isEmpty, let onQuickSelectStation {
                                    Section("Quick Switch") {
                                        ForEach(quickSwitchStations) { station in
                                            Button {
                                                onQuickSelectStation(station)
                                            } label: {
                                                Label(station.name, systemImage: "tram.fill")
                                            }
                                        }
                                    }
                                    Divider()
                                }

                                Button {
                                    onChangeStation()
                                } label: {
                                    Label("Browse All Stations…", systemImage: "mappin.and.ellipse")
                                }
                            }
                            .accessibilityLabel("Change selected station")
                            .accessibilityHint("Tap to browse stations, or touch and hold to quick-switch.")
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
                            isEndpoint: isNorthEndpoint,
                            onTap: onSelectDirection.map { handler in
                                { handler(.primary) }
                            }
                        )
                        DirectionArrivalCard(
                            title: isLine2OnlyStation ? "Eastbound" : "Southbound",
                            destination: isLine2OnlyStation ? "to Redmond" : "to Federal Way",
                            arrivals: preview?.southboundArrivals ?? [],
                            isClosed: isClosed,
                            isEndpoint: isSouthEndpoint,
                            onTap: onSelectDirection.map { handler in
                                { handler(.secondary) }
                            }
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
    var onTap: (() -> Void)? = nil

    var body: some View {
        Group {
            if let onTap, !arrivals.isEmpty {
                Button(action: onTap) {
                    cardContent
                }
                .buttonStyle(.plain)
                .accessibilityHint("Scrolls to \(title) arrivals")
            } else {
                cardContent
            }
        }
    }

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if onTap != nil && !arrivals.isEmpty {
                    Spacer(minLength: 2)
                    Image(systemName: "arrow.down.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.tertiary)
                }
            }

            if !arrivals.isEmpty {
                coloredArrivalTimesText { summaryMinutesText(for: $0) }
                    .font(.title2.bold())
                    .monospacedDigit()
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
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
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
    var peekOffsetX: CGFloat = 0

    private var cleanedStatusSubtitle: String? {
        if let locationText = arrival.estimatedLocationText {
            return locationText
        }
        guard let statusText = arrival.statusText else {
            return nil
        }
        let lower = statusText.lowercased()
        if lower == "default" || lower == "scheduled" {
            return nil
        }
        return statusText
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        lineBadge
                        telemetryBadge
                        if isWatching {
                            watchingBadge(compact: false)
                                .transition(.opacity.combined(with: .scale(scale: 0.92)))
                        }
                    }

                    HStack(spacing: 6) {
                        lineBadge
                        telemetryBadge
                        if isWatching {
                            watchingBadge(compact: true)
                                .transition(.opacity.combined(with: .scale(scale: 0.92)))
                        }
                    }
                }
                .frame(minHeight: 22, alignment: .leading)

                Text("To \(arrival.tripHeadsign)")
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if let subtitle = cleanedStatusSubtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .trailing, spacing: 3) {
                Text(arrival.relativeMinutesText)
                    .font(.headline.weight(arrival.isPredicted ? .bold : .semibold))
                    .monospacedDigit()
                    .foregroundStyle(arrival.isPredicted ? .primary : .secondary)
                    .lineLimit(1)
                    .contentTransition(.numericText())
                    .animation(.smooth(duration: 0.25), value: arrival.relativeMinutesText)
                if let obaStrikeText = arrival.strikethroughObaClockText {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(obaStrikeText)
                            .strikethrough(true, color: .secondary.opacity(0.75))
                            .foregroundStyle(.secondary.opacity(0.68))
                        Text(arrival.clockTimeText)
                            .foregroundStyle(.secondary)
                    }
                    .font(.subheadline.weight(.medium))
                    .monospacedDigit()
                    .lineLimit(1)
                    .contentTransition(.numericText())
                    .animation(.smooth(duration: 0.25), value: arrival.clockTimeText)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Estimated \(arrival.clockTimeText), adjusted from \(obaStrikeText)")
                } else {
                    Text(arrival.clockTimeText)
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .contentTransition(.numericText())
                        .animation(.smooth(duration: 0.25), value: arrival.clockTimeText)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.vertical, 8)
        .offset(x: peekOffsetX)
    }

    private func watchingBadge(compact: Bool) -> some View {
        HStack(spacing: 3) {
            Image(systemName: "bell.badge.fill")
                .font(.system(size: 9, weight: .bold))
            if !compact {
                Text("WATCHING")
                    .font(.system(size: 9, weight: .heavy, design: .rounded))
                    .lineLimit(1)
            }
        }
        .foregroundStyle(Color.accentColor)
        .padding(.horizontal, compact ? 6 : 7)
        .padding(.vertical, 3)
        .background(Color.accentColor.opacity(0.14), in: Capsule())
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel("Watching train")
    }

    @ViewBuilder
    private var telemetryBadge: some View {
        if arrival.isPredicted {
            HStack(spacing: 4) {
                Circle()
                    .fill(Color.green)
                    .frame(width: 6, height: 6)
                Text("Live")
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(.green)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color.green.opacity(0.13), in: Capsule())
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("Real-time GPS prediction")
        } else {
            HStack(spacing: 3) {
                Image(systemName: "clock")
                    .font(.system(size: 9, weight: .semibold))
                Text("Scheduled")
                    .font(.caption2.weight(.medium))
                    .lineLimit(1)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color.primary.opacity(0.06), in: Capsule())
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("Scheduled timetable time")
        }
    }

    private var lineBadge: some View {
        Text(arrival.transitMethod?.rawValue ?? arrival.routeLabel)
            .font(.caption.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(arrival.transitMethod?.lineColor ?? Color(.secondaryLabel), in: Capsule())
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }
}

/// Keeps `ServiceAlertsBannerCard` top-anchored at its animated intrinsic height inside `SwiftUI.List`
/// (`UICollectionViewCell`) so UIKit's batch row-height update never snaps the outer glass box closed
/// ahead of the collapsing dropdown content.
private struct TopAnchoredAlertCardHostLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        return subview.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        subview.place(
            at: CGPoint(x: bounds.minX, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: nil)
        )
    }
}

/// Animates the expandable service-alert drawer height (`fullHeight * progress`) in lockstep with the
/// outer glass card so the dropdown folds upward inside the external box rather than lingering outside it.
private struct ServiceAlertsAccordionLayout: Layout, Animatable {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let fullSize = subview.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        let clamped = max(0, min(1, progress))
        return CGSize(width: fullSize.width, height: fullSize.height * clamped)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        let fullSize = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        let clamped = max(0, min(1, progress))
        let upwardSlide = (1 - clamped) * min(18, fullSize.height * 0.16)
        subview.place(
            at: CGPoint(x: bounds.minX, y: bounds.minY - upwardSlide),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: fullSize.height)
        )
    }
}

private struct ServiceAlertsBannerCard: View {
    let alerts: [TransitAlert]
    @Binding var isExpanded: Bool
    var onFrameChange: ((CGRect) -> Void)? = nil
    var onCardDisappear: (() -> Void)? = nil

    private static let expandCollapseAnimation: Animation = .spring(response: 0.28, dampingFraction: 0.90)

    private var leadAlert: TransitAlert? {
        alerts.first
    }

    private var isExpandable: Bool {
        guard let leadAlert else { return false }
        return alerts.count > 1 || leadAlert.hasAdditionalDetails || leadAlert.cleanTitle.count > 65
    }

    private var expansionProgress: CGFloat {
        (isExpanded && isExpandable) ? 1.0 : 0.0
    }

    private var unionAffectedLines: [TransitMethod] {
        var result: [TransitMethod] = []
        for alert in alerts {
            for line in alert.affectedLines where !result.contains(line) {
                result.append(line)
            }
        }
        return result
    }

    private func toggleExpanded() {
        HapticFeedback.playImpact(style: .light)
        withAnimation(Self.expandCollapseAnimation) {
            isExpanded.toggle()
        }
    }

    private func collapse() {
        guard isExpanded else { return }
        HapticFeedback.playImpact(style: .light)
        withAnimation(Self.expandCollapseAnimation) {
            isExpanded = false
        }
    }

    var body: some View {
        if let leadAlert {
            let leadTint = Self.tintColor(for: leadAlert)
            TopAnchoredAlertCardHostLayout {
                VStack(alignment: .leading, spacing: 0) {
                    if isExpandable {
                        Button(action: toggleExpanded) {
                            headerRow(for: leadAlert, tint: leadTint)
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .combine)
                        .accessibilityHint(isExpanded ? "Double-tap to collapse service alerts" : "Double-tap to expand service alert details")
                    } else {
                        headerRow(for: leadAlert, tint: leadTint)
                    }

                    if isExpandable {
                        ServiceAlertsAccordionLayout(progress: expansionProgress) {
                            expandedDropdownContent(for: leadAlert, tint: leadTint)
                                .opacity(isExpanded ? 1.0 : 0.0)
                        }
                        .clipped()
                        .allowsHitTesting(isExpanded)
                        .accessibilityHidden(!isExpanded)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .liquidGlassCard(cornerRadius: 20)
                .overlay {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(leadTint.opacity(0.28), lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .global)
                } action: { frame in
                    onFrameChange?(frame)
                }
            }
            .animation(Self.expandCollapseAnimation, value: isExpanded)
            .onDisappear {
                onCardDisappear?()
            }
        }
    }

    @ViewBuilder
    private func expandedDropdownContent(for leadAlert: TransitAlert, tint leadTint: Color) -> some View {
        let hasMiddleBody = alerts.count > 1 || leadAlert.hasAdditionalDetails
        VStack(alignment: .leading, spacing: 0) {
            if hasMiddleBody {
                Divider()
                    .padding(.horizontal, 14)

                if alerts.count == 1 {
                    alertBodyDetails(for: leadAlert, tint: leadTint)
                        .padding(.horizontal, 14)
                        .padding(.top, 12)
                        .padding(.bottom, 8)
                } else {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(Array(alerts.enumerated()), id: \.element.id) { index, alert in
                            multiAlertRow(for: alert)

                            if index < alerts.count - 1 {
                                Divider()
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
                    .padding(.bottom, 8)
                }
            }

            Divider()
                .padding(.horizontal, 14)

            Button(action: collapse) {
                HStack(spacing: 5) {
                    Spacer(minLength: 0)
                    Text(alerts.count > 1 ? "Hide Service Alerts" : "Hide Alert Details")
                        .font(.caption.weight(.semibold))
                    Image(systemName: "chevron.up")
                        .font(.system(size: 10, weight: .bold))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.secondary)
                .padding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Collapses the expanded service alert dropdown")
        }
    }

    private func headerRow(for leadAlert: TransitAlert, tint: Color) -> some View {
        HStack(alignment: .center, spacing: 10) {
            ZStack {
                Circle()
                    .fill(tint.opacity(0.15))
                    .frame(width: 32, height: 32)
                Image(systemName: Self.iconName(for: leadAlert))
                    .font(.caption.weight(.bold))
                    .foregroundStyle(tint)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(eyebrowTitle(for: leadAlert))
                        .font(.system(size: 10, weight: .heavy, design: .rounded))
                        .foregroundStyle(tint)

                    let headerLines = alerts.count == 1 ? leadAlert.affectedLines : unionAffectedLines
                    ForEach(headerLines) { line in
                        alertLinePill(for: line)
                    }

                    if alerts.count == 1, let tag = leadAlert.metadataTagText {
                        Text("· \(tag)")
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                if !(isExpanded && alerts.count > 1) {
                    Text(leadAlert.cleanTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(isExpanded ? nil : 2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Tap anywhere to close.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 6)

            if isExpandable {
                HStack(spacing: 6) {
                    if !isExpanded && alerts.count > 1 {
                        Text("+\(alerts.count - 1)")
                            .font(.caption2.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(tint)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(tint.opacity(0.14), in: Capsule())
                    }

                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    private func multiAlertRow(for alert: TransitAlert) -> some View {
        let tint = Self.tintColor(for: alert)
        return VStack(alignment: .leading, spacing: 7) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: Self.iconName(for: alert))
                        .font(.caption.weight(.bold))
                        .foregroundStyle(tint)

                    ForEach(alert.affectedLines) { line in
                        alertLinePill(for: line)
                    }

                    if let tag = alert.metadataTagText {
                        Text(tag)
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                    }

                    Spacer(minLength: 0)
                }

                Text(alert.cleanTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                collapse()
            }

            if alert.hasAdditionalDetails {
                alertBodyDetails(for: alert, tint: tint)
            }
        }
    }

    @ViewBuilder
    private func alertBodyDetails(for alert: TransitAlert, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !alert.bodyBlocks.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(alert.bodyBlocks.enumerated()), id: \.offset) { _, block in
                        switch block {
                        case .paragraph(let text):
                            Text(text)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                        case .bullet(let item):
                            HStack(alignment: .firstTextBaseline, spacing: 7) {
                                Text("•")
                                    .font(.footnote.weight(.bold))
                                    .foregroundStyle(tint)
                                Text(item)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    collapse()
                }
            }

            if let url = alert.resolvedURL {
                Link(destination: url) {
                    HStack(spacing: 5) {
                        Text(alert.linkLabelText)
                            .font(.caption.weight(.semibold))
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .foregroundStyle(tint)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(tint.opacity(0.12), in: Capsule())
                }
                .padding(.top, 2)
            }
        }
    }

    private func alertLinePill(for method: TransitMethod) -> some View {
        Text(method.rawValue)
            .font(.system(size: 9, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(method.lineColor, in: Capsule())
    }

    private func eyebrowTitle(for leadAlert: TransitAlert) -> String {
        if alerts.count > 1 {
            return "\(alerts.count) SERVICE ALERTS"
        }
        switch leadAlert.category {
        case .severeDisruption:
            return "SEVERE ALERT"
        case .serviceDisruption:
            return "SERVICE ALERT"
        case .scheduleAdvisory:
            return leadAlert.isHolidayAlert ? "HOLIDAY SCHEDULE" : "SERVICE NOTICE"
        case .facilityNotice:
            return "STATION NOTICE"
        }
    }

    fileprivate static func iconName(for alert: TransitAlert) -> String {
        switch alert.category {
        case .severeDisruption:
            return "exclamationmark.octagon.fill"
        case .serviceDisruption:
            return "exclamationmark.triangle.fill"
        case .scheduleAdvisory:
            return alert.isHolidayAlert ? "calendar" : "info.circle.fill"
        case .facilityNotice:
            return "arrow.up.arrow.down.circle.fill"
        }
    }

    fileprivate static func tintColor(for alert: TransitAlert) -> Color {
        switch alert.category {
        case .severeDisruption:
            return .red
        case .serviceDisruption:
            return .orange
        case .scheduleAdvisory:
            return .blue
        case .facilityNotice:
            return .teal
        }
    }
}

private struct NearestStationBannerCard: View {
    enum Mode: Equatable {
        case detected(stationName: String, distanceLabel: String?, isSelected: Bool)
        case locating
        case retryLocate
        case needsPermission(isDenied: Bool)
    }

    let mode: Mode
    let action: () -> Void

    private var isAlreadySelected: Bool {
        if case .detected(_, _, let isSelected) = mode {
            return isSelected
        }
        return false
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(Color.accentColor.opacity(0.15))
                        .frame(width: 32, height: 32)
                    Image(systemName: leadingIconName)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.tint)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text("NEAREST STATION")
                            .font(.system(size: 10, weight: .heavy, design: .rounded))
                            .foregroundStyle(.secondary)
                        if case .detected(_, let distanceLabel?, _) = mode {
                            Text("· \(distanceLabel)")
                                .font(.system(size: 10, weight: .semibold, design: .rounded))
                                .foregroundStyle(.secondary)
                        }
                    }

                    Text(primaryTitle)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }

                Spacer(minLength: 6)

                trailingAccessory
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .liquidGlassCard(cornerRadius: 20)
        }
        .buttonStyle(.plain)
        .disabled(isAlreadySelected || mode == .locating)
    }

    private var leadingIconName: String {
        switch mode {
        case .detected, .locating, .retryLocate:
            return "location.fill"
        case .needsPermission(let isDenied):
            return isDenied ? "location.slash.fill" : "location.fill"
        }
    }

    private var primaryTitle: String {
        switch mode {
        case .detected(let stationName, _, _):
            return stationName
        case .locating:
            return "Finding nearest station…"
        case .retryLocate:
            return "Tap to retry nearest station"
        case .needsPermission:
            return "Nearest station to your location"
        }
    }

    @ViewBuilder
    private var trailingAccessory: some View {
        switch mode {
        case .detected(_, _, let isSelected):
            if isSelected {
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
        case .locating:
            ProgressView()
                .controlSize(.small)
                .padding(.horizontal, 8)
        case .retryLocate:
            HStack(spacing: 4) {
                Image(systemName: "location.fill")
                    .font(.caption2.weight(.bold))
                Text("Locate")
                    .font(.caption.weight(.bold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .liquidGlassCapsule(tint: .accentColor, interactive: true)
        case .needsPermission(let isDenied):
            HStack(spacing: 4) {
                Image(systemName: isDenied ? "gearshape.fill" : "location.fill")
                    .font(.caption2.weight(.bold))
                Text(isDenied ? "Enable" : "Locate")
                    .font(.caption.weight(.bold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .liquidGlassCapsule(tint: .accentColor, interactive: true)
        }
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

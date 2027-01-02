//
//  ContentView.swift
//  Soundly
//
//  Created by Marcus Curry on 3/18/26.
//

import CoreLocation
import SwiftUI
#if canImport(WidgetKit)
import WidgetKit
#endif

private let summaryArrivalLimit = 3
private let savedRouteRefreshNanoseconds: UInt64 = 60 * 1_000_000_000
private let demoPreviewCacheTTL: TimeInterval = 45
private let widgetAutoReloadMinInterval: TimeInterval = 120

// `View` is the basic building block of SwiftUI screens.
// This root view does not draw much UI itself. Instead, it owns shared app state
// and passes the pieces each tab needs into smaller tab-specific views.
struct ContentView: View {
    @Environment(AuthManager.self) private var authManager
    @Environment(UserProfileSyncService.self) private var profileSync
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @Environment(\.scenePhase) private var scenePhase
    private var tipStore = OnboardingTipStore.shared
    private var watchStore = TripWatchStore.shared
    private var feedbackService = FeedbackService.shared

    // `@AppStorage` connects a Swift property to UserDefaults.
    // When the value changes here, SwiftUI writes it to storage automatically.
    // `SharedStore.defaults` points at the app group so the widget can read the same settings.
    @AppStorage(SharedStore.selectedStopIDKey, store: SharedStore.defaults) private var selectedStopID = ""
    @AppStorage(SharedStore.selectedStopNameKey, store: SharedStore.defaults) private var selectedStopName = ""
    @AppStorage(SharedStore.selectedStationIDKey, store: SharedStore.defaults) private var selectedStationID = ""
    @AppStorage(SharedStore.selectedNorthboundStopIDKey, store: SharedStore.defaults) private var selectedNorthboundStopID = ""
    @AppStorage(SharedStore.selectedSouthboundStopIDKey, store: SharedStore.defaults) private var selectedSouthboundStopID = ""
    @AppStorage(SharedStore.selectedTransitMethodKey, store: SharedStore.defaults) private var storedTransitMethodRawValue = TransitMethod.line1.rawValue
    @AppStorage(SharedStore.savedRoutesKey, store: SharedStore.defaults) private var savedRoutesRawValue = "[]"
    @AppStorage(SharedStore.appThemeKey, store: SharedStore.defaults) private var appThemeRawValue = AppTheme.system.rawValue
    @AppStorage(SharedStore.distanceUnitKey, store: SharedStore.defaults) private var distanceUnit = "miles"
    @AppStorage(SharedStore.departureAlertLeadMinutesKey, store: SharedStore.defaults) private var departureAlertLeadMinutes = SharedStore.defaultDepartureLeadMinutes
    @AppStorage(SharedStore.autoRefreshIntervalKey, store: SharedStore.defaults) private var autoRefreshInterval = 30
    @AppStorage(SharedStore.liveActivityDismissDelayKey, store: SharedStore.defaults) private var liveActivityDismissDelay = 120

    // `@StateObject` is used when this view creates and owns a reference-type object.
    // SwiftUI keeps the same UserLocationStore alive while ContentView redraws.
    @StateObject private var locationStore = UserLocationStore()

    // `@State` is local, view-owned state. Updating it causes SwiftUI to redraw
    // the parts of the UI that read the value.
    @State private var selectedTab: AppTab = .transit
    @State private var selectedTransitMethodRawValue: String =
        SharedStore.defaults.string(forKey: SharedStore.selectedTransitMethodKey) ?? TransitMethod.line1.rawValue

    // All Link arrivals (1 Line + 2 Line) fetched once for the selected station;
    // switching between 1 Line, 2 Line, and All filters this array in memory in 0ms.
    @State private var stationArrivals: [Arrival] = []
    @State private var arrivalsLoadGeneration: UInt64 = 0
    @State private var arrivalsLoadedKey: String = ""
    @State private var manualHomeRefreshCount = 0
    @State private var lastWidgetReloadAt: Date = .distantPast
    
    // Active service and holiday alerts for the selected station
    @State private var activeAlerts: [TransitAlert] = []

    // Saved routes are decoded from `savedRoutesRawValue` on launch, edited in memory,
    // then encoded back to storage whenever the user saves or deletes a route.
    @State private var savedRoutes: [SavedRoute] = []

    // Dictionary keys are route IDs. This lets each row look up its current estimate quickly.
    @State private var savedRouteEstimates: [String: SavedRouteEstimate] = [:]

    // Per-route errors also use route IDs, so one failing route does not hide all others.
    @State private var savedRouteErrors: [String: String] = [:]

    // Loading flags drive ProgressViews and help the UI explain what is happening.
    @State private var isLoadingSavedRouteEstimates = false
    @State private var savedRouteEstimateGeneration: UInt64 = 0
    @State private var isLoading = false

    // `String?` means "optional String": it can either hold text or be nil.
    // nil is useful here because it means "there is no error to show."
    @State private var errorMessage: String?
    @State private var isShowingStaleArrivals = false
    @State private var lastUpdatedAt: Date?

    // Nearby preview state is separate from selected-station arrivals so both features
    // can refresh independently.
    @State private var nearbyLinePreview: NearbyLinePreview?
    @State private var isLoadingNearbyLinePreview = false
    @State private var nearbyLinePreviewMessage: String?
    @State private var demoStations: [TransitStationPair] = TransitStation.showcaseStationPairs.shuffled()
    @State private var demoStationIndex = 0
    @State private var demoPreviewCache: [String: (preview: NearbyLinePreview, fetchedAt: Date)] = [:]

    // A simple service object that knows how to call the transit API.
    // Keeping network logic in TransitAPI keeps views mostly focused on UI and state.
    private let transitAPI = TransitAPI()

    // Keep unsupported values out of the UI even if older stored data contains them.
    private var selectedMethod: TransitMethod {
        // TransitMethod(rawValue:) tries to convert the stored string back into an enum case.
        // The `?? .line1` fallback means "if conversion fails, use 1 Line."
        let method = TransitMethod(rawValue: selectedTransitMethodRawValue) ?? .line1

        // Some enum cases may exist for internal use; productionMethods is the UI-safe list.
        return TransitMethod.productionMethods.contains(method) ? method : .line1
    }

    /// Synchronous binding that writes both in-memory `@State` and `SharedStore.defaults` in the same
    /// stack frame, preventing async `UserDefaults` KVO or Firestore echoes from reverting rapid taps.
    private var transitMethodSelectionBinding: Binding<String> {
        Binding(
            get: { selectedTransitMethodRawValue },
            set: { newValue in
                setSelectedTransitMethod(newValue)
            }
        )
    }

    private var selectedStationPair: TransitStationPair? {
        // Preferred path: selectedStationID stores the station-pair ID directly.
        if let stationPair = TransitStation.stationPair(id: selectedStationID) {
            return stationPair
        }

        // Compatibility path: older stored data may only have a single platform stop ID.
        // This finds the station pair that contains that stop.
        return TransitStation.stationPair(containing: selectedStopID)
    }

    // Station pairs have two platform stop IDs, so arrivals are fetched for both directions.
    private var selectedArrivalStopIDs: [String] {
        // Newer selections store both platform IDs. Filter removes empty strings.
        if !selectedNorthboundStopID.isEmpty || !selectedSouthboundStopID.isEmpty {
            return [selectedNorthboundStopID, selectedSouthboundStopID].filter { !$0.isEmpty }
        }

        // If we can resolve the station pair, use both platforms so Home shows both directions.
        if let selectedStationPair {
            return [
                selectedStationPair.northboundStop.stopID,
                selectedStationPair.southboundStop.stopID,
            ]
        }

        // Last fallback for manual/legacy stops: use one stop ID if present.
        return selectedStopID.isEmpty ? [] : [selectedStopID]
    }

    /// Filters the loaded station arrivals in memory so switching 1 Line / 2 Line / All is instantaneous.
    private var arrivals: [Arrival] {
        guard selectedMethod != .allRail else {
            return stationArrivals
        }
        return stationArrivals.filter { selectedMethod.matches(routeShortName: $0.routeLabel) }
    }

    /// Filters active station alerts to match the selected Link line filter while retaining station-wide notices.
    private var filteredActiveAlerts: [TransitAlert] {
        activeAlerts.filter { $0.isRelevant(for: selectedMethod) }
    }

    private var quickStartStations: [TransitStationPair] {
        TransitStation.quickStartStationPairs(
            isLocationAuthorized: locationStore.isAuthorized,
            userLocation: locationStore.location
        )
    }

    private var nearestStationDistanceMeters: CLLocationDistance? {
        guard locationStore.isAuthorized,
              let location = locationStore.location,
              let nearest = quickStartStations.first else {
            return nil
        }
        return nearest.distance(from: location)
    }

    private var selectedStationDisplayName: String {
        // Prefer the friendly station-pair name when possible.
        if let selectedStationPair {
            return selectedStationPair.name
        }

        // Manual stops may not resolve to a known station, so use the saved custom name or ID.
        return selectedStopName.isEmpty ? selectedStopID : selectedStopName
    }

    var body: some View {
        @Bindable var bindableFeedback = feedbackService
        // ContentView coordinates app state; each tab owns its own layout in a separate file.
        // `selection` binds the selected tab to `selectedTab`, so code can change tabs too.
        TabView(selection: $selectedTab) {
            HomeTabView(
                // Home needs selected-station state plus the live arrivals and nearby preview.
                selectedArrivalStopIDs: selectedArrivalStopIDs,
                selectedStationPair: selectedStationPair,
                selectedStationDisplayName: selectedStationDisplayName,
                selectedStopID: selectedStopID,

                // `transitMethodSelectionBinding` updates `@State` and `SharedStore.defaults` atomically.
                selectedTransitMethodRawValue: transitMethodSelectionBinding,
                selectedMethod: selectedMethod,
                arrivals: arrivals,
                activeAlerts: filteredActiveAlerts,
                groupedArrivalSections: groupedArrivalSections,
                isLoading: isLoading,
                errorMessage: errorMessage,
                isShowingStaleArrivals: isShowingStaleArrivals,
                lastUpdatedAt: lastUpdatedAt,
                nearbyLinePreview: nearbyLinePreview,
                nearbyLinePreviewMessage: nearbyLinePreviewMessage,
                nearestStationDistanceMeters: nearestStationDistanceMeters,
                quickStartStations: quickStartStations,
                quickSwitchStations: SharedStore.quickSwitchStations(
                    currentStationID: selectedStationPair?.id,
                    savedRoutes: savedRoutes
                ),
                isShowingNearestQuickStart: locationStore.isAuthorized && locationStore.location != nil,
                locationAuthorizationStatus: locationStore.authorizationStatus,
                isRefiningLocation: locationStore.isRefiningLocation,
                isActiveTab: selectedTab == .transit,
                reloadKey: reloadKey,
                nearbyLineReloadKey: nearbyLineReloadKey,
                onLoadArrivals: { showLoading in
                    await loadArrivals(showLoading: showLoading)
                },
                onPullToRefresh: {
                    await performHomePullToRefresh()
                },
                onRequestLocationAuthorization: {
                    locationStore.requestAuthorizationIfNeeded()
                },
                onLoadNearbyLinePreview: {
                    await loadNearbyLinePreview()
                },
                onAdvanceDemoPreview: { advance in
                    await loadDemoShowcasePreview(advance: advance)
                },
                onSelectStation: { station in
                    // The landing page quick-start buttons choose a station and jump to Home.
                    selectStation(station)
                    selectedTab = .transit
                }
            )
            .tabItem {
                Label("Home", systemImage: "tram.fill")
            }
            .tag(AppTab.transit)

            SavedRoutesTabView(
                savedRoutes: savedRoutes,
                savedRouteEstimates: savedRouteEstimates,
                savedRouteErrors: savedRouteErrors,
                isLoadingSavedRouteEstimates: isLoadingSavedRouteEstimates,
                userLocation: locationStore.location,
                isLocationAuthorized: locationStore.isAuthorized,
                onRequestLocation: {
                    if locationStore.isAuthorized {
                        locationStore.requestLocation()
                    } else {
                        locationStore.requestAuthorizationIfNeeded()
                    }
                },
                onSave: saveRoute,
                onDeleteRoute: deleteSavedRoute(id:),
                onTogglePinRoute: togglePinSavedRoute(id:),
                onCommitRouteOrder: commitSavedRouteOrder(_:),
                onRefresh: {
                    await loadSavedRouteEstimates(showLoading: true)
                }
            )
            .tabItem {
                Label("Saved Routes", systemImage: "bookmark")
            }
            .tag(AppTab.favorites)
        }
        .background(alignment: .topLeading) {
            // Invisible; pre-caches map tiles along the Link corridor for the Saved Routes map.
            MapTileWarmer()
                .frame(width: 390, height: 780)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .preferredColorScheme(
            ProAccessRules.effectiveAppTheme(appThemeRawValue, isPro: subscriptionManager.isPro).colorScheme
        )
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                if let entryPoint = feedbackService.activeCaptureBannerEntryPoint {
                    ShakeOrScreenshotFeedbackBanner(
                        entryPoint: entryPoint,
                        onTapReport: {
                            feedbackService.presentFeedbackSheet(
                                category: .bug,
                                entryPoint: entryPoint
                            )
                        },
                        onDismiss: {
                            feedbackService.dismissCaptureBanner()
                        }
                    )
                    .padding(.horizontal, 14)
                    .padding(.top, 6)
                    .transition(.move(edge: .top).combined(with: .opacity))
                } else if let toast = feedbackService.confirmationToastMessage {
                    FeedbackConfirmationToast(message: toast)
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.34, dampingFraction: 0.82), value: feedbackService.activeCaptureBannerEntryPoint)
            .animation(.spring(response: 0.32, dampingFraction: 0.84), value: feedbackService.confirmationToastMessage)
        }
        .overlay(alignment: .bottom) {
            if let pendingTrain = watchStore.pendingArrivalFeedback,
               feedbackService.presentedDraft == nil {
                WatchedTrainArrivalAccuracyCard(
                    context: pendingTrain,
                    submittedRating: watchStore.submittedArrivalFeedbackRating,
                    isSubmitting: feedbackService.isSubmitting,
                    onSelectRating: { rating in
                        submitQuickArrivalAccuracy(rating: rating, context: pendingTrain)
                    },
                    onAddNote: { rating in
                        watchStore.dismissArrivalFeedbackPrompt()
                        feedbackService.presentFeedbackSheet(
                            category: .arrivalAccuracy,
                            topic: rating.displayTitle,
                            entryPoint: .watchArrivalPrompt,
                            accuracyRating: rating,
                            watchedTrain: pendingTrain
                        )
                    },
                    onDismiss: {
                        watchStore.dismissArrivalFeedbackPrompt()
                    }
                )
                .padding(.horizontal, 14)
                .padding(.bottom, 58)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.36, dampingFraction: 0.84), value: watchStore.pendingArrivalFeedback?.id)
        .sheet(item: $bindableFeedback.presentedDraft) { draft in
            FeedbackSheetView(draft: draft)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .onAppear {
            // `onAppear` runs when this root view first appears.
            // It is a good place to repair stored values and load persisted route data.
            ensureProductionTransitMethod()
            loadSavedRoutesFromStorage()
            if let currentPair = selectedStationPair {
                SharedStore.recordRecentStationID(currentPair.id)
            }
            watchStore.evaluateArrivalPromptIfArrived()
        }
        .onOpenURL { url in
            if ProDeepLink.isHomeURL(url) {
                selectedTab = .transit
            } else if let stationID = ProDeepLink.stationID(from: url),
                      TransitStation.stationPair(id: stationID) != nil {
                selectedTab = .transit
            }
        }
        .task(id: watchedTrainPostBoardingTimerKey) {
            guard scenePhase == .active,
                  let watch = watchStore.activeWatch,
                  let boardingStart = watch.boardingObservedAt else {
                return
            }
            let targetDate = boardingStart.addingTimeInterval(TripWatchStore.postBoardingPromptDwellSeconds + 0.25)
            let remaining = targetDate.timeIntervalSinceNow
            if remaining > 0 {
                try? await Task.sleep(nanoseconds: UInt64(min(remaining, 120) * 1_000_000_000))
            }
            guard !Task.isCancelled, scenePhase == .active else { return }
            watchStore.evaluateArrivalPromptIfArrived()
        }
        .onChange(of: selectedTransitMethodRawValue) {
            ensureProductionTransitMethod()
            TripWatchStore.shared.reconcileHome(
                arrivals: arrivals,
                stationName: selectedStationDisplayName,
                selectedMethod: selectedMethod,
                isPro: subscriptionManager.isPro
            )
            reloadTransitWidget(force: true)
        }
        .onChange(of: storedTransitMethodRawValue) { _, newStoredValue in
            // Accept external updates (StationPickerView, Reset Preferences, or verified remote sync),
            // while ignoring delayed UserDefaults KVO notifications already superseded by a newer tap.
            let authoritativeValue = SharedStore.defaults.string(forKey: SharedStore.selectedTransitMethodKey)
                ?? TransitMethod.line1.rawValue
            guard newStoredValue == authoritativeValue,
                  selectedTransitMethodRawValue != authoritativeValue else {
                return
            }
            selectedTransitMethodRawValue = authoritativeValue
        }
        .onChange(of: cloudPreferencesFingerprint) {
            guard let uid = authManager.currentUser?.uid else {
                if authManager.isGuest {
                    SharedStore.persistActiveSessionToUserScope(uid: SharedStore.guestSessionUID)
                }
                return
            }
            if profileSync.isHydratedForActiveUser {
                profileSync.noteLocalPreferenceMutation()
            } else {
                SharedStore.persistActiveSessionToUserScope(uid: uid)
            }
        }
        .onChange(of: savedRoutesRawValue) {
            // Keep in-memory routes in sync when Cloud Firestore or session activation updates savedRoutesRawValue.
            let decoded = SavedRoute.decodeList(from: savedRoutesRawValue)
            if decoded != savedRoutes {
                savedRoutes = decoded
                let active = ProAccessRules.partitionedRoutes(decoded, isPro: subscriptionManager.isPro).active
                TripWatchStore.shared.reconcile(
                    activeRoutes: active,
                    estimates: savedRouteEstimates,
                    isPro: subscriptionManager.isPro
                )
            }
        }
        .task(id: "\(cloudPreferencesFingerprint)-\(profileSync.isHydratedForActiveUser)") {
            guard profileSync.isHydratedForActiveUser else { return }
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled, let user = authManager.currentUser else { return }
            await profileSync.pushCurrentPreferences(for: user)
        }
        .onChange(of: subscriptionManager.isPro) { _, newIsPro in
            let active = ProAccessRules.partitionedRoutes(savedRoutes, isPro: newIsPro).active
            TripWatchStore.shared.reconcile(
                activeRoutes: active,
                estimates: savedRouteEstimates,
                isPro: newIsPro
            )
        }
        .onChange(of: tipStore.pendingProQuickAction) { _, newAction in
            guard newAction != nil else { return }
            switch newAction {
            case .tryDynamicIslandOnHome, .styleHomeScreenWidget:
                selectedTab = .transit
            case .openRoutesAndCustomIcons:
                _ = tipStore.consumePendingProQuickAction()
                selectedTab = .favorites
            case .none:
                break
            }
        }
        .onChange(of: tipStore.pendingTourNavigation) { _, newRequest in
            guard let newRequest else { return }
            switch newRequest {
            case .switchToSavedRoutesTab:
                _ = tipStore.consumePendingTourNavigation()
                selectedTab = .favorites
            case .switchToHomeTab,
                 .openHomeStationPicker,
                 .openCommuteAlerts,
                 .openRideStats,
                 .openAlertsAndPermissions:
                selectedTab = .transit
            }
        }
        .task(id: "\(savedRoutesReloadKey)-\(scenePhase == .active)") {
            guard scenePhase == .active else { return }
            // `.task(id:)` reruns when routes, Pro state, or foreground phase changes.
            await refreshSavedRouteEstimatesWhileVisible()
        }
    }

    private var cloudPreferencesFingerprint: String {
        [
            selectedStationID,
            selectedStopID,
            selectedStopName,
            selectedNorthboundStopID,
            selectedSouthboundStopID,
            selectedTransitMethodRawValue,
            appThemeRawValue,
            distanceUnit,
            String(departureAlertLeadMinutes),
            String(autoRefreshInterval),
            String(liveActivityDismissDelay),
            savedRoutesRawValue,
        ].joined(separator: "§")
    }

    private func refreshSavedRouteEstimatesWhileVisible() async {
        var shouldShowLoading = savedRouteEstimates.isEmpty
        while !Task.isCancelled {
            await loadSavedRouteEstimates(showLoading: shouldShowLoading)
            shouldShowLoading = false
            let sleepNanoseconds: UInt64 = {
                if let watch = watchStore.activeWatch,
                   case .savedRoute = watch.source,
                   watch.boardingObservedAt != nil || watch.arrivalDate.timeIntervalSinceNow <= 180 {
                    return 8 * 1_000_000_000
                }
                return savedRouteRefreshNanoseconds
            }()
            try? await Task.sleep(nanoseconds: sleepNanoseconds)
        }
    }

    /// Identifies the current home-station request so line switches swap in-memory without re-fetching.
    private var reloadKey: String {
        selectedArrivalStopIDs.joined(separator: ",")
    }

    /// Activates only AFTER the watched train has actually shown `'Boarding'` at the selected station.
    private var watchedTrainPostBoardingTimerKey: String {
        guard scenePhase == .active,
              let watch = watchStore.activeWatch,
              let boardingStart = watch.boardingObservedAt else {
            return "waiting-for-boarding"
        }
        return "\(watch.boardingStationName)|\(watch.stableTrainKey)|\(Int(boardingStart.timeIntervalSince1970))"
    }

    private func submitQuickArrivalAccuracy(
        rating: ArrivalAccuracyRating,
        context: WatchedTrainFeedbackContext
    ) {
        HapticFeedback.playNotification(type: .success)
        watchStore.markArrivalFeedbackSubmitted(rating: rating)

        guard let uid = authManager.currentUser?.uid else {
            feedbackService.showConfirmationToast("Rating noted — sign in anytime to share ETA feedback.")
            return
        }
        let isPro = subscriptionManager.isPro
        Task {
            try? await feedbackService.submit(
                uid: uid,
                category: .arrivalAccuracy,
                topic: rating.displayTitle,
                message: "",
                entryPoint: .watchArrivalPrompt,
                includeDiagnostics: true,
                isPro: isPro,
                accuracyRating: rating,
                watchedTrain: context
            )
        }
    }

    /// Identifies the saved-route estimate request so route edits immediately refresh travel times.
    private var savedRoutesReloadKey: String {
        // Changing any route detail or Pro entitlement should trigger a fresh estimate lookup.
        let routesKey = savedRoutes
            .map { "\($0.id):\($0.transitMethod.rawValue):\($0.originStationID):\($0.destinationStationID)" }
            .joined(separator: "|")
        return "\(subscriptionManager.isPro):\(routesKey)"
    }

    /// Splits arrivals by direction for the selected station pair.
    private var groupedArrivalSections: [ArrivalSection] {
        // If the selected stop is manual and not a station pair, there is no reliable
        // north/south grouping, so show one generic section.
        guard selectedStationPair != nil else {
            return [ArrivalSection(title: "Upcoming Arrivals", arrivals: arrivals)]
        }

        // `filter` creates new arrays containing only arrivals that match each direction.
        let sections = [
            ArrivalSection(
                title: "To Lynnwood",
                direction: .primary,
                arrivals: arrivals.filter { $0.routeDirection == .primary }
            ),
            ArrivalSection(
                title: "To Federal Way / Downtown Redmond",
                direction: .secondary,
                arrivals: arrivals.filter { $0.routeDirection == .secondary }
            ),
            ArrivalSection(
                title: "Other Link Trips",
                direction: .unknown,
                arrivals: arrivals.filter { $0.routeDirection == .unknown }
            ),
        ]

        // Avoid empty section headers in the UI.
        return sections.filter { !$0.arrivals.isEmpty }
    }

    /// Buckets location/authorization changes into a stable key for nearby-station refreshes.
    private var nearbyLineReloadKey: String {
        let authorizationKey = String(locationStore.authorizationStatus.rawValue)
        let refinementKey = locationStore.isRefiningLocation ? "refining" : "ready"
        guard let location = locationStore.location else {
            return "nearby-\(authorizationKey)-\(refinementKey)-none"
        }

        // Rounding coordinates into integer buckets prevents tiny GPS changes from
        // causing too many reloads while still reacting to meaningful location changes.
        let latitudeKey = Int(location.coordinate.latitude * 1_000)
        let longitudeKey = Int(location.coordinate.longitude * 1_000)
        let accuracyKey = Int(location.horizontalAccuracy)
        return "nearby-\(authorizationKey)-\(refinementKey)-\(latitudeKey)-\(longitudeKey)-\(accuracyKey)"
    }

    /// Handles user-initiated pull-to-refresh on the Home tab (both selected-station and landing views).
    /// Runs inside an unstructured task so transient SwiftUI view updates during the pull-down gesture
    /// never cancel the in-flight request, bypasses local HTTP cache, refreshes location when authorized,
    /// and maintains a brief minimum spinner dwell so fast responses still give clear visual confirmation.
    @MainActor
    private func performHomePullToRefresh() async {
        let refreshTask = Task { @MainActor in
            let startedAt = ContinuousClock.now
            manualHomeRefreshCount += 1
            defer { manualHomeRefreshCount = max(0, manualHomeRefreshCount - 1) }

            if locationStore.isAuthorized {
                locationStore.requestLocation()
            }

            let didSucceed: Bool
            if selectedArrivalStopIDs.isEmpty {
                if isLocationAvailableForPreview {
                    await loadNearbyLinePreview(bypassCache: true)
                    didSucceed = nearbyLinePreviewMessage == nil
                } else {
                    await loadDemoShowcasePreview(advance: false, forceRefresh: true)
                    didSucceed = true
                }
            } else {
                await loadArrivals(
                    showLoading: false,
                    bypassCache: true,
                    forceWidgetReload: true,
                    isManualRefresh: true
                )
                if selectedStationPair == nil {
                    await loadNearbyLinePreview(bypassCache: true)
                }
                didSucceed = errorMessage == nil
            }

            let elapsed = ContinuousClock.now - startedAt
            let minimumDwell: Duration = .milliseconds(350)
            if elapsed < minimumDwell {
                try? await Task.sleep(for: minimumDwell - elapsed)
            }

            if didSucceed {
                HapticFeedback.playImpact(style: .light)
            }
        }

        await refreshTask.value
    }

    /// Loads all Link arrivals (1 Line + 2 Line) for the current home station once per refresh,
    /// allowing the line filter to swap displayed trains instantly in memory.
    @MainActor
    private func loadArrivals(
        showLoading: Bool = true,
        bypassCache: Bool = false,
        forceWidgetReload: Bool = false,
        isManualRefresh: Bool = false
    ) async {
        let stopIDs = selectedArrivalStopIDs
        let targetReloadKey = reloadKey

        // Avoid letting a periodic background poll supersede an in-flight manual pull-to-refresh for the same station.
        if !isManualRefresh && manualHomeRefreshCount > 0 && arrivalsLoadedKey == targetReloadKey {
            return
        }

        arrivalsLoadGeneration &+= 1
        let requestGen = arrivalsLoadGeneration

        // `guard` exits early if there is no station selected.
        guard !stopIDs.isEmpty else {
            stationArrivals = []
            arrivalsLoadedKey = ""
            activeAlerts = []
            errorMessage = nil
            isShowingStaleArrivals = false
            TripWatchStore.shared.reconcileHome(
                arrivals: [],
                stationName: "",
                selectedMethod: selectedMethod,
                isPro: subscriptionManager.isPro
            )
            return
        }

        // When switching stations, immediately swap to cached data for the new station (or clear old stop data).
        if arrivalsLoadedKey != targetReloadKey {
            if let cached = SharedStore.loadStationArrivalsCache(forStopIDs: stopIDs) {
                stationArrivals = cached.arrivals
                activeAlerts = cached.alerts
                lastUpdatedAt = cached.timestamp
                isShowingStaleArrivals = true
                arrivalsLoadedKey = targetReloadKey
            } else {
                stationArrivals = []
                activeAlerts = []
                isShowingStaleArrivals = false
                arrivalsLoadedKey = targetReloadKey
            }
        } else if stationArrivals.isEmpty, let cached = SharedStore.loadStationArrivalsCache(forStopIDs: stopIDs) {
            stationArrivals = cached.arrivals
            activeAlerts = cached.alerts
            lastUpdatedAt = cached.timestamp
            isShowingStaleArrivals = true
        }

        let shouldShowLoading = showLoading || stationArrivals.isEmpty
        if shouldShowLoading {
            isLoading = true
        }
        defer {
            if shouldShowLoading && arrivalsLoadGeneration == requestGen {
                isLoading = false
            }
        }

        do {
            // Fetch `.allRail` once per platform so 1 Line, 2 Line, and All share the same payload.
            let (fetchedArrivals, fetchedAlerts) = try await withThrowingTaskGroup(of: (arrivals: [Arrival], alerts: [TransitAlert]).self) { group in
                for stopID in stopIDs {
                    group.addTask {
                        try await transitAPI.fetchArrivalsAndAlerts(
                            stopID: stopID,
                            method: .allRail,
                            bypassCache: bypassCache
                        )
                    }
                }

                var combinedArrivals: [Arrival] = []
                var combinedAlerts: [TransitAlert] = []
                for try await result in group {
                    combinedArrivals.append(contentsOf: result.arrivals)
                    combinedAlerts.append(contentsOf: result.alerts)
                }

                return (combinedArrivals, combinedAlerts)
            }

            // Strict Generation & Key Guard: Never let a slower previous station's fetch overwrite a newer station.
            guard !Task.isCancelled,
                  arrivalsLoadGeneration == requestGen,
                  reloadKey == targetReloadKey else {
                return
            }

            let sortedArrivals = fetchedArrivals.sorted { $0.effectiveArrivalDate < $1.effectiveArrivalDate }
            stationArrivals = sortedArrivals
            arrivalsLoadedKey = targetReloadKey
            TripWatchStore.shared.reconcileHome(
                arrivals: arrivals,
                stationName: selectedStationDisplayName,
                selectedMethod: selectedMethod,
                isPro: subscriptionManager.isPro
            )

            let uniqueAlerts = TransitAPI.deduplicatedAndSortedAlerts(fetchedAlerts)
            activeAlerts = uniqueAlerts

            // A successful refresh clears error/stale state and shares the fresh station snapshot with TransitWidget.
            errorMessage = nil
            isShowingStaleArrivals = false
            feedbackService.recordApiHealthy()
            let now = Date.now
            lastUpdatedAt = now
            SharedStore.saveStationArrivalsCache(
                stopIDs: stopIDs,
                arrivals: sortedArrivals,
                alerts: uniqueAlerts,
                timestamp: now
            )
            reloadTransitWidget(force: forceWidgetReload)
        } catch {
            guard !Task.isCancelled,
                  !TransitAPI.isCancellationError(error),
                  arrivalsLoadGeneration == requestGen,
                  reloadKey == targetReloadKey else {
                return
            }

            // If there is no prior data (neither in memory nor from cache), show the actual error.
            if stationArrivals.isEmpty {
                errorMessage = error.localizedDescription
                isShowingStaleArrivals = false
                feedbackService.recordApiError(error.localizedDescription)
            } else {
                // If we already have arrivals (either in memory or from cache), keep showing them and explain that they may be old.
                errorMessage = "Couldn't refresh live arrivals. Showing the last successful update."
                isShowingStaleArrivals = true
                feedbackService.recordApiStaleFallback(reason: error.localizedDescription)
            }
        }
    }

    /// Refreshes every saved route card by fetching the next useful train at each route origin.
    @MainActor
    private func loadSavedRouteEstimates(showLoading: Bool = true) async {
        savedRouteEstimateGeneration &+= 1
        let requestGen = savedRouteEstimateGeneration

        guard !savedRoutes.isEmpty else {
            savedRouteEstimates = [:]
            savedRouteErrors = [:]
            TripWatchStore.shared.reconcile(
                activeRoutes: [],
                estimates: [:],
                isPro: subscriptionManager.isPro
            )
            return
        }

        let shouldShowLoading = showLoading || savedRouteEstimates.isEmpty
        if shouldShowLoading {
            isLoadingSavedRouteEstimates = true
        }
        defer {
            if shouldShowLoading && savedRouteEstimateGeneration == requestGen {
                isLoadingSavedRouteEstimates = false
            }
        }

        let routes = ProAccessRules.partitionedRoutes(savedRoutes, isPro: subscriptionManager.isPro).active
        guard !routes.isEmpty else {
            savedRouteEstimates = [:]
            savedRouteErrors = [:]
            TripWatchStore.shared.reconcile(
                activeRoutes: [],
                estimates: [:],
                isPro: subscriptionManager.isPro
            )
            return
        }
        let transitAPI = transitAPI
        var nextEstimates: [String: SavedRouteEstimate] = [:]
        var nextErrors: [String: String] = [:]

        var validPlans: [(routeID: String, signature: String, plan: SavedRoutePlan)] = []
        for route in routes {
            if let plan = route.plan {
                validPlans.append((route.id, route.stateSignature, plan))
            } else {
                nextErrors[route.id] = "Choose two stations on the same line."
            }
        }

        // Fetch each unique origin platform stop once (`.allRail`), even if multiple saved routes
        // depart from the same station (e.g., Westlake -> UW and Westlake -> Bellevue).
        let uniqueOriginStopIDs = Array(Set(validPlans.map(\.plan.originStopID)))
        var stopResults: [String: Result<[Arrival], Error>] = [:]

        await withTaskGroup(of: (String, Result<[Arrival], Error>).self) { group in
            for originStopID in uniqueOriginStopIDs {
                group.addTask {
                    do {
                        let arrivals = try await transitAPI.fetchArrivals(stopID: originStopID, method: .allRail)
                        return (originStopID, .success(arrivals))
                    } catch {
                        return (originStopID, .failure(error))
                    }
                }
            }

            for await (originStopID, result) in group {
                stopResults[originStopID] = result
            }
        }

        for item in validPlans {
            // Strict Rule #2: Reject any result whose route was edited, swapped, or deleted while fetching
            guard let currentRoute = savedRoutes.first(where: { $0.id == item.routeID }),
                  currentRoute.stateSignature == item.signature,
                  let result = stopResults[item.plan.originStopID] else {
                continue
            }

            switch result {
            case .success(let allStopArrivals):
                // Strict Rule #1: Match the route's corridor (both 1 & 2 Line on shared segments, or single line otherwise)
                // and `plan.direction`; never fall back to opposite directions
                let matchingArrivals = item.plan.matchingArrivals(from: allStopArrivals)
                guard let arrival = matchingArrivals.first else {
                    nextErrors[item.routeID] = "No matching trains are posted in the next hour."
                    continue
                }
                nextEstimates[item.routeID] = item.plan.estimate(
                    using: arrival,
                    upcomingArrivals: matchingArrivals
                )
            case .failure(let error):
                nextErrors[item.routeID] = error.localizedDescription
            }
        }

        // Strict Generation Guard: Discard superseded concurrent requests
        guard !Task.isCancelled, savedRouteEstimateGeneration == requestGen else { return }

        withAnimation(.smooth(duration: 0.30)) {
            savedRouteEstimates = nextEstimates
            savedRouteErrors = nextErrors
        }

        let currentActive = ProAccessRules.partitionedRoutes(savedRoutes, isPro: subscriptionManager.isPro).active
        TripWatchStore.shared.reconcile(
            activeRoutes: currentActive,
            estimates: nextEstimates,
            isPro: subscriptionManager.isPro
        )
    }

    private var isLocationAvailableForPreview: Bool {
        locationStore.isAuthorized && locationStore.location != nil
    }

    private var shouldKeepDemoPreview: Bool {
        selectedArrivalStopIDs.isEmpty && !isLocationAvailableForPreview
    }

    /// Finds the closest Link station and shows one northbound and one south/eastbound preview.
    @MainActor
    private func loadNearbyLinePreview(bypassCache: Bool = false) async {
        switch locationStore.authorizationStatus {
        case .notDetermined:
            // User has not answered the location permission prompt yet.
            if !shouldKeepDemoPreview {
                nearbyLinePreview = nil
            }
            nearbyLinePreviewMessage = "Share your location to see the closest Link station."
            return
        case .denied, .restricted:
            // Permission is unavailable, so explain how the feature can be enabled.
            if !shouldKeepDemoPreview {
                nearbyLinePreview = nil
            }
            nearbyLinePreviewMessage = "Enable location access to see nearby Link arrivals."
            return
        case .authorizedAlways, .authorizedWhenInUse:
            // Permission is good; continue to location checks below.
            break
        @unknown default:
            // Future iOS versions can add cases. This keeps the app safe if that happens.
            if !shouldKeepDemoPreview {
                nearbyLinePreview = nil
            }
            nearbyLinePreviewMessage = "Location availability is unknown right now."
            return
        }

        guard let location = locationStore.location else {
            // Authorization alone is not enough; Core Location still has to produce a coordinate.
            if !shouldKeepDemoPreview {
                nearbyLinePreview = nil
            }
            nearbyLinePreviewMessage = locationStore.lastErrorMessage ?? "Refining your location for the closest Link station..."
            return
        }

        if !bypassCache && locationStore.isRefiningLocation && location.horizontalAccuracy > UserLocationStore.targetHorizontalAccuracy {
            // Wait for better accuracy so the nearest-station recommendation is less jumpy.
            if nearbyLinePreview?.isDemoShowcase != true {
                nearbyLinePreview = nil
            }
            nearbyLinePreviewMessage = "Refining your location for the closest Link station..."
            return
        }

        let previewMethod: TransitMethod = selectedArrivalStopIDs.isEmpty ? .allRail : selectedMethod
        guard let nearestStation = TransitStationPair.nearestStationPair(to: location, for: previewMethod) else {
            nearbyLinePreview = nil
            nearbyLinePreviewMessage = "No nearby Link stations are available."
            return
        }

        isLoadingNearbyLinePreview = true
        defer { isLoadingNearbyLinePreview = false }

        do {
            // `async let` starts both network calls at the same time.
            async let northboundArrivals = transitAPI.fetchArrivals(
                stopID: nearestStation.northboundStop.stopID,
                method: .allRail,
                bypassCache: bypassCache
            )
            async let southboundArrivals = transitAPI.fetchArrivals(
                stopID: nearestStation.southboundStop.stopID,
                method: .allRail,
                bypassCache: bypassCache
            )

            nearbyLinePreview = NearbyLinePreview(
                station: nearestStation,
                northboundArrivals: Array(try await northboundArrivals.prefix(summaryArrivalLimit)),
                southboundArrivals: Array(try await southboundArrivals.prefix(summaryArrivalLimit)),
                distanceMeters: nearestStation.distance(from: location),
                isDemoShowcase: false
            )
            nearbyLinePreviewMessage = nil
        } catch {
            if nearbyLinePreview == nil || nearbyLinePreview?.isDemoShowcase == true {
                nearbyLinePreview = nil
            }
            nearbyLinePreviewMessage = error.localizedDescription
        }
    }

    /// Rotates through shuffled Link stations every 5 seconds on the landing page when location isn't available.
    @MainActor
    private func loadDemoShowcasePreview(advance: Bool, forceRefresh: Bool = false) async {
        guard shouldKeepDemoPreview else { return }
        if demoStations.isEmpty {
            demoStations = TransitStation.showcaseStationPairs.shuffled()
        }
        guard !demoStations.isEmpty else { return }

        if advance {
            let previousID = demoStations[demoStationIndex % demoStations.count].id
            demoStationIndex += 1
            if demoStationIndex >= demoStations.count {
                demoStationIndex = 0
                var reshuffled = TransitStation.showcaseStationPairs.shuffled()
                if reshuffled.count > 1, reshuffled.first?.id == previousID {
                    reshuffled.swapAt(0, 1)
                }
                demoStations = reshuffled
            }
        }

        let currentStation = demoStations[demoStationIndex % demoStations.count]
        if let preview = await fetchOrCachedDemoPreview(for: currentStation, forceRefresh: forceRefresh),
           shouldKeepDemoPreview {
            withAnimation(.smooth(duration: 0.35)) {
                nearbyLinePreview = preview
            }
        }

        // Pre-warm the next station in the background so the next 5-second transition is instant.
        if !forceRefresh, demoStations.count > 1 {
            let nextStation = demoStations[(demoStationIndex + 1) % demoStations.count]
            Task { @MainActor in
                _ = await fetchOrCachedDemoPreview(for: nextStation)
            }
        }
    }

    @MainActor
    private func fetchOrCachedDemoPreview(
        for station: TransitStationPair,
        forceRefresh: Bool = false
    ) async -> NearbyLinePreview? {
        if !forceRefresh,
           let cached = demoPreviewCache[station.id],
           Date().timeIntervalSince(cached.fetchedAt) < demoPreviewCacheTTL {
            return cached.preview
        }

        do {
            async let northboundArrivals = transitAPI.fetchArrivals(
                stopID: station.northboundStop.stopID,
                method: .allRail,
                bypassCache: forceRefresh
            )
            async let southboundArrivals = transitAPI.fetchArrivals(
                stopID: station.southboundStop.stopID,
                method: .allRail,
                bypassCache: forceRefresh
            )
            let preview = NearbyLinePreview(
                station: station,
                northboundArrivals: Array(try await northboundArrivals.prefix(summaryArrivalLimit)),
                southboundArrivals: Array(try await southboundArrivals.prefix(summaryArrivalLimit)),
                distanceMeters: nil,
                isDemoShowcase: true
            )
            demoPreviewCache[station.id] = (preview, .now)
            return preview
        } catch {
            return demoPreviewCache[station.id]?.preview
        }
    }

    /// Asks WidgetKit to redraw immediately on explicit changes, or throttled during rapid foreground polling
    /// so `5s` / `10s` Turbo Refresh never exhausts iOS's daily WidgetKit reload budget.
    private func reloadTransitWidget(force: Bool = true) {
        let now = Date.now
        if !force, now.timeIntervalSince(lastWidgetReloadAt) < widgetAutoReloadMinInterval {
            return
        }
        lastWidgetReloadAt = now
        SharedStore.reloadAllTransitWidgets()
    }

    private func setSelectedTransitMethod(_ rawValue: String) {
        if selectedTransitMethodRawValue != rawValue {
            selectedTransitMethodRawValue = rawValue
        }
        SharedStore.defaults.set(rawValue, forKey: SharedStore.selectedTransitMethodKey)
        if storedTransitMethodRawValue != rawValue {
            storedTransitMethodRawValue = rawValue
        }
        profileSync.noteLocalPreferenceMutation()
    }

    /// Repairs stored transit-method values that are no longer supported in the production UI.
    private func ensureProductionTransitMethod() {
        guard let method = TransitMethod(rawValue: selectedTransitMethodRawValue),
              TransitMethod.productionMethods.contains(method) else {
            setSelectedTransitMethod(TransitMethod.line1.rawValue)
            return
        }
    }

    /// Saves a station pair as the home station and records both platform stop IDs.
    private func selectStation(_ station: TransitStationPair) {
        let method: TransitMethod
        if station.isOnLine2 && !station.isOnLine1 {
            method = .line2
        } else if station.isOnLine1 && !station.isOnLine2 {
            method = .line1
        } else {
            method = selectedMethod == .allRail ? .line1 : selectedMethod
        }
        selectedStationID = station.id
        selectedStopID = station.southboundStop.stopID
        selectedStopName = station.name
        selectedNorthboundStopID = station.northboundStop.stopID
        selectedSouthboundStopID = station.southboundStop.stopID
        setSelectedTransitMethod(method.rawValue)
        SharedStore.recordRecentStationID(station.id)
        AppAnalytics.logStationSelected(
            stationID: station.id,
            stationName: station.name,
            method: method,
            source: "home"
        )
        AppAnalytics.logWidgetConfigured(stationName: station.name, method: method)
        reloadTransitWidget(force: true)
    }

    /// Decodes saved-route JSON from AppStorage into editable route models.
    private func loadSavedRoutesFromStorage() {
        savedRoutes = SavedRoute.normalizedPinOrder(SavedRoute.decodeList(from: savedRoutesRawValue))
    }

    /// Encodes the current saved routes back into AppStorage and the signed-in user's local scope.
    private func persistSavedRoutes() {
        savedRoutesRawValue = SavedRoute.encodeList(savedRoutes)
        if authManager.currentUser != nil {
            profileSync.noteLocalPreferenceMutation()
        }
    }

    /// Inserts new routes or replaces an existing route with the same ID.
    private func saveRoute(_ route: SavedRoute) {
        if let index = savedRoutes.firstIndex(where: { $0.id == route.id }) {
            let previous = savedRoutes[index]
            let isPureDirectionSwap =
                previous.originStationID == route.destinationStationID &&
                previous.destinationStationID == route.originStationID &&
                previous.transitMethod == route.transitMethod

            if !isPureDirectionSwap && (
                previous.originStationID != route.originStationID ||
                previous.destinationStationID != route.destinationStationID ||
                previous.transitMethod != route.transitMethod
            ) {
                savedRouteEstimates.removeValue(forKey: route.id)
            }
            savedRouteErrors.removeValue(forKey: route.id)

            HapticFeedback.playNotification(type: .success)
            withAnimation(.smooth(duration: 0.30)) {
                savedRoutes[index] = route
            }
        } else {
            guard ProAccessRules.canAddSavedRoute(
                currentCount: savedRoutes.count,
                isPro: subscriptionManager.isPro
            ) else {
                return
            }
            HapticFeedback.playNotification(type: .success)
            savedRoutes.append(route)
            tipStore.unlockMilestone(.firstRouteSaved)
        }

        persistSavedRoutes()

        let active = ProAccessRules.partitionedRoutes(savedRoutes, isPro: subscriptionManager.isPro).active
        TripWatchStore.shared.reconcile(
            activeRoutes: active,
            estimates: savedRouteEstimates,
            isPro: subscriptionManager.isPro
        )
    }

    /// Removes a route by its stable ID.
    private func deleteSavedRoute(id: String) {
        HapticFeedback.playImpact(style: .light)
        savedRoutes.removeAll { $0.id == id }
        savedRouteEstimates.removeValue(forKey: id)
        savedRouteErrors.removeValue(forKey: id)
        persistSavedRoutes()
        Task {
            await CommuteAlertService.removeAlerts(forRouteID: id)
        }

        let active = ProAccessRules.partitionedRoutes(savedRoutes, isPro: subscriptionManager.isPro).active
        TripWatchStore.shared.reconcile(
            activeRoutes: active,
            estimates: savedRouteEstimates,
            isPro: subscriptionManager.isPro
        )
    }

    /// Toggles pin state for a route, keeping pinned routes grouped at the top across List and Map views.
    private func togglePinSavedRoute(id: String) {
        HapticFeedback.playImpact(style: .medium)
        withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
            savedRoutes = SavedRoute.togglingPin(routeID: id, in: savedRoutes)
        }
        persistSavedRoutes()
    }

    /// Atomically commits a finalized drag-reorder sequence without triggering a second layout animation.
    private func commitSavedRouteOrder(_ orderedActiveIDs: [String]) {
        let reordered = SavedRoute.applyingActiveOrder(orderedActiveIDs, to: savedRoutes)
        guard reordered != savedRoutes else { return }
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            savedRoutes = reordered
        }
        persistSavedRoutes()
    }
}

private enum AppTab {
    case transit
    case favorites
}

struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView()
            .environment(AuthManager())
            .environment(UserProfileSyncService())
            .environment(SubscriptionManager())
    }
}

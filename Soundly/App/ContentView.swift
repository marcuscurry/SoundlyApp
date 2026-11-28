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

// `View` is the basic building block of SwiftUI screens.
// This root view does not draw much UI itself. Instead, it owns shared app state
// and passes the pieces each tab needs into smaller tab-specific views.
struct ContentView: View {
    @Environment(AuthManager.self) private var authManager
    @Environment(UserProfileSyncService.self) private var profileSync
    @Environment(SubscriptionManager.self) private var subscriptionManager

    // `@AppStorage` connects a Swift property to UserDefaults.
    // When the value changes here, SwiftUI writes it to storage automatically.
    // `SharedStore.defaults` points at the app group so the widget can read the same settings.
    @AppStorage(SharedStore.selectedStopIDKey, store: SharedStore.defaults) private var selectedStopID = ""
    @AppStorage(SharedStore.selectedStopNameKey, store: SharedStore.defaults) private var selectedStopName = ""
    @AppStorage(SharedStore.selectedStationIDKey, store: SharedStore.defaults) private var selectedStationID = ""
    @AppStorage(SharedStore.selectedNorthboundStopIDKey, store: SharedStore.defaults) private var selectedNorthboundStopID = ""
    @AppStorage(SharedStore.selectedSouthboundStopIDKey, store: SharedStore.defaults) private var selectedSouthboundStopID = ""
    @AppStorage(SharedStore.selectedTransitMethodKey, store: SharedStore.defaults) private var selectedTransitMethodRawValue = TransitMethod.line1.rawValue
    @AppStorage(SharedStore.savedRoutesKey, store: SharedStore.defaults) private var savedRoutesRawValue = "[]"
    @AppStorage(SharedStore.appThemeKey, store: SharedStore.defaults) private var appThemeRawValue = AppTheme.system.rawValue
    @AppStorage(SharedStore.hapticsEnabledKey, store: SharedStore.defaults) private var hapticsEnabled = true
    @AppStorage(SharedStore.distanceUnitKey, store: SharedStore.defaults) private var distanceUnit = "miles"
    @AppStorage(SharedStore.autoRefreshIntervalKey, store: SharedStore.defaults) private var autoRefreshInterval = 30
    @AppStorage(SharedStore.liveActivityDismissDelayKey, store: SharedStore.defaults) private var liveActivityDismissDelay = 120
    @AppStorage(SharedStore.profileAvatarBase64Key, store: SharedStore.defaults) private var profileAvatarBase64 = ""

    // `@StateObject` is used when this view creates and owns a reference-type object.
    // SwiftUI keeps the same UserLocationStore alive while ContentView redraws.
    @StateObject private var locationStore = UserLocationStore()

    // `@State` is local, view-owned state. Updating it causes SwiftUI to redraw
    // the parts of the UI that read the value.
    @State private var selectedTab: AppTab = .transit

    // Live arrivals shown on the Home tab for the currently selected station.
    @State private var arrivals: [Arrival] = []
    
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

    private var selectedStationDisplayName: String {
        // Prefer the friendly station-pair name when possible.
        if let selectedStationPair {
            return selectedStationPair.name
        }

        // Manual stops may not resolve to a known station, so use the saved custom name or ID.
        return selectedStopName.isEmpty ? selectedStopID : selectedStopName
    }

    var body: some View {
        // ContentView coordinates app state; each tab owns its own layout in a separate file.
        // `selection` binds the selected tab to `selectedTab`, so code can change tabs too.
        TabView(selection: $selectedTab) {
            HomeTabView(
                // Home needs selected-station state plus the live arrivals and nearby preview.
                selectedArrivalStopIDs: selectedArrivalStopIDs,
                selectedStationPair: selectedStationPair,
                selectedStationDisplayName: selectedStationDisplayName,
                selectedStopID: selectedStopID,

                // `$selectedTransitMethodRawValue` passes a Binding, not just a value.
                // That lets Home update the selected method through its Picker.
                selectedTransitMethodRawValue: $selectedTransitMethodRawValue,
                selectedMethod: selectedMethod,
                arrivals: arrivals,
                activeAlerts: activeAlerts,
                groupedArrivalSections: groupedArrivalSections,
                isLoading: isLoading,
                errorMessage: errorMessage,
                isShowingStaleArrivals: isShowingStaleArrivals,
                lastUpdatedAt: lastUpdatedAt,
                nearbyLinePreview: nearbyLinePreview,
                nearbyLinePreviewMessage: nearbyLinePreviewMessage,
                quickStartStations: TransitStation.quickStartStationPairs(
                    isLocationAuthorized: locationStore.isAuthorized,
                    userLocation: locationStore.location
                ),
                isShowingNearestQuickStart: locationStore.isAuthorized && locationStore.location != nil,
                reloadKey: reloadKey,
                nearbyLineReloadKey: nearbyLineReloadKey,
                onLoadArrivals: { showLoading in
                    await loadArrivals(showLoading: showLoading)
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
                onSave: saveRoute,
                onDeleteRoute: deleteSavedRoute(id:),
                onRefresh: {
                    await loadSavedRouteEstimates(showLoading: true)
                }
            )
            .tabItem {
                Label("Saved Routes", systemImage: "bookmark")
            }
            .tag(AppTab.favorites)
        }
        .preferredColorScheme(
            ProAccessRules.effectiveAppTheme(appThemeRawValue, isPro: subscriptionManager.isPro).colorScheme
        )
        .onAppear {
            // `onAppear` runs when this root view first appears.
            // It is a good place to repair stored values and load persisted route data.
            ensureProductionTransitMethod()
            loadSavedRoutesFromStorage()
        }
        .onChange(of: selectedTransitMethodRawValue) {
            // Whenever the stored method changes, validate it again.
            ensureProductionTransitMethod()
        }
        .onChange(of: savedRoutesRawValue) {
            // Keep in-memory routes in sync when Cloud Firestore updates savedRoutesRawValue.
            let decoded = SavedRoute.decodeList(from: savedRoutesRawValue)
            if decoded != savedRoutes {
                savedRoutes = decoded
            }
        }
        .task(id: cloudPreferencesFingerprint) {
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled, let user = authManager.currentUser else { return }
            await profileSync.pushCurrentPreferences(for: user)
        }
        .task(id: savedRoutesReloadKey) {
            // `.task(id:)` reruns when the ID changes. Here, saved route edits restart live estimates.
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
            String(hapticsEnabled),
            String(autoRefreshInterval),
            String(liveActivityDismissDelay),
            savedRoutesRawValue,
            String(profileAvatarBase64.hashValue),
        ].joined(separator: "§")
    }

    private func refreshSavedRouteEstimatesWhileVisible() async {
        var shouldShowLoading = savedRouteEstimates.isEmpty
        while !Task.isCancelled {
            await loadSavedRouteEstimates(showLoading: shouldShowLoading)
            shouldShowLoading = false
            try? await Task.sleep(nanoseconds: savedRouteRefreshNanoseconds)
        }
    }

    /// Identifies the current home-arrivals request so SwiftUI reruns the task after station/method changes.
    private var reloadKey: String {
        "\(selectedArrivalStopIDs.joined(separator: ","))-\(selectedTransitMethodRawValue)"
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
            ArrivalSection(title: "To Lynnwood", arrivals: arrivals.filter { $0.routeDirection == .primary }),
            ArrivalSection(title: "To Federal Way / Downtown Redmond", arrivals: arrivals.filter { $0.routeDirection == .secondary }),
            ArrivalSection(title: "Other Link Trips", arrivals: arrivals.filter { $0.routeDirection == .unknown }),
        ]

        // Avoid empty section headers in the UI.
        return sections.filter { !$0.arrivals.isEmpty }
    }

    /// Buckets location/authorization changes into a stable key for nearby-station refreshes.
    private var nearbyLineReloadKey: String {
        // The key includes authorization state because permission changes affect whether
        // location-based previews can load at all.
        let authorizationKey = String(locationStore.authorizationStatus.rawValue)
        let refinementKey = locationStore.isRefiningLocation ? "refining" : "ready"
        let methodKey = selectedTransitMethodRawValue
        guard let location = locationStore.location else {
            return "nearby-\(authorizationKey)-\(refinementKey)-\(methodKey)-none"
        }

        // Rounding coordinates into integer buckets prevents tiny GPS changes from
        // causing too many reloads while still reacting to meaningful location changes.
        let latitudeKey = Int(location.coordinate.latitude * 1_000)
        let longitudeKey = Int(location.coordinate.longitude * 1_000)
        let accuracyKey = Int(location.horizontalAccuracy)
        return "nearby-\(authorizationKey)-\(refinementKey)-\(methodKey)-\(latitudeKey)-\(longitudeKey)-\(accuracyKey)"
    }

    /// Loads arrivals for the current home station and keeps stale data visible if refresh fails.
    @MainActor
    private func loadArrivals(showLoading: Bool = true) async {
        // `guard` exits early if there is no station selected.
        guard !selectedArrivalStopIDs.isEmpty else {
            arrivals = []
            activeAlerts = []
            errorMessage = nil
            isShowingStaleArrivals = false
            return
        }

        // If we don't have active arrivals in memory, attempt to load from local cache first
        if arrivals.isEmpty, let cached = loadFromCache() {
            arrivals = cached.arrivals
            activeAlerts = cached.alerts
            lastUpdatedAt = cached.timestamp
            isShowingStaleArrivals = true
        }

        let shouldShowLoading = showLoading || arrivals.isEmpty
        if shouldShowLoading {
            isLoading = true
        }
        // `defer` runs when the function exits, whether it succeeds or throws.
        // This guarantees the loading spinner turns off.
        defer {
            if shouldShowLoading {
                isLoading = false
            }
        }

        do {
            let stopIDs = selectedArrivalStopIDs
            let method = selectedMethod
            // Fetch each platform concurrently, then merge the arrivals and alerts.
            let (fetchedArrivals, fetchedAlerts) = try await withThrowingTaskGroup(of: (arrivals: [Arrival], alerts: [TransitAlert]).self) { group in
                for stopID in stopIDs {
                    group.addTask {
                        try await transitAPI.fetchArrivalsAndAlerts(stopID: stopID, method: method)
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

            arrivals = fetchedArrivals.sorted { $0.effectiveArrivalDate < $1.effectiveArrivalDate }

            // De-duplicate alerts by their ID
            var uniqueAlerts: [TransitAlert] = []
            var alertIds: Set<String> = []
            for alert in fetchedAlerts {
                if !alertIds.contains(alert.id) {
                    alertIds.insert(alert.id)
                    uniqueAlerts.append(alert)
                }
            }
            activeAlerts = uniqueAlerts

            // A successful refresh clears error/stale state and records when data changed.
            errorMessage = nil
            isShowingStaleArrivals = false
            lastUpdatedAt = .now
            saveToCache(arrivals: arrivals, alerts: activeAlerts)
            reloadTransitWidget()
        } catch {
            // If there is no prior data (neither in memory nor from cache), show the actual error.
            if arrivals.isEmpty {
                errorMessage = error.localizedDescription
                isShowingStaleArrivals = false
            } else {
                // If we already have arrivals (either in memory or from cache), keep showing them and explain that they may be old.
                errorMessage = "Couldn't refresh live arrivals. Showing the last successful update."
                isShowingStaleArrivals = true
            }
        }
    }

    /// Refreshes every saved route card by fetching the next useful train at each route origin.
    @MainActor
    private func loadSavedRouteEstimates(showLoading: Bool = true) async {
        guard !savedRoutes.isEmpty else {
            savedRouteEstimates = [:]
            savedRouteErrors = [:]
            return
        }

        let shouldShowLoading = showLoading || savedRouteEstimates.isEmpty
        if shouldShowLoading {
            isLoadingSavedRouteEstimates = true
        }
        defer {
            if shouldShowLoading {
                isLoadingSavedRouteEstimates = false
            }
        }

        let routes = ProAccessRules.partitionedRoutes(savedRoutes, isPro: subscriptionManager.isPro).active
        guard !routes.isEmpty else {
            savedRouteEstimates = [:]
            savedRouteErrors = [:]
            return
        }
        let transitAPI = transitAPI
        var nextEstimates: [String: SavedRouteEstimate] = [:]
        var nextErrors: [String: String] = [:]

        var validPlans: [(routeID: String, method: TransitMethod, plan: SavedRoutePlan)] = []
        for route in routes {
            if let plan = route.plan {
                validPlans.append((route.id, route.transitMethod, plan))
            } else {
                nextErrors[route.id] = "Choose two stations on the same line."
            }
        }

        await withTaskGroup(of: (String, SavedRoutePlan, Result<[Arrival], Error>).self) { group in
            for item in validPlans {
                let routeID = item.routeID
                let method = item.method
                let plan = item.plan
                let originStopID = plan.originStopID
                group.addTask {
                    do {
                        let arrivals = try await transitAPI.fetchArrivals(stopID: originStopID, method: method)
                        return (routeID, plan, .success(arrivals))
                    } catch {
                        return (routeID, plan, .failure(error))
                    }
                }
            }

            for await (routeID, plan, result) in group {
                switch result {
                case .success(let arrivals):
                    let matchingArrivals = arrivals.filter { $0.routeDirection == plan.direction }
                    let orderedArrivals = matchingArrivals.isEmpty ? arrivals : matchingArrivals
                    guard let arrival = orderedArrivals.first else {
                        nextErrors[routeID] = "No matching trains are posted in the next hour."
                        continue
                    }
                    nextEstimates[routeID] = plan.estimate(
                        using: arrival,
                        upcomingArrivals: Array(orderedArrivals.prefix(5))
                    )
                case .failure(let error):
                    nextErrors[routeID] = error.localizedDescription
                }
            }
        }

        guard !Task.isCancelled else { return }

        withAnimation(.smooth(duration: 0.30)) {
            savedRouteEstimates = nextEstimates
            savedRouteErrors = nextErrors
        }
    }

    private var isLocationAvailableForPreview: Bool {
        locationStore.isAuthorized && locationStore.location != nil
    }

    private var shouldKeepDemoPreview: Bool {
        selectedArrivalStopIDs.isEmpty && !isLocationAvailableForPreview
    }

    /// Finds the closest Link station and shows one northbound and one south/eastbound preview.
    @MainActor
    private func loadNearbyLinePreview() async {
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

        if locationStore.isRefiningLocation && location.horizontalAccuracy > UserLocationStore.targetHorizontalAccuracy {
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
            async let northboundArrivals = transitAPI.fetchArrivals(stopID: nearestStation.northboundStop.stopID, method: .allRail)
            async let southboundArrivals = transitAPI.fetchArrivals(stopID: nearestStation.southboundStop.stopID, method: .allRail)

            nearbyLinePreview = NearbyLinePreview(
                station: nearestStation,
                northboundArrivals: Array(try await northboundArrivals.prefix(summaryArrivalLimit)),
                southboundArrivals: Array(try await southboundArrivals.prefix(summaryArrivalLimit)),
                distanceMeters: nearestStation.distance(from: location),
                isDemoShowcase: false
            )
            nearbyLinePreviewMessage = nil
        } catch {
            nearbyLinePreview = nil
            nearbyLinePreviewMessage = error.localizedDescription
        }
    }

    /// Rotates through shuffled Link stations every 5 seconds on the landing page when location isn't available.
    @MainActor
    private func loadDemoShowcasePreview(advance: Bool) async {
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
        if let preview = await fetchOrCachedDemoPreview(for: currentStation),
           shouldKeepDemoPreview {
            withAnimation(.smooth(duration: 0.35)) {
                nearbyLinePreview = preview
            }
        }

        // Pre-warm the next station in the background so the next 5-second transition is instant.
        if demoStations.count > 1 {
            let nextStation = demoStations[(demoStationIndex + 1) % demoStations.count]
            Task { @MainActor in
                _ = await fetchOrCachedDemoPreview(for: nextStation)
            }
        }
    }

    @MainActor
    private func fetchOrCachedDemoPreview(for station: TransitStationPair) async -> NearbyLinePreview? {
        if let cached = demoPreviewCache[station.id],
           Date().timeIntervalSince(cached.fetchedAt) < demoPreviewCacheTTL {
            return cached.preview
        }

        do {
            async let northboundArrivals = transitAPI.fetchArrivals(stopID: station.northboundStop.stopID, method: .allRail)
            async let southboundArrivals = transitAPI.fetchArrivals(stopID: station.southboundStop.stopID, method: .allRail)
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

    /// Asks WidgetKit to redraw after the selected station changes.
    private func reloadTransitWidget() {
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadTimelines(ofKind: "TransitWidget")
        #endif
    }

    /// Repairs stored transit-method values that are no longer supported in the production UI.
    private func ensureProductionTransitMethod() {
        guard let method = TransitMethod(rawValue: selectedTransitMethodRawValue),
              TransitMethod.productionMethods.contains(method) else {
            selectedTransitMethodRawValue = TransitMethod.line1.rawValue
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
        selectedTransitMethodRawValue = method.rawValue
        AppAnalytics.logStationSelected(
            stationID: station.id,
            stationName: station.name,
            method: method,
            source: "home"
        )
        AppAnalytics.logWidgetConfigured(stationName: station.name, method: method)
        reloadTransitWidget()
    }

    /// Decodes saved-route JSON from AppStorage into editable route models.
    private func loadSavedRoutesFromStorage() {
        savedRoutes = SavedRoute.decodeList(from: savedRoutesRawValue)
    }

    /// Encodes the current saved routes back into AppStorage.
    private func persistSavedRoutes() {
        savedRoutesRawValue = SavedRoute.encodeList(savedRoutes)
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
        }

        persistSavedRoutes()
    }

    /// Removes a route by its stable ID.
    private func deleteSavedRoute(id: String) {
        HapticFeedback.playImpact(style: .light)
        savedRoutes.removeAll { $0.id == id }
        persistSavedRoutes()
    }

    // MARK: - Caching Helpers
    
    private func saveToCache(arrivals: [Arrival], alerts: [TransitAlert]) {
        let key = "cachedArrivals_\(reloadKey)"
        let cachedData = CachedArrivalsData(arrivals: arrivals, alerts: alerts, timestamp: .now)
        if let encoded = try? JSONEncoder().encode(cachedData) {
            SharedStore.defaults.set(encoded, forKey: key)
        }
    }

    private func loadFromCache() -> CachedArrivalsData? {
        let key = "cachedArrivals_\(reloadKey)"
        guard let data = SharedStore.defaults.data(forKey: key) else { return nil }
        guard let cached = try? JSONDecoder().decode(CachedArrivalsData.self, from: data) else { return nil }
        
        // Filter out expired arrivals
        let now = Date()
        let futureArrivals = cached.arrivals.filter { $0.effectiveArrivalDate >= now }
        
        return CachedArrivalsData(
            arrivals: futureArrivals,
            alerts: cached.alerts,
            timestamp: cached.timestamp
        )
    }
}

private struct CachedArrivalsData: Codable {
    let arrivals: [Arrival]
    let alerts: [TransitAlert]
    let timestamp: Date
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

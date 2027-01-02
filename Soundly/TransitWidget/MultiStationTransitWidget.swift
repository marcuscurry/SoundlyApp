import AppIntents
import SwiftUI
import WidgetKit

struct MultiStationTransitWidget: Widget {
    let kind: String = TabbedMeridianWidgetConfig.widgetKind

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: TabbedMeridianConfigurationIntent.self,
            provider: TabbedMeridianTimelineProvider()
        ) { entry in
            TabbedMeridianWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("Multi-Station")
        .description("Switch between up to 3 Link stations live on your Home Screen.")
        .supportedFamilies([.systemMedium])
        .contentMarginsDisabled()
    }
}

struct TabbedMeridianWidgetEntry: TimelineEntry {
    let date: Date
    let fetchedAt: Date
    let state: WidgetState
    let tabs: [TransitStationPair]
    let activeStation: TransitStationPair
    let configurationSignature: String
    let arrivals: [Arrival]
    let selectedMethod: TransitMethod
    let trainStyle: WidgetTrainStyle
    let message: String?

    static var placeholder: TabbedMeridianWidgetEntry {
        let defaultTabs = [
            TransitStation.stationPair(id: "Westlake Station"),
            TransitStation.stationPair(id: "Capitol Hill Station"),
            TransitStation.stationPair(id: "Bellevue Downtown"),
        ].compactMap { $0 }
        let active = defaultTabs.first ?? TransitStation.allStationPairs[0]
        return TabbedMeridianWidgetEntry(
            date: .now,
            fetchedAt: .now,
            state: .loaded,
            tabs: defaultTabs,
            activeStation: active,
            configurationSignature: TabbedMeridianWidgetConfig.configurationSignature(for: defaultTabs),
            arrivals: TransitWidgetEntry.placeholder.arrivals,
            selectedMethod: TabbedMeridianWidgetConfig.effectiveMethod(for: active),
            trainStyle: .defaultStyle,
            message: nil
        )
    }
}

struct TabbedMeridianTimelineProvider: AppIntentTimelineProvider {
    private let api = makeWidgetTransitAPI()

    func placeholder(in context: Context) -> TabbedMeridianWidgetEntry {
        .placeholder
    }

    func snapshot(
        for configuration: TabbedMeridianConfigurationIntent,
        in context: Context
    ) async -> TabbedMeridianWidgetEntry {
        let defaults = SharedStore.defaults
        let trainStyle = SharedStore.effectiveWidgetTrainStyle(in: defaults)
        let tabs = Array(
            TabbedMeridianWidgetConfig.resolveTabs(
                configuredIDs: configuration.configuredStationIDs,
                in: defaults
            )
            .prefix(TabbedMeridianWidgetConfig.maxTabs)
        )
        let activeStation = TabbedMeridianWidgetConfig.activeStation(for: tabs, in: defaults)
            ?? tabs.first
            ?? TransitStation.allStationPairs[0]
        let signature = TabbedMeridianWidgetConfig.configurationSignature(for: tabs)
        let method = TabbedMeridianWidgetConfig.effectiveMethod(for: activeStation)

        if context.isPreview {
            return TabbedMeridianWidgetEntry(
                date: .now,
                fetchedAt: .now,
                state: .loaded,
                tabs: tabs,
                activeStation: activeStation,
                configurationSignature: signature,
                arrivals: Self.previewArrivals(for: activeStation),
                selectedMethod: method,
                trainStyle: trainStyle,
                message: nil
            )
        }

        guard ProAccessRules.isProEnabled(in: defaults) else {
            return TabbedMeridianWidgetEntry(
                date: .now,
                fetchedAt: .now,
                state: .lockedPro,
                tabs: tabs,
                activeStation: activeStation,
                configurationSignature: signature,
                arrivals: [],
                selectedMethod: method,
                trainStyle: trainStyle,
                message: "Tap to unlock up to 3 interactive Link station tabs."
            )
        }

        let stopIDs = Self.stopIDs(for: activeStation)
        if let cached = SharedStore.loadStationArrivalsCache(
            forStopIDs: stopIDs,
            maxAge: widgetStaleCacheFallbackMaxAge,
            in: defaults
        ) {
            let entry = Self.makeEntryForSlice(
                tabs: tabs,
                activeStation: activeStation,
                signature: signature,
                rawArrivals: cached.arrivals,
                sliceDate: .now,
                fetchedAt: cached.timestamp,
                method: method,
                trainStyle: trainStyle
            )
            if !entry.arrivals.isEmpty || entry.state == .closed {
                return entry
            }
        }

        return TabbedMeridianWidgetEntry(
            date: .now,
            fetchedAt: .now,
            state: .loaded,
            tabs: tabs,
            activeStation: activeStation,
            configurationSignature: signature,
            arrivals: Self.previewArrivals(for: activeStation),
            selectedMethod: method,
            trainStyle: trainStyle,
            message: nil
        )
    }

    func timeline(
        for configuration: TabbedMeridianConfigurationIntent,
        in context: Context
    ) async -> Timeline<TabbedMeridianWidgetEntry> {
        let defaults = SharedStore.defaults
        let trainStyle = SharedStore.effectiveWidgetTrainStyle(in: defaults)
        let tabs = Array(
            TabbedMeridianWidgetConfig.resolveTabs(
                configuredIDs: configuration.configuredStationIDs,
                in: defaults
            )
            .prefix(TabbedMeridianWidgetConfig.maxTabs)
        )
        let activeStation = TabbedMeridianWidgetConfig.activeStation(for: tabs, in: defaults)
            ?? tabs.first
            ?? TransitStation.allStationPairs[0]
        let signature = TabbedMeridianWidgetConfig.configurationSignature(for: tabs)
        let activeMethod = TabbedMeridianWidgetConfig.effectiveMethod(for: activeStation)

        guard ProAccessRules.isProEnabled(in: defaults) else {
            let lockedEntry = TabbedMeridianWidgetEntry(
                date: .now,
                fetchedAt: .now,
                state: .lockedPro,
                tabs: tabs,
                activeStation: activeStation,
                configurationSignature: signature,
                arrivals: [],
                selectedMethod: activeMethod,
                trainStyle: trainStyle,
                message: "Tap to unlock up to 3 interactive Link station tabs."
            )
            return Self.timeline(from: lockedEntry, refreshInterval: widgetLockedProRefreshInterval)
        }

        let now = Date.now
        let isInteractiveTabSwitch = TabbedMeridianWidgetConfig.consumeInteractiveTabSwitch(
            for: signature,
            activeStationID: activeStation.id,
            now: now,
            in: defaults
        )

        // Single-pass JSON decode across all configured tabs up to the stale fallback horizon.
        let stopGroups = tabs.map(Self.stopIDs(for:))
        let allCachedByStopKey = SharedStore.loadStationArrivalsCaches(
            forStopIDGroups: stopGroups,
            maxAge: widgetStaleCacheFallbackMaxAge,
            now: now,
            in: defaults
        )

        var cachedByStationID: [String: SharedStationArrivalsCache] = [:]
        var staleStations: [TransitStationPair] = []

        for station in tabs {
            let stopKey = SharedStore.stationCacheStopKey(for: Self.stopIDs(for: station))
            if let cached = allCachedByStopKey[stopKey] {
                cachedByStationID[station.id] = cached
                if now.timeIntervalSince(cached.timestamp) > TabbedMeridianWidgetConfig.sharedFreshCacheTTL {
                    staleStations.append(station)
                }
            } else {
                staleStations.append(station)
            }
        }

        let fetchPlan = TabbedMeridianWidgetConfig.resolveTimelineFetchPlan(
            isInteractiveTabSwitch: isInteractiveTabSwitch,
            activeStationCache: cachedByStationID[activeStation.id],
            activeMethod: activeMethod,
            hasAnyStaleTab: !staleStations.isEmpty,
            normalRefreshInterval: widgetLoadedRefreshInterval,
            staleFallbackMaxAge: widgetStaleCacheFallbackMaxAge,
            now: now
        )

        // Fast path: swap tabs instantaneously (<5ms, zero network wait) whenever usable cache exists.
        if case .serveCachedImmediately(let nextReloadInterval) = fetchPlan,
           let activeSnapshot = cachedByStationID[activeStation.id] {
            let initialEntry = Self.makeEntryForSlice(
                tabs: tabs,
                activeStation: activeStation,
                signature: signature,
                rawArrivals: activeSnapshot.arrivals,
                sliceDate: now,
                fetchedAt: activeSnapshot.timestamp,
                method: activeMethod,
                trainStyle: trainStyle
            )
            let horizon = initialEntry.state == .closed
                ? widgetNeedsSelectionRefreshInterval
                : widgetLoadedRefreshInterval
            let reloadAfter = initialEntry.state == .closed
                ? max(nextReloadInterval, widgetNeedsSelectionRefreshInterval)
                : nextReloadInterval
            return Self.arrivalsTimeline(
                tabs: tabs,
                activeStation: activeStation,
                signature: signature,
                rawArrivals: activeSnapshot.arrivals,
                fetchedAt: activeSnapshot.timestamp,
                method: activeMethod,
                trainStyle: trainStyle,
                refreshInterval: horizon,
                reloadAfterInterval: reloadAfter
            )
        }

        // Interactive cold-cache miss fetches ONLY the tapped station (2 stops, shorter deadline)
        // so we never block on unselected tabs; normal refreshes pre-warm all stale tabs together.
        let stationsToFetch: [TransitStationPair]
        let networkDeadline: TimeInterval
        switch fetchPlan {
        case .fetchActiveStationOnly:
            stationsToFetch = [activeStation]
            networkDeadline = TabbedMeridianWidgetConfig.interactiveTabSwitchNetworkDeadline
        case .fetchStaleTabs, .serveCachedImmediately:
            stationsToFetch = staleStations
            networkDeadline = widgetNetworkDeadline
        }

        var activeFetchError: Error?
        var didRefreshSingleWidgetStationFromNetwork = false
        var freshCacheEntriesToSave: [(stopIDs: [String], arrivals: [Arrival], alerts: [TransitAlert], timestamp: Date)] = []

        if !stationsToFetch.isEmpty {
            let uniqueStopIDs = Array(Set(stationsToFetch.flatMap(Self.stopIDs(for:))))
            let stopResults = await fetchArrivalsByStop(
                stopIDs: uniqueStopIDs,
                deadline: networkDeadline
            )
            let fetchedTimestamp = Date.now

            for station in stationsToFetch {
                let stationStops = Self.stopIDs(for: station)
                var combined: [Arrival] = []
                var receivedAnySuccess = false
                var missingStopError: Error?

                for stopID in stationStops {
                    switch stopResults[stopID] {
                    case .success(let stopArrivals):
                        receivedAnySuccess = true
                        combined.append(contentsOf: stopArrivals)
                    case .failure(let error):
                        missingStopError = error
                    case .none:
                        break
                    }
                }

                if !receivedAnySuccess {
                    if station.id == activeStation.id {
                        activeFetchError = missingStopError ?? TransitAPI.TransitAPIError.serviceUnavailable
                    }
                } else {
                    let sorted = combined.sorted { $0.effectiveArrivalDate < $1.effectiveArrivalDate }
                    freshCacheEntriesToSave.append((
                        stopIDs: stationStops,
                        arrivals: sorted,
                        alerts: [],
                        timestamp: fetchedTimestamp
                    ))
                    cachedByStationID[station.id] = SharedStationArrivalsCache(
                        stopKey: SharedStore.stationCacheStopKey(for: stationStops),
                        arrivals: sorted,
                        alerts: [],
                        timestamp: fetchedTimestamp
                    )
                    if TabbedMeridianWidgetConfig.matchesSingleWidgetStation(station, in: defaults) {
                        didRefreshSingleWidgetStationFromNetwork = true
                    }
                }
            }
        }

        if !freshCacheEntriesToSave.isEmpty {
            SharedStore.saveStationArrivalsCaches(
                freshCacheEntriesToSave,
                preserveExistingAlerts: true,
                in: defaults
            )
        }

        if didRefreshSingleWidgetStationFromNetwork {
            SharedStore.notifyPeerWidgetIfEligible(
                kind: TabbedMeridianWidgetConfig.singleStationWidgetKind,
                in: defaults
            )
        }

        if let activeSnapshot = cachedByStationID[activeStation.id] {
            let initialEntry = Self.makeEntryForSlice(
                tabs: tabs,
                activeStation: activeStation,
                signature: signature,
                rawArrivals: activeSnapshot.arrivals,
                sliceDate: .now,
                fetchedAt: activeSnapshot.timestamp,
                method: activeMethod,
                trainStyle: trainStyle
            )
            let interval = initialEntry.state == .closed ? widgetNeedsSelectionRefreshInterval : widgetLoadedRefreshInterval
            let hasOtherUncachedTab = fetchPlan == .fetchActiveStationOnly
                && tabs.contains { $0.id != activeStation.id && cachedByStationID[$0.id] == nil }
            let reloadAfter: TimeInterval
            if activeFetchError != nil {
                reloadAfter = widgetErrorRefreshInterval
            } else if hasOtherUncachedTab {
                reloadAfter = 30
            } else {
                reloadAfter = interval
            }
            return Self.arrivalsTimeline(
                tabs: tabs,
                activeStation: activeStation,
                signature: signature,
                rawArrivals: activeSnapshot.arrivals,
                fetchedAt: activeSnapshot.timestamp,
                method: activeMethod,
                trainStyle: trainStyle,
                refreshInterval: interval,
                reloadAfterInterval: reloadAfter
            )
        }

        // Fallback to recent cache before showing an error state on transient network blips / slow cold starts.
        if let recentFallback = SharedStore.loadStationArrivalsCache(
            forStopIDs: Self.stopIDs(for: activeStation),
            maxAge: widgetStaleCacheFallbackMaxAge,
            in: defaults
        ) {
            return Self.arrivalsTimeline(
                tabs: tabs,
                activeStation: activeStation,
                signature: signature,
                rawArrivals: recentFallback.arrivals,
                fetchedAt: recentFallback.timestamp,
                method: activeMethod,
                trainStyle: trainStyle,
                refreshInterval: widgetErrorRefreshInterval
            )
        }

        let errorEntry = TabbedMeridianWidgetEntry(
            date: .now,
            fetchedAt: .now,
            state: .error,
            tabs: tabs,
            activeStation: activeStation,
            configurationSignature: signature,
            arrivals: [],
            selectedMethod: activeMethod,
            trainStyle: trainStyle,
            message: activeFetchError?.localizedDescription ?? "Live arrivals are temporarily unavailable."
        )
        return Self.timeline(from: errorEntry, refreshInterval: widgetErrorRefreshInterval)
    }

    // MARK: - Provider Helpers

    private static func stopIDs(for station: TransitStationPair) -> [String] {
        [station.northboundStop.stopID, station.southboundStop.stopID].filter { !$0.isEmpty }
    }

    private func fetchArrivalsByStop(
        stopIDs: [String],
        deadline: TimeInterval = widgetNetworkDeadline
    ) async -> [String: Result<[Arrival], Error>] {
        // Bounded by `deadline` so pre-warming up to 3 tabs (6 stops) or fast interactive cold misses
        // can never run the timeline past WidgetKit's responsiveness budget.
        await fetchWidgetArrivalsByStop(api: api, stopIDs: stopIDs, method: .allRail, deadline: deadline)
    }

    private static func makeEntryForSlice(
        tabs: [TransitStationPair],
        activeStation: TransitStationPair,
        signature: String,
        rawArrivals: [Arrival],
        sliceDate: Date,
        fetchedAt: Date,
        method: TransitMethod,
        trainStyle: WidgetTrainStyle
    ) -> TabbedMeridianWidgetEntry {
        let sliceArrivals = TabbedMeridianWidgetConfig.visibleArrivalsForSlice(
            from: rawArrivals,
            method: method,
            sliceDate: sliceDate,
            fetchedAt: fetchedAt,
            perDirectionLimit: visibleWidgetArrivalLimit
        )
        let showClosed = sliceArrivals.isEmpty && method.isCurrentlyClosedForNight(at: sliceDate)
        return TabbedMeridianWidgetEntry(
            date: sliceDate,
            fetchedAt: fetchedAt,
            state: showClosed ? .closed : (sliceArrivals.isEmpty ? .empty : .loaded),
            tabs: tabs,
            activeStation: activeStation,
            configurationSignature: signature,
            arrivals: sliceArrivals,
            selectedMethod: method,
            trainStyle: trainStyle,
            message: showClosed
                ? "Service closed for the night. Resumes at \(method.serviceResumeTimeText)."
                : (sliceArrivals.isEmpty ? "No matching trains in the next hour." : nil)
        )
    }

    private static func arrivalsTimeline(
        tabs: [TransitStationPair],
        activeStation: TransitStationPair,
        signature: String,
        rawArrivals: [Arrival],
        fetchedAt: Date,
        method: TransitMethod,
        trainStyle: WidgetTrainStyle,
        refreshInterval: TimeInterval,
        reloadAfterInterval: TimeInterval? = nil
    ) -> Timeline<TabbedMeridianWidgetEntry> {
        let startDate = Date.now
        let entriesHorizon = max(refreshInterval, reloadAfterInterval ?? refreshInterval)
        let sliceDates = TabbedMeridianWidgetConfig.alignedTimelineDates(
            from: startDate,
            refreshInterval: entriesHorizon
        )
        let entries = sliceDates.map { sliceDate in
            makeEntryForSlice(
                tabs: tabs,
                activeStation: activeStation,
                signature: signature,
                rawArrivals: rawArrivals,
                sliceDate: sliceDate,
                fetchedAt: fetchedAt,
                method: method,
                trainStyle: trainStyle
            )
        }
        let policyDelay = reloadAfterInterval ?? refreshInterval
        return Timeline(entries: entries, policy: .after(startDate.addingTimeInterval(policyDelay)))
    }

    private static func timeline(
        from entry: TabbedMeridianWidgetEntry,
        refreshInterval: TimeInterval
    ) -> Timeline<TabbedMeridianWidgetEntry> {
        let startDate = Date.now
        if entry.arrivals.isEmpty {
            let singleEntry = TabbedMeridianWidgetEntry(
                date: startDate,
                fetchedAt: entry.fetchedAt,
                state: entry.state,
                tabs: entry.tabs,
                activeStation: entry.activeStation,
                configurationSignature: entry.configurationSignature,
                arrivals: [],
                selectedMethod: entry.selectedMethod,
                trainStyle: entry.trainStyle,
                message: entry.message
            )
            return Timeline(entries: [singleEntry], policy: .after(startDate.addingTimeInterval(refreshInterval)))
        }
        let sliceDates = TabbedMeridianWidgetConfig.alignedTimelineDates(
            from: startDate,
            refreshInterval: refreshInterval
        )
        let entries = sliceDates.map { sliceDate in
            TabbedMeridianWidgetEntry(
                date: sliceDate,
                fetchedAt: entry.fetchedAt,
                state: entry.state,
                tabs: entry.tabs,
                activeStation: entry.activeStation,
                configurationSignature: entry.configurationSignature,
                arrivals: entry.arrivals,
                selectedMethod: entry.selectedMethod,
                trainStyle: entry.trainStyle,
                message: entry.message
            )
        }
        return Timeline(entries: entries, policy: .after(startDate.addingTimeInterval(refreshInterval)))
    }

    private static func previewArrivals(for station: TransitStationPair) -> [Arrival] {
        let now = Date()
        if station.isOnLine2 && !station.isOnLine1 {
            return [
                Arrival(
                    routeShortName: "2 Line",
                    tripHeadsign: "Lynnwood City Center",
                    scheduledArrivalTimeMs: Int64(now.addingTimeInterval(3 * 60).timeIntervalSince1970 * 1_000),
                    predictedArrivalTimeMs: Int64(now.addingTimeInterval(3 * 60).timeIntervalSince1970 * 1_000),
                    status: "On time"
                ),
                Arrival(
                    routeShortName: "2 Line",
                    tripHeadsign: "Downtown Redmond",
                    scheduledArrivalTimeMs: Int64(now.timeIntervalSince1970 * 1_000),
                    predictedArrivalTimeMs: Int64(now.timeIntervalSince1970 * 1_000),
                    status: "On time"
                ),
                Arrival(
                    routeShortName: "2 Line",
                    tripHeadsign: "Lynnwood City Center",
                    scheduledArrivalTimeMs: Int64(now.addingTimeInterval(13 * 60).timeIntervalSince1970 * 1_000),
                    predictedArrivalTimeMs: nil,
                    status: "Scheduled"
                ),
                Arrival(
                    routeShortName: "2 Line",
                    tripHeadsign: "Downtown Redmond",
                    scheduledArrivalTimeMs: Int64(now.addingTimeInterval(10 * 60).timeIntervalSince1970 * 1_000),
                    predictedArrivalTimeMs: nil,
                    status: "Scheduled"
                ),
            ]
        } else if station.isOnLine1 && !station.isOnLine2 {
            return [
                Arrival(
                    routeShortName: "1 Line",
                    tripHeadsign: "Lynnwood City Center",
                    scheduledArrivalTimeMs: Int64(now.addingTimeInterval(2 * 60).timeIntervalSince1970 * 1_000),
                    predictedArrivalTimeMs: Int64(now.addingTimeInterval(2 * 60).timeIntervalSince1970 * 1_000),
                    status: "On time"
                ),
                Arrival(
                    routeShortName: "1 Line",
                    tripHeadsign: "Federal Way Downtown",
                    scheduledArrivalTimeMs: Int64(now.addingTimeInterval(5 * 60).timeIntervalSince1970 * 1_000),
                    predictedArrivalTimeMs: Int64(now.addingTimeInterval(5 * 60).timeIntervalSince1970 * 1_000),
                    status: "On time"
                ),
                Arrival(
                    routeShortName: "1 Line",
                    tripHeadsign: "Lynnwood City Center",
                    scheduledArrivalTimeMs: Int64(now.addingTimeInterval(10 * 60).timeIntervalSince1970 * 1_000),
                    predictedArrivalTimeMs: nil,
                    status: "Scheduled"
                ),
                Arrival(
                    routeShortName: "1 Line",
                    tripHeadsign: "Federal Way Downtown",
                    scheduledArrivalTimeMs: Int64(now.addingTimeInterval(14 * 60).timeIntervalSince1970 * 1_000),
                    predictedArrivalTimeMs: nil,
                    status: "Scheduled"
                ),
            ]
        }
        return TransitWidgetEntry.placeholder.arrivals
    }
}

// MARK: - Medium Multi-Station Tabbed Meridian View

struct TabbedMeridianWidgetEntryView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetRenderingMode) private var widgetRenderingMode

    let entry: TabbedMeridianWidgetEntry

    private var isAccented: Bool {
        widgetRenderingMode == .accented
    }

    private var clampedTabs: [TransitStationPair] {
        Array(entry.tabs.prefix(TabbedMeridianWidgetConfig.maxTabs))
    }

    private var isNightSurface: Bool {
        entry.state == .closed
    }

    var body: some View {
        Group {
            switch entry.state {
            case .lockedPro:
                lockedProLayout
            case .loaded:
                loadedTabbedMeridianLayout
            case .closed:
                closedTabbedMeridianLayout
            case .empty, .error, .needsSelection:
                statusTabbedMeridianLayout
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .widgetURL(
            entry.state == .lockedPro
                ? ProDeepLink.paywallURL
                : ProDeepLink.stationURL(stationID: entry.activeStation.id)
        )
        .containerBackground(for: .widget) {
            if isNightSurface {
                WidgetNightSkyBackground()
            } else {
                LinearGradient(
                    colors: [
                        Color(.secondarySystemBackground),
                        Color.soundlyRailTeal.opacity(colorScheme == .dark ? 0.20 : 0.14),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        }
    }

    // MARK: - Top Interactive 1...3 Tab Header

    @ViewBuilder
    private var topHeaderBar: some View {
        if clampedTabs.count <= 1 {
            HStack(alignment: .center, spacing: 8) {
                Text(entry.activeStation.name)
                    .font(.system(size: 15, weight: .heavy))
                    .foregroundStyle(isNightSurface ? .white : .primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                Spacer(minLength: 6)

                Text("Updated \(updatedShortTimeText)")
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(isNightSurface ? Color.white.opacity(0.65) : .secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        (isNightSurface ? Color.white.opacity(0.12) : Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.06)),
                        in: Capsule()
                    )
            }
            .frame(height: 24)
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 2)
        } else {
            // Generous 40pt full-width top touch zone (zero dead top/inter-tab gaps) around a crisp 28pt visual track
            // so thumb taps switch tabs reliably instead of hitting the outer `.widgetURL` deep-link area.
            ZStack {
                Capsule()
                    .fill(tabTrackBackground)
                    .overlay(
                        Capsule()
                            .strokeBorder(tabTrackStroke, lineWidth: 0.75)
                    )
                    .frame(height: 28)
                    .padding(.horizontal, 12)
                    .padding(.top, 7)
                    .padding(.bottom, 5)

                HStack(spacing: 0) {
                    ForEach(clampedTabs) { station in
                        let isActive = station.id == entry.activeStation.id
                        let tabTitle = TabbedMeridianWidgetConfig.tabTitle(
                            for: station.name,
                            tabCount: clampedTabs.count
                        )
                        Button(
                            intent: SelectTabbedMeridianStationIntent(
                                stationID: station.id,
                                configurationSignature: entry.configurationSignature
                            )
                        ) {
                            tabPillLabel(title: tabTitle, isActive: isActive)
                                .frame(maxWidth: .infinity)
                                .frame(height: 24)
                                .padding(.top, 9)
                                .padding(.bottom, 7)
                                .padding(.horizontal, 2)
                                .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 40)
            }
            .frame(height: 40)
        }
    }

    @ViewBuilder
    private func tabPillLabel(title: String, isActive: Bool) -> some View {
        if isAccented && isActive {
            // Knock-out active station pill for Clear / Tinted Liquid Glass mode
            ZStack {
                Capsule()
                    .fill(Color.primary)

                Text(title)
                    .font(.system(size: 11.5, weight: .heavy, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.76)
                    .allowsTightening(true)
                    .padding(.horizontal, 7)
                    .blendMode(.destinationOut)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .compositingGroup()
            .widgetAccentable()
        } else {
            Text(title)
                .font(.system(size: 11.5, weight: isActive ? .heavy : .semibold, design: .rounded))
                .foregroundStyle(tabForeground(isActive: isActive))
                .lineLimit(1)
                .minimumScaleFactor(0.76)
                .allowsTightening(true)
                .padding(.horizontal, 7)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(tabBackground(isActive: isActive), in: Capsule())
        }
    }

    // MARK: - Loaded Layout (.systemMedium)

    private var loadedTabbedMeridianLayout: some View {
        VStack(spacing: 0) {
            topHeaderBar

            Spacer(minLength: 1)

            HStack(alignment: .center, spacing: 8) {
                MediumMeridianDirectionDeck(
                    badgeTitle: "↑ NORTHBOUND",
                    arrivals: primaryDirectionArrivals,
                    fallbackDestination: "Toward Lynnwood · next hr",
                    entryDate: entry.date,
                    alignment: .leading,
                    isCompactMedium: true,
                    fetchedAt: entry.fetchedAt,
                    showLineUnderTags: showsBothLinesInLegend
                )

                StationAccurateMeridianView(
                    platformLayout: effectivePlatformLayout,
                    trainStyle: entry.trainStyle,
                    northboundArrivals: primaryDirectionArrivals,
                    southboundArrivals: secondaryDirectionArrivals,
                    entryDate: entry.date,
                    isSmall: false,
                    styleMode: .live,
                    isCompactMedium: true,
                    fetchedAt: entry.fetchedAt,
                    differentiateLinesInAccented: showsBothLinesInLegend
                )
                .frame(width: 42, height: 84)

                MediumMeridianDirectionDeck(
                    badgeTitle: mediumSecondaryBadgeTitle,
                    arrivals: secondaryDirectionArrivals,
                    fallbackDestination: "\(entry.selectedMethod.secondaryDirectionTitle) · next hr",
                    entryDate: entry.date,
                    alignment: .trailing,
                    isCompactMedium: true,
                    fetchedAt: entry.fetchedAt,
                    showLineUnderTags: showsBothLinesInLegend
                )
            }
            .padding(.horizontal, 14)
            .invalidatableContent()

            Spacer(minLength: 3)

            footerLegendBar
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
                .invalidatableContent()
        }
    }

    // MARK: - Bottom Line + Platform Topology + Freshness Footer

    private var footerLegendBar: some View {
        HStack(spacing: 6) {
            lineLegendLeadingView

            Spacer(minLength: 6)

            platformTopologyBadge

            if clampedTabs.count >= 2 {
                Spacer(minLength: 6)

                Text("Updated \(updatedShortTimeText)")
                    .font(.system(size: 9.5, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .frame(height: 14)
    }

    @ViewBuilder
    private var lineLegendLeadingView: some View {
        if showsBothLinesInLegend {
            HStack(spacing: 3.5) {
                lineNumberDot("1", color: TransitMethod.line1.lineColor)
                lineNumberDot("2", color: TransitMethod.line2.lineColor)
                Text("1 & 2 Line")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        } else if effectiveSingleLine == .line2 {
            WidgetLineLegendItem(number: "2", label: "2 Line", color: TransitMethod.line2.lineColor)
        } else {
            WidgetLineLegendItem(number: "1", label: "1 Line", color: TransitMethod.line1.lineColor)
        }
    }

    private func lineNumberDot(_ number: String, color: Color) -> some View {
        WidgetLineBadgeDot(number: number, color: color, diameter: 13)
    }

    private var platformTopologyBadge: some View {
        HStack(spacing: 4) {
            PlatformLayoutGlyphView(layout: effectivePlatformLayout, color: Color.soundlyRailTeal)
                .frame(width: 16, height: 12)
            Text(effectivePlatformLayout.displayTitle)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(Color.soundlyRailTeal)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
        }
        .widgetAccentable()
    }

    // MARK: - Overnight Closed Layout (Preserves Interactive Tabs!)

    private var closedTabbedMeridianLayout: some View {
        VStack(spacing: 0) {
            topHeaderBar

            Spacer(minLength: 2)

            HStack(spacing: 12) {
                StationAccurateMeridianView(
                    platformLayout: effectivePlatformLayout,
                    trainStyle: entry.trainStyle,
                    northboundArrivals: [],
                    southboundArrivals: [],
                    entryDate: entry.date,
                    isSmall: false,
                    styleMode: .nightClosed,
                    isCompactMedium: true
                )
                .frame(width: 36, height: 82)

                HStack(spacing: 10) {
                    Image(systemName: "moon.stars.fill")
                        .font(.system(size: 24))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [.purple, .indigo],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .shadow(color: .purple.opacity(0.8), radius: 5, x: 0, y: 0)

                    VStack(alignment: .leading, spacing: 3.5) {
                        Text("Closed for the Night")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)

                        Text("Resumes at \(entry.selectedMethod.serviceResumeTimeText)")
                            .font(.system(size: 9.5, weight: .bold, design: .rounded))
                            .foregroundStyle(Color(red: 0.85, green: 0.72, blue: 1.0))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.purple.opacity(0.22), in: Capsule())
                            .overlay(
                                Capsule()
                                    .strokeBorder(Color.purple.opacity(0.38), lineWidth: 1)
                            )
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 14)
            .invalidatableContent()

            Spacer(minLength: 3)

            HStack {
                Text(entry.activeStation.name)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.62))
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text("Updated \(updatedShortTimeText)")
                    .font(.system(size: 9.5, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.48))
                    .lineLimit(1)
            }
            .frame(height: 13)
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
            .invalidatableContent()
        }
    }

    // MARK: - Empty / Error Layout (Preserves Interactive Tabs!)

    private var statusTabbedMeridianLayout: some View {
        VStack(spacing: 0) {
            topHeaderBar

            Spacer(minLength: 2)

            HStack(spacing: 12) {
                StationAccurateMeridianView(
                    platformLayout: effectivePlatformLayout,
                    trainStyle: entry.trainStyle,
                    northboundArrivals: [],
                    southboundArrivals: [],
                    entryDate: entry.date,
                    isSmall: false,
                    styleMode: .mutedPreview,
                    isCompactMedium: true
                )
                .frame(width: 36, height: 82)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .top, spacing: 7) {
                        Image(systemName: entry.state == .error ? "exclamationmark.triangle.fill" : "tram.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(entry.state == .error ? .orange : Color.soundlyRailTeal)
                            .padding(.top, 1)

                        Text(entry.message ?? "No trains available.")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .minimumScaleFactor(0.82)
                    }

                    Text("Hold widget → Edit Widget to configure stations.")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 14)
            .invalidatableContent()

            Spacer(minLength: 3)

            HStack {
                platformTopologyBadge
                Spacer(minLength: 6)
                Text("Updated \(updatedShortTimeText)")
                    .font(.system(size: 9.5, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(height: 13)
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
            .invalidatableContent()
        }
    }

    // MARK: - Locked Soundly Pro Upsell Layout

    private var lockedProLayout: some View {
        let previewLabels = ["Westlake", "Capitol Hill", "Bellevue"]
        let demoNorth = [
            Arrival(
                routeShortName: "1 Line",
                tripHeadsign: "Lynnwood City Center",
                scheduledArrivalTimeMs: Int64(entry.date.addingTimeInterval(2 * 60).timeIntervalSince1970 * 1_000),
                predictedArrivalTimeMs: Int64(entry.date.addingTimeInterval(2 * 60).timeIntervalSince1970 * 1_000),
                status: "On time"
            ),
            Arrival(
                routeShortName: "2 Line",
                tripHeadsign: "Lynnwood City Center",
                scheduledArrivalTimeMs: Int64(entry.date.addingTimeInterval(9 * 60).timeIntervalSince1970 * 1_000),
                predictedArrivalTimeMs: nil,
                status: "Scheduled"
            ),
        ]
        let demoSouth = [
            Arrival(
                routeShortName: "2 Line",
                tripHeadsign: "Downtown Redmond",
                scheduledArrivalTimeMs: Int64(entry.date.timeIntervalSince1970 * 1_000),
                predictedArrivalTimeMs: Int64(entry.date.timeIntervalSince1970 * 1_000),
                status: "On time"
            ),
            Arrival(
                routeShortName: "1 Line",
                tripHeadsign: "Federal Way Downtown",
                scheduledArrivalTimeMs: Int64(entry.date.addingTimeInterval(11 * 60).timeIntervalSince1970 * 1_000),
                predictedArrivalTimeMs: nil,
                status: "Scheduled"
            ),
        ]

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 9, weight: .bold))
                        Text("SOUNDLY PRO")
                            .font(.system(size: 9.5, weight: .heavy, design: .rounded))
                    }
                    .foregroundStyle(Color.soundlyRailTeal)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Color.soundlyRailTeal.opacity(0.15), in: Capsule())
                    .widgetAccentable()

                    HStack(spacing: 3) {
                        ForEach(Array(previewLabels.enumerated()), id: \.offset) { idx, label in
                            Text(label)
                                .font(.system(size: 8.5, weight: idx == 0 ? .bold : .semibold, design: .rounded))
                                .foregroundStyle(idx == 0 ? Color.soundlyRailTeal : .secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(
                                    idx == 0
                                        ? Color.soundlyRailTeal.opacity(0.16)
                                        : Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05),
                                    in: Capsule()
                                )
                        }
                    }
                    .lineLimit(1)
                }

                Spacer(minLength: 4)

                Text("Unlock Multi-Station Widget")
                    .font(.system(size: 15.5, weight: .heavy))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)

                Text("Switch between up to 3 pinned Link stations live on your Home Screen.")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                    .padding(.top, 2)

                Spacer(minLength: 4)

                HStack(spacing: 4) {
                    Text("Tap to upgrade")
                    Image(systemName: "arrow.up.right")
                }
                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                .foregroundStyle(Color.soundlyRailTeal)
                .lineLimit(1)
                .widgetAccentable()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.vertical, 11)
            .padding(.leading, 15)

            StationAccurateMeridianView(
                platformLayout: .sidePlatforms,
                trainStyle: entry.trainStyle,
                northboundArrivals: demoNorth,
                southboundArrivals: demoSouth,
                entryDate: entry.date,
                isSmall: false,
                styleMode: .mutedPreview,
                isCompactMedium: true
            )
            .frame(width: 38)
            .padding(.trailing, 12)
            .padding(.vertical, 11)
        }
    }

    // MARK: - Tab Styling & Derived Helpers

    private func tabForeground(isActive: Bool) -> Color {
        if isActive {
            return .white
        }
        if isNightSurface {
            return .white.opacity(0.72)
        }
        return .primary.opacity(colorScheme == .dark ? 0.78 : 0.72)
    }

    private func tabBackground(isActive: Bool) -> Color {
        if isActive {
            return isNightSurface ? Color.purple.opacity(0.75) : Color.soundlyRailTeal
        }
        if isNightSurface {
            return Color.white.opacity(0.06)
        }
        return Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.04)
    }

    private var tabTrackBackground: Color {
        if isAccented {
            return Color.primary.opacity(0.12)
        }
        if isNightSurface {
            return Color.white.opacity(0.08)
        }
        return Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055)
    }

    private var tabTrackStroke: Color {
        if isAccented {
            return Color.primary.opacity(0.24)
        }
        if isNightSurface {
            return Color.purple.opacity(0.32)
        }
        return Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.08)
    }

    private var effectivePlatformLayout: StationPlatformLayout {
        entry.activeStation.platformLayout
    }

    private var primaryDirectionArrivals: [Arrival] {
        entry.arrivals.filter { $0.routeDirection == .primary }
    }

    private var secondaryDirectionArrivals: [Arrival] {
        let secondary = entry.arrivals.filter { $0.routeDirection == .secondary }
        if !secondary.isEmpty || !primaryDirectionArrivals.isEmpty {
            return secondary
        }
        return entry.arrivals.filter { $0.routeDirection == .unknown }
    }

    private var updatedShortTimeText: String {
        entry.fetchedAt.formatted(date: .omitted, time: .shortened)
    }

    private var showsBothLinesInLegend: Bool {
        entry.activeStation.isOnLine1 && entry.activeStation.isOnLine2
    }

    private var effectiveSingleLine: TransitMethod {
        if entry.activeStation.isOnLine2 && !entry.activeStation.isOnLine1 {
            return .line2
        }
        return .line1
    }

    private var mediumSecondaryBadgeTitle: String {
        if entry.activeStation.isOnLine2 && !entry.activeStation.isOnLine1 {
            return "EASTBOUND ↓"
        }
        if !showsBothLinesInLegend && effectiveSingleLine == .line1 {
            return "SOUTHBOUND ↓"
        }
        return "SOUTH / EAST ↓"
    }
}

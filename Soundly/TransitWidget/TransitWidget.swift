//
//  TransitWidget.swift
//  TransitWidget
//
//  Created by Marcus Curry on 3/18/26.
//

import WidgetKit
import SwiftUI
import ActivityKit

let visibleWidgetArrivalLimit = 3
let widgetLoadedRefreshInterval: TimeInterval = 5 * 60
let widgetErrorRefreshInterval: TimeInterval = 2 * 60
let widgetNeedsSelectionRefreshInterval: TimeInterval = 15 * 60
let widgetLockedProRefreshInterval: TimeInterval = 60 * 60
/// Hard ceiling on network work inside a single timeline request. WidgetKit terminates extensions that take too
/// long, leaving the widget blank (redacted placeholder) until the next reload, which in practice was "until the
/// app is opened" because the app calls `reloadAllTransitWidgets()` on launch.
let widgetNetworkDeadline: TimeInterval = 9
/// When live fetches fail or time out, cached arrivals up to this age are shown (past trains are filtered out).
let widgetStaleCacheFallbackMaxAge: TimeInterval = 20 * 60

/// Widget-tuned URL session: short timeouts and no waiting for connectivity so a slow / cold-starting proxy
/// can never stall a timeline past WidgetKit's budget (the shared session defaults to a 60s request timeout).
let widgetURLSession: URLSession = {
    let config = URLSessionConfiguration.default
    config.timeoutIntervalForRequest = 6
    config.timeoutIntervalForResource = 8
    config.waitsForConnectivity = false
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    return URLSession(configuration: config)
}()

/// Transit client for widget timeline providers (short timeouts, at most 2 attempts per stop).
func makeWidgetTransitAPI() -> TransitAPI {
    TransitAPI(session: widgetURLSession, maxAttempts: 2)
}

/// Fetches arrivals for every stop concurrently and returns whatever finished before `deadline` seconds elapse.
/// Stops still in flight at the deadline are cancelled and simply absent from the result.
func fetchWidgetArrivalsByStop(
    api: TransitAPI,
    stopIDs: [String],
    method: TransitMethod,
    deadline: TimeInterval = widgetNetworkDeadline
) async -> [String: Result<[Arrival], Error>] {
    guard !stopIDs.isEmpty else { return [:] }
    return await withTaskGroup(of: (String, Result<[Arrival], Error>)?.self) { group in
        for stopID in stopIDs {
            group.addTask {
                do {
                    let arrivals = try await api.fetchArrivals(stopID: stopID, method: method)
                    return (stopID, .success(arrivals))
                } catch {
                    return (stopID, .failure(error))
                }
            }
        }
        // Deadline sentinel: returns `nil` once the budget elapses.
        group.addTask {
            try? await Task.sleep(nanoseconds: UInt64(deadline * 1_000_000_000))
            return nil
        }

        var output: [String: Result<[Arrival], Error>] = [:]
        for await item in group {
            guard let item else { break } // deadline reached
            output[item.0] = item.1
            if output.count == stopIDs.count { break }
        }
        group.cancelAll()
        return output
    }
}

@main
struct TransitWidgetBundle: WidgetBundle {
    var body: some Widget {
        TransitWidget()
        MultiStationTransitWidget()
        TransitLiveActivityWidget()
    }
}

struct TransitWidget: Widget {
    let kind: String = "TransitWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: Provider()) { entry in
            TransitWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("Transit")
        .description("Shows the next Link arrivals for your selected stop.")
        .supportedFamilies([.systemSmall, .systemMedium])
        .contentMarginsDisabled()
    }
}

struct Provider: TimelineProvider {
    private let api = makeWidgetTransitAPI()

    func placeholder(in context: Context) -> TransitWidgetEntry {
        TransitWidgetEntry.placeholder
    }

    func getSnapshot(in context: Context, completion: @escaping (TransitWidgetEntry) -> Void) {
        let style = SharedStore.effectiveWidgetTrainStyle()
        let snapshot = TransitWidgetEntry(
            date: TransitWidgetEntry.placeholder.date,
            fetchedAt: TransitWidgetEntry.placeholder.fetchedAt,
            state: TransitWidgetEntry.placeholder.state,
            stopName: TransitWidgetEntry.placeholder.stopName,
            arrivals: TransitWidgetEntry.placeholder.arrivals,
            selectedMethod: TransitWidgetEntry.placeholder.selectedMethod,
            trainStyle: style,
            message: TransitWidgetEntry.placeholder.message
        )
        completion(snapshot)
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<TransitWidgetEntry>) -> Void) {
        let defaults = SharedStore.defaults
        let stopID = defaults.string(forKey: SharedStore.selectedStopIDKey) ?? ""
        let stationID = defaults.string(forKey: SharedStore.selectedStationIDKey) ?? ""
        let northboundStopID = defaults.string(forKey: SharedStore.selectedNorthboundStopIDKey) ?? ""
        let southboundStopID = defaults.string(forKey: SharedStore.selectedSouthboundStopIDKey) ?? ""
        let stationPair = TransitStation.stationPair(id: stationID) ?? TransitStation.stationPair(containing: stopID)
        let stopName = stationPair?.name ?? defaults.string(forKey: SharedStore.selectedStopNameKey) ?? "Choose a stop"
        let storedMethod = TransitMethod(rawValue: defaults.string(forKey: SharedStore.selectedTransitMethodKey) ?? "") ?? .line1
        let method = TransitMethod.productionMethods.contains(storedMethod) ? storedMethod : .line1
        let trainStyle = SharedStore.effectiveWidgetTrainStyle(in: defaults)

        guard ProAccessRules.isProEnabled(in: defaults) else {
            let entry = TransitWidgetEntry(
                date: .now,
                fetchedAt: .now,
                state: .lockedPro,
                stopName: "Soundly Pro",
                arrivals: [],
                selectedMethod: method,
                trainStyle: trainStyle,
                message: "Tap to unlock live Home Screen Link arrivals."
            )
            completion(Provider.timeline(from: entry, refreshInterval: widgetLockedProRefreshInterval))
            return
        }

        let stopIDs = Provider.selectedArrivalStopIDs(
            stopID: stopID,
            northboundStopID: northboundStopID,
            southboundStopID: southboundStopID,
            stationPair: stationPair
        )

        guard !stopIDs.isEmpty else {
            let entry = TransitWidgetEntry(
                date: .now,
                fetchedAt: .now,
                state: .needsSelection,
                stopName: stopName,
                arrivals: [],
                selectedMethod: method,
                trainStyle: trainStyle,
                message: "Open Soundly and choose a location."
            )
            completion(Provider.timeline(from: entry, refreshInterval: widgetNeedsSelectionRefreshInterval))
            return
        }

        Task {
            do {
                let rawArrivals: [Arrival]
                let fetchedAt: Date
                if let sharedFresh = SharedStore.loadStationArrivalsCache(
                    forStopIDs: stopIDs,
                    maxAge: TabbedMeridianWidgetConfig.sharedFreshCacheTTL,
                    in: defaults
                ) {
                    // Reuse fresh (<75s) `.allRail` arrivals already fetched by the main app or Multi-Station widget.
                    rawArrivals = sharedFresh.arrivals
                    fetchedAt = sharedFresh.timestamp
                } else {
                    let fetched = try await fetchArrivals(stopIDs: stopIDs, method: .allRail)
                    let now = Date.now
                    rawArrivals = fetched
                    fetchedAt = now
                    SharedStore.saveStationArrivalsCache(
                        stopIDs: stopIDs,
                        arrivals: fetched,
                        preserveExistingAlerts: true,
                        timestamp: now,
                        in: defaults
                    )
                    SharedStore.notifyPeerWidgetIfEligible(
                        kind: TabbedMeridianWidgetConfig.widgetKind,
                        in: defaults
                    )
                }

                let initialVisible = TabbedMeridianWidgetConfig.visibleArrivalsForSlice(
                    from: rawArrivals,
                    method: method,
                    sliceDate: .now,
                    fetchedAt: fetchedAt,
                    perDirectionLimit: visibleWidgetArrivalLimit
                )
                let showClosed = initialVisible.isEmpty && method.isCurrentlyClosedForNight
                completion(
                    Provider.arrivalsTimeline(
                        rawArrivals: rawArrivals,
                        fetchedAt: fetchedAt,
                        stopName: stopName,
                        method: method,
                        trainStyle: trainStyle,
                        refreshInterval: showClosed ? widgetNeedsSelectionRefreshInterval : widgetLoadedRefreshInterval
                    )
                )
            } catch {
                if let staleCache = SharedStore.loadStationArrivalsCache(
                    forStopIDs: stopIDs,
                    maxAge: widgetStaleCacheFallbackMaxAge,
                    in: defaults
                ) {
                    let initialVisible = TabbedMeridianWidgetConfig.visibleArrivalsForSlice(
                        from: staleCache.arrivals,
                        method: method,
                        sliceDate: .now,
                        fetchedAt: staleCache.timestamp,
                        perDirectionLimit: visibleWidgetArrivalLimit
                    )
                    if !initialVisible.isEmpty {
                        completion(
                            Provider.arrivalsTimeline(
                                rawArrivals: staleCache.arrivals,
                                fetchedAt: staleCache.timestamp,
                                stopName: stopName,
                                method: method,
                                trainStyle: trainStyle,
                                refreshInterval: widgetErrorRefreshInterval
                            )
                        )
                        return
                    }
                }

                let entry = TransitWidgetEntry(
                    date: .now,
                    fetchedAt: .now,
                    state: .error,
                    stopName: stopName,
                    arrivals: [],
                    selectedMethod: method,
                    trainStyle: trainStyle,
                    message: error.localizedDescription
                )
                completion(Provider.timeline(from: entry, refreshInterval: widgetErrorRefreshInterval))
            }
        }
    }

    private static func arrivalsTimeline(
        rawArrivals: [Arrival],
        fetchedAt: Date,
        stopName: String,
        method: TransitMethod,
        trainStyle: WidgetTrainStyle,
        refreshInterval: TimeInterval
    ) -> Timeline<TransitWidgetEntry> {
        let startDate = Date.now
        let sliceDates = TabbedMeridianWidgetConfig.alignedTimelineDates(
            from: startDate,
            refreshInterval: refreshInterval
        )
        let entries = sliceDates.map { sliceDate in
            let sliceArrivals = TabbedMeridianWidgetConfig.visibleArrivalsForSlice(
                from: rawArrivals,
                method: method,
                sliceDate: sliceDate,
                fetchedAt: fetchedAt,
                perDirectionLimit: visibleWidgetArrivalLimit
            )
            let showClosed = sliceArrivals.isEmpty && method.isCurrentlyClosedForNight(at: sliceDate)
            return TransitWidgetEntry(
                date: sliceDate,
                fetchedAt: fetchedAt,
                state: showClosed ? .closed : (sliceArrivals.isEmpty ? .empty : .loaded),
                stopName: stopName,
                arrivals: sliceArrivals,
                selectedMethod: method,
                trainStyle: trainStyle,
                message: showClosed
                    ? "Service closed for the night. Resumes at \(method.serviceResumeTimeText)."
                    : (sliceArrivals.isEmpty ? "No matching trains in the next hour." : nil)
            )
        }

        return Timeline(entries: entries, policy: .after(startDate.addingTimeInterval(refreshInterval)))
    }

    private static func timeline(from entry: TransitWidgetEntry, refreshInterval: TimeInterval) -> Timeline<TransitWidgetEntry> {
        let startDate = Date.now
        if entry.arrivals.isEmpty {
            let singleEntry = TransitWidgetEntry(
                date: startDate,
                fetchedAt: entry.fetchedAt,
                state: entry.state,
                stopName: entry.stopName,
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
            TransitWidgetEntry(
                date: sliceDate,
                fetchedAt: entry.fetchedAt,
                state: entry.state,
                stopName: entry.stopName,
                arrivals: entry.arrivals,
                selectedMethod: entry.selectedMethod,
                trainStyle: entry.trainStyle,
                message: entry.message
            )
        }

        return Timeline(entries: entries, policy: .after(startDate.addingTimeInterval(refreshInterval)))
    }

    private static func selectedArrivalStopIDs(
        stopID: String,
        northboundStopID: String,
        southboundStopID: String,
        stationPair: TransitStationPair?
    ) -> [String] {
        if !northboundStopID.isEmpty || !southboundStopID.isEmpty {
            return [northboundStopID, southboundStopID].filter { !$0.isEmpty }
        }

        if let stationPair {
            return [
                stationPair.northboundStop.stopID,
                stationPair.southboundStop.stopID,
            ].filter { !$0.isEmpty }
        }

        return stopID.isEmpty ? [] : [stopID]
    }

    private func fetchArrivals(stopIDs: [String], method: TransitMethod) async throws -> [Arrival] {
        let results = await fetchWidgetArrivalsByStop(api: api, stopIDs: stopIDs, method: method)
        var arrivals: [Arrival] = []
        var firstError: Error?
        var hasAnySuccess = false

        for stopID in stopIDs {
            switch results[stopID] {
            case .success(let stopArrivals):
                hasAnySuccess = true
                arrivals.append(contentsOf: stopArrivals)
            case .failure(let error):
                firstError = firstError ?? error
            case .none:
                break
            }
        }

        guard hasAnySuccess else {
            throw firstError ?? TransitAPI.TransitAPIError.serviceUnavailable
        }

        return arrivals.sorted { $0.effectiveArrivalDate < $1.effectiveArrivalDate }
    }
}

struct TransitWidgetEntry: TimelineEntry {
    let date: Date
    let fetchedAt: Date
    let state: WidgetState
    let stopName: String
    let arrivals: [Arrival]
    let selectedMethod: TransitMethod
    let trainStyle: WidgetTrainStyle
    let message: String?

    init(
        date: Date,
        fetchedAt: Date,
        state: WidgetState,
        stopName: String,
        arrivals: [Arrival],
        selectedMethod: TransitMethod,
        trainStyle: WidgetTrainStyle = .defaultStyle,
        message: String?
    ) {
        self.date = date
        self.fetchedAt = fetchedAt
        self.state = state
        self.stopName = stopName
        self.arrivals = arrivals
        self.selectedMethod = selectedMethod
        self.trainStyle = trainStyle
        self.message = message
    }

    static let placeholder = TransitWidgetEntry(
        date: .now,
        fetchedAt: .now,
        state: .loaded,
        stopName: "Westlake Station",
        arrivals: [
            Arrival(
                routeShortName: "1 Line",
                tripHeadsign: "Lynnwood City Center",
                scheduledArrivalTimeMs: Int64(Date().addingTimeInterval(2 * 60).timeIntervalSince1970 * 1_000),
                predictedArrivalTimeMs: Int64(Date().addingTimeInterval(2 * 60).timeIntervalSince1970 * 1_000),
                status: "On time"
            ),
            Arrival(
                routeShortName: "2 Line",
                tripHeadsign: "Downtown Redmond",
                scheduledArrivalTimeMs: Int64(Date().addingTimeInterval(1 * 60).timeIntervalSince1970 * 1_000),
                predictedArrivalTimeMs: Int64(Date().timeIntervalSince1970 * 1_000),
                status: "On time"
            ),
            Arrival(
                routeShortName: "1 Line",
                tripHeadsign: "Federal Way Downtown",
                scheduledArrivalTimeMs: Int64(Date().addingTimeInterval(4 * 60).timeIntervalSince1970 * 1_000),
                predictedArrivalTimeMs: Int64(Date().addingTimeInterval(4 * 60).timeIntervalSince1970 * 1_000),
                status: "On time"
            ),
            Arrival(
                routeShortName: "2 Line",
                tripHeadsign: "Lynnwood City Center",
                scheduledArrivalTimeMs: Int64(Date().addingTimeInterval(8 * 60).timeIntervalSince1970 * 1_000),
                predictedArrivalTimeMs: nil,
                status: "Scheduled"
            ),
            Arrival(
                routeShortName: "1 Line",
                tripHeadsign: "Lynnwood City Center",
                scheduledArrivalTimeMs: Int64(Date().addingTimeInterval(14 * 60).timeIntervalSince1970 * 1_000),
                predictedArrivalTimeMs: nil,
                status: "Scheduled"
            ),
            Arrival(
                routeShortName: "2 Line",
                tripHeadsign: "Downtown Redmond",
                scheduledArrivalTimeMs: Int64(Date().addingTimeInterval(12 * 60).timeIntervalSince1970 * 1_000),
                predictedArrivalTimeMs: nil,
                status: "Scheduled"
            ),
        ],
        selectedMethod: .allRail,
        message: nil
    )
}

enum WidgetState {
    case loaded
    case empty
    case error
    case needsSelection
    case closed
    case lockedPro
}

enum WidgetProximityTier: Equatable {
    case atPlatform   // 0m ("Now") — berthed inside platform with open-door bridges
    case arrivingSoon // 1...5m — solid LRV + headlight cone + lit approach rail
    case furtherAway  // 6m+ — compact hollow wireframe ghost car on dashed outer rail

    init(minutes: Int) {
        if minutes <= 0 {
            self = .atPlatform
        } else if minutes <= 5 {
            self = .arrivingSoon
        } else {
            self = .furtherAway
        }
    }
}

// MARK: - Station-Accurate 3-Tier Rail Meridian Widget

struct TransitWidgetEntryView: View {
    @Environment(\.widgetFamily) private var widgetFamily
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetRenderingMode) private var widgetRenderingMode

    var entry: Provider.Entry

    private var isAccented: Bool {
        widgetRenderingMode == .accented
    }

    private var resolvedWidgetTapURL: URL? {
        if entry.state == .lockedPro {
            return ProDeepLink.paywallURL
        }
        if let pair = TransitStation.stationPair(id: entry.stopName),
           let stationURL = ProDeepLink.stationURL(stationID: pair.id) {
            return stationURL
        }
        return ProDeepLink.homeURL
    }

    var body: some View {
        Group {
            switch entry.state {
            case .loaded:
                if widgetFamily == .systemSmall {
                    smallLoadedMeridianLayout
                } else {
                    mediumLoadedMeridianLayout
                }
            case .closed:
                closedMeridianLayout
            case .lockedPro:
                lockedProMeridianLayout
            case .empty, .error, .needsSelection:
                statusMessageMeridianLayout
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .widgetURL(resolvedWidgetTapURL)
        .containerBackground(for: .widget) {
            if entry.state == .closed {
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

    // MARK: - Loaded (.systemSmall) — Leading Station-Accurate Meridian + Stacked Decks

    private var smallLoadedMeridianLayout: some View {
        HStack(spacing: 6) {
            StationAccurateMeridianView(
                platformLayout: effectivePlatformLayout,
                trainStyle: entry.trainStyle,
                northboundArrivals: primaryDirectionArrivals,
                southboundArrivals: secondaryDirectionArrivals,
                entryDate: entry.date,
                isSmall: true,
                styleMode: .live,
                fetchedAt: entry.fetchedAt,
                differentiateLinesInAccented: showsBothLinesInLegend
            )
            .frame(width: 36)
            .padding(.leading, 7)
            .padding(.vertical, 10)

            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(TransitActivityAttributes.compactStationTitle(entry.stopName))
                        .font(.system(size: 13.5, weight: .heavy))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)

                    Text("\(effectivePlatformLayout.compactTitle) · \(updatedShortTimeText)")
                        .font(.system(size: 9, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }

                Spacer(minLength: 2)

                SmallMeridianDirectionRow(
                    directionLabel: "↑ \(smallPrimaryHeadsignLabel)",
                    arrivals: primaryDirectionArrivals,
                    entryDate: entry.date,
                    fetchedAt: entry.fetchedAt,
                    showLineUnderTags: showsBothLinesInLegend
                )

                Rectangle()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.11 : 0.09))
                    .frame(height: 1)
                    .padding(.vertical, isAccented && showsBothLinesInLegend ? 2.5 : 4)

                SmallMeridianDirectionRow(
                    directionLabel: "↓ \(smallSecondaryHeadsignLabel)",
                    arrivals: secondaryDirectionArrivals,
                    entryDate: entry.date,
                    fetchedAt: entry.fetchedAt,
                    showLineUnderTags: showsBothLinesInLegend
                )
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.vertical, 11)
            .padding(.trailing, 11)
        }
    }

    // MARK: - Loaded (.systemMedium) — Center Station-Accurate Meridian + Dual Opposing Decks

    private var mediumLoadedMeridianLayout: some View {
        VStack(spacing: 0) {
            // Top Header: Station Name + Freshness Pill
            HStack(alignment: .center, spacing: 8) {
                Text(entry.stopName)
                    .font(.system(size: 15.5, weight: .heavy))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)

                Spacer(minLength: 6)

                Text("Updated \(updatedShortTimeText)")
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.06),
                        in: Capsule()
                    )
            }

            Spacer(minLength: 2)

            // Center 3-Column Station-Accurate Rail Meridian Stage
            HStack(alignment: .center, spacing: 8) {
                MediumMeridianDirectionDeck(
                    badgeTitle: "↑ NORTHBOUND",
                    arrivals: primaryDirectionArrivals,
                    fallbackDestination: "Toward Lynnwood · next hr",
                    entryDate: entry.date,
                    alignment: .leading,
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
                    fetchedAt: entry.fetchedAt,
                    differentiateLinesInAccented: showsBothLinesInLegend
                )
                .frame(width: 42, height: 96)

                MediumMeridianDirectionDeck(
                    badgeTitle: mediumSecondaryBadgeTitle,
                    arrivals: secondaryDirectionArrivals,
                    fallbackDestination: "\(entry.selectedMethod.secondaryDirectionTitle) · next hr",
                    entryDate: entry.date,
                    alignment: .trailing,
                    fetchedAt: entry.fetchedAt,
                    showLineUnderTags: showsBothLinesInLegend
                )
            }

            Spacer(minLength: 2)

            // Bottom Line + Platform Topology Legend Bar
            mediumFooterLegend
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var mediumFooterLegend: some View {
        HStack(spacing: 6) {
            if showsBothLinesInLegend {
                WidgetLineLegendItem(number: "1", label: "1 Line", color: TransitMethod.line1.lineColor)
                Spacer(minLength: 4)
                platformTopologyBadge
                Spacer(minLength: 4)
                WidgetLineLegendItem(number: "2", label: "2 Line", color: TransitMethod.line2.lineColor)
            } else if effectiveSingleLine == .line2 {
                WidgetLineLegendItem(number: "2", label: "2 Line", color: TransitMethod.line2.lineColor)
                Spacer(minLength: 4)
                platformTopologyBadge
            } else {
                WidgetLineLegendItem(number: "1", label: "1 Line", color: TransitMethod.line1.lineColor)
                Spacer(minLength: 4)
                platformTopologyBadge
            }
        }
    }

    private var platformTopologyBadge: some View {
        HStack(spacing: 4) {
            PlatformLayoutGlyphView(layout: effectivePlatformLayout, color: Color.soundlyRailTeal)
                .frame(width: 16, height: 12)
            Text(effectivePlatformLayout.displayTitle)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(Color.soundlyRailTeal)
                .lineLimit(1)
        }
        .widgetAccentable()
    }

    // MARK: - Closed Overnight Layout (Night Sky + Muted Station-Accurate Meridian)

    private var closedMeridianLayout: some View {
        HStack(spacing: widgetFamily == .systemSmall ? 6 : 12) {
            StationAccurateMeridianView(
                platformLayout: effectivePlatformLayout,
                trainStyle: entry.trainStyle,
                northboundArrivals: [],
                southboundArrivals: [],
                entryDate: entry.date,
                isSmall: widgetFamily == .systemSmall,
                styleMode: .nightClosed
            )
            .frame(width: widgetFamily == .systemSmall ? 32 : 36)
            .padding(.leading, widgetFamily == .systemSmall ? 7 : 12)
            .padding(.vertical, 11)

            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Nearest trains")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.6))

                    Text(widgetFamily == .systemSmall ? TransitActivityAttributes.compactStationTitle(entry.stopName) : entry.stopName)
                        .font(.system(size: widgetFamily == .systemSmall ? 13.5 : 16, weight: .heavy))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }

                Spacer(minLength: 4)

                HStack(spacing: widgetFamily == .systemSmall ? 7 : 12) {
                    Image(systemName: "moon.stars.fill")
                        .font(.system(size: widgetFamily == .systemSmall ? 20 : 28))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [.purple, .indigo],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .shadow(color: .purple.opacity(0.8), radius: 6, x: 0, y: 0)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("Closed for the Night")
                            .font(.system(size: widgetFamily == .systemSmall ? 12 : 14.5, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)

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
                            .minimumScaleFactor(0.78)
                    }
                }

                Spacer(minLength: 4)

                Text("Updated \(updatedShortTimeText)")
                    .font(.system(size: 9.5, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.48))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.vertical, 12)
            .padding(.trailing, widgetFamily == .systemSmall ? 11 : 16)
        }
    }

    // MARK: - Locked Pro Upsell Layout

    private var lockedProMeridianLayout: some View {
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

        return HStack(spacing: widgetFamily == .systemSmall ? 6 : 12) {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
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

                    Text(widgetFamily == .systemSmall ? "Unlock Widget" : "Unlock Home Screen Widgets")
                        .font(.system(size: widgetFamily == .systemSmall ? 14 : 16.5, weight: .heavy))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .minimumScaleFactor(0.82)
                }

                Spacer(minLength: 4)

                Text(
                    widgetFamily == .systemSmall
                        ? "Upgrade for live 1 & 2 Line countdowns."
                        : "See live 1 Line & 2 Line countdowns and station platform tracking on your Home Screen."
                )
                .font(.system(size: widgetFamily == .systemSmall ? 11 : 12.5, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(widgetFamily == .systemSmall ? 3 : 2)
                .minimumScaleFactor(0.85)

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
            .padding(.vertical, 12)
            .padding(.leading, widgetFamily == .systemSmall ? 12 : 16)

            StationAccurateMeridianView(
                platformLayout: .sidePlatforms,
                trainStyle: entry.trainStyle,
                northboundArrivals: demoNorth,
                southboundArrivals: demoSouth,
                entryDate: entry.date,
                isSmall: widgetFamily == .systemSmall,
                styleMode: .mutedPreview
            )
            .frame(width: widgetFamily == .systemSmall ? 34 : 38)
            .padding(.trailing, widgetFamily == .systemSmall ? 7 : 12)
            .padding(.vertical, 11)
        }
    }

    // MARK: - Empty / Needs Selection / Error Layout

    private var statusMessageMeridianLayout: some View {
        HStack(spacing: widgetFamily == .systemSmall ? 6 : 12) {
            StationAccurateMeridianView(
                platformLayout: effectivePlatformLayout,
                trainStyle: entry.trainStyle,
                northboundArrivals: [],
                southboundArrivals: [],
                entryDate: entry.date,
                isSmall: widgetFamily == .systemSmall,
                styleMode: .mutedPreview
            )
            .frame(width: widgetFamily == .systemSmall ? 32 : 36)
            .padding(.leading, widgetFamily == .systemSmall ? 7 : 12)
            .padding(.vertical, 11)

            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Nearest trains")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)

                    Text(widgetFamily == .systemSmall ? TransitActivityAttributes.compactStationTitle(entry.stopName) : entry.stopName)
                        .font(.system(size: widgetFamily == .systemSmall ? 13.5 : 16, weight: .heavy))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                }

                Spacer(minLength: 4)

                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: statusSymbolName)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(entry.state == .error ? .orange : Color.soundlyRailTeal)
                        .padding(.top, 1)

                    Text(entry.message ?? "No data available.")
                        .font(.system(size: widgetFamily == .systemSmall ? 11 : 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .minimumScaleFactor(0.82)
                }

                Spacer(minLength: 4)

                Text("Updated \(updatedShortTimeText)")
                    .font(.system(size: 9.5, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(.vertical, 12)
            .padding(.trailing, widgetFamily == .systemSmall ? 11 : 16)
        }
    }

    // MARK: - Derived Helpers

    private var stationPair: TransitStationPair? {
        TransitStation.stationPair(id: entry.stopName)
    }

    private var effectivePlatformLayout: StationPlatformLayout {
        stationPair?.platformLayout ?? .centerIsland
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
        if entry.selectedMethod == .line1 || entry.selectedMethod == .line2 {
            return false
        }
        if let stationPair {
            return stationPair.isOnLine1 && stationPair.isOnLine2
        }
        return true
    }

    private var effectiveSingleLine: TransitMethod {
        if entry.selectedMethod == .line2 {
            return .line2
        }
        if entry.selectedMethod == .line1 {
            return .line1
        }
        if let stationPair, stationPair.isOnLine2 && !stationPair.isOnLine1 {
            return .line2
        }
        return .line1
    }

    private var mediumSecondaryBadgeTitle: String {
        if let stationPair, stationPair.isOnLine2 && !stationPair.isOnLine1 {
            return "EASTBOUND ↓"
        }
        if !showsBothLinesInLegend && effectiveSingleLine == .line1 {
            return "SOUTHBOUND ↓"
        }
        return "SOUTH / EAST ↓"
    }

    private var smallPrimaryHeadsignLabel: String {
        guard let first = primaryDirectionArrivals.first else {
            return "Lynnwood"
        }
        return WidgetArrivalFormatting.compactHeadsign(first.tripHeadsign)
    }

    private var smallSecondaryHeadsignLabel: String {
        let unique = WidgetArrivalFormatting.uniqueCompactHeadsigns(from: secondaryDirectionArrivals)
        if unique.count >= 2 {
            let firstShort = unique[0] == "Federal Way" ? "FW" : unique[0]
            let secondShort = unique[1] == "Federal Way" ? "FW" : unique[1]
            return "\(firstShort) / \(secondShort)"
        }
        if let only = unique.first {
            return only
        }
        if let stationPair, stationPair.isOnLine2 && !stationPair.isOnLine1 {
            return "Redmond"
        }
        if !showsBothLinesInLegend && effectiveSingleLine == .line1 {
            return "Federal Way"
        }
        return "Redmond / FW"
    }

    private var statusSymbolName: String {
        switch entry.state {
        case .needsSelection:
            return "mappin.and.ellipse"
        case .error:
            return "exclamationmark.triangle.fill"
        default:
            return "tram.fill"
        }
    }
}

// MARK: - 3-Tier Countdown Readout Subviews

private struct SmallMeridianDirectionRow: View {
    let directionLabel: String
    let arrivals: [Arrival]
    let entryDate: Date
    var fetchedAt: Date? = nil
    var showLineUnderTags: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(directionLabel)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            if arrivals.isEmpty {
                Text("No trains")
                    .font(.system(size: 13.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                ThreeTierArrivalTimesRow(
                    arrivals: arrivals,
                    entryDate: entryDate,
                    isSmall: true,
                    fetchedAt: fetchedAt,
                    showLineUnderTags: showLineUnderTags
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MediumMeridianDirectionDeck: View {
    let badgeTitle: String
    let arrivals: [Arrival]
    let fallbackDestination: String
    let entryDate: Date
    let alignment: HorizontalAlignment
    var isCompactMedium: Bool = false
    var fetchedAt: Date? = nil
    var showLineUnderTags: Bool = false

    private var leadTier: WidgetProximityTier? {
        guard let first = arrivals.first else { return nil }
        return WidgetProximityTier(
            minutes: WidgetArrivalFormatting.minutesUntil(first, relativeTo: entryDate, fetchedAt: fetchedAt)
        )
    }

    private var leadLineColor: Color {
        arrivals.first?.transitMethod?.lineColor ?? .secondary
    }

    var body: some View {
        VStack(alignment: alignment, spacing: 3.5) {
            Text(badgeTitle)
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            if arrivals.isEmpty {
                Text("No trains")
                    .font(.system(size: 19, weight: .bold, design: .rounded))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            } else {
                ThreeTierArrivalTimesRow(
                    arrivals: arrivals,
                    entryDate: entryDate,
                    isSmall: false,
                    isCompactMedium: isCompactMedium,
                    fetchedAt: fetchedAt,
                    showLineUnderTags: showLineUnderTags
                )
            }

            Text(statusOrDestinationSubtitle)
                .font(.system(size: 10, weight: leadTier == .atPlatform ? .bold : .medium))
                .foregroundStyle(leadTier == .atPlatform ? leadLineColor : .secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.76)
        }
        .frame(maxWidth: .infinity, alignment: alignment == .leading ? .leading : .trailing)
    }

    private var statusOrDestinationSubtitle: String {
        guard let firstArrival = arrivals.first else {
            return fallbackDestination
        }
        let tier = WidgetProximityTier(
            minutes: WidgetArrivalFormatting.minutesUntil(firstArrival, relativeTo: entryDate, fetchedAt: fetchedAt)
        )
        switch tier {
        case .atPlatform:
            return "Boarding at platform"
        case .arrivingSoon:
            return "Arriving soon · to \(WidgetArrivalFormatting.compactHeadsign(firstArrival.tripHeadsign))"
        case .furtherAway:
            return "to \(firstArrival.tripHeadsign)"
        }
    }
}

struct ThreeTierArrivalTimesRow: View {
    @Environment(\.widgetRenderingMode) private var widgetRenderingMode

    let arrivals: [Arrival]
    let entryDate: Date
    let isSmall: Bool
    var isCompactMedium: Bool = false
    var fetchedAt: Date? = nil
    var showLineUnderTags: Bool = false

    private var isAccented: Bool {
        widgetRenderingMode == .accented
    }

    private func resolvedLineBadge(for arrival: Arrival) -> String {
        (arrival.transitMethod == .line2 || arrival.routeLabel.contains("2")) ? "2" : "1"
    }

    var body: some View {
        let leadNowFontSize: CGFloat = isSmall ? 12.5 : (isCompactMedium ? 16 : 17.5)
        let leadFontSize: CGFloat = isSmall ? 16 : (isCompactMedium ? 22 : 24.5)
        let followUpFontSize: CGFloat = isSmall ? 11 : (isCompactMedium ? 12.5 : 13)
        let shouldShowUnderTags = isAccented && showLineUnderTags

        HStack(alignment: shouldShowUnderTags ? .bottom : .firstTextBaseline, spacing: isSmall ? 4.5 : 5.5) {
            ForEach(Array(arrivals.prefix(visibleWidgetArrivalLimit).enumerated()), id: \.offset) { index, arrival in
                let minutes = WidgetArrivalFormatting.minutesUntil(arrival, relativeTo: entryDate, fetchedAt: fetchedAt)
                let tier = WidgetProximityTier(minutes: minutes)
                let timeText = minutes == 0 ? "Now" : "\(minutes)m"
                let color = arrival.transitMethod?.lineColor ?? Color.secondary
                let lineBadge = resolvedLineBadge(for: arrival)

                if shouldShowUnderTags {
                    VStack(alignment: .center, spacing: isSmall ? 2 : 2.5) {
                        arrivalTimeLabel(
                            index: index,
                            tier: tier,
                            timeText: timeText,
                            color: color,
                            leadNowFontSize: leadNowFontSize,
                            leadFontSize: leadFontSize,
                            followUpFontSize: followUpFontSize
                        )

                        WidgetLineBadgeDot(
                            number: lineBadge,
                            color: color,
                            diameter: isSmall ? 9.5 : 11
                        )
                    }
                } else {
                    arrivalTimeLabel(
                        index: index,
                        tier: tier,
                        timeText: timeText,
                        color: color,
                        leadNowFontSize: leadNowFontSize,
                        leadFontSize: leadFontSize,
                        followUpFontSize: followUpFontSize
                    )
                }
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.65)
    }

    @ViewBuilder
    private func arrivalTimeLabel(
        index: Int,
        tier: WidgetProximityTier,
        timeText: String,
        color: Color,
        leadNowFontSize: CGFloat,
        leadFontSize: CGFloat,
        followUpFontSize: CGFloat
    ) -> some View {
        if index == 0 && tier == .atPlatform {
            if isAccented {
                // Knock-out boarding pill for Clear / Tinted Liquid Glass mode
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary)

                    Text("Now")
                        .font(.system(size: leadNowFontSize, weight: .black, design: .rounded))
                        .padding(.horizontal, isSmall ? 5.5 : (isCompactMedium ? 7 : 8))
                        .padding(.vertical, isSmall ? 1.5 : (isCompactMedium ? 2.5 : 3))
                        .blendMode(.destinationOut)
                }
                .fixedSize()
                .compositingGroup()
                .widgetAccentable()
            } else {
                // Tier 1: Solid high-contrast boarding pill [Now]
                Text("Now")
                    .font(.system(size: leadNowFontSize, weight: .black, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, isSmall ? 6 : (isCompactMedium ? 7 : 8))
                    .padding(.vertical, isSmall ? 2 : (isCompactMedium ? 2.5 : 3))
                    .background(color, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .contentTransition(.numericText())
                    .animation(.smooth(duration: 0.25), value: timeText)
                    .widgetAccentable()
            }
        } else if index == 0 {
            // Lead train: Tier 2 (Soon) is ultra-heavy full saturation; Tier 3 (Far) is calmer
            Text(timeText)
                .font(.system(
                    size: leadFontSize,
                    weight: tier == .arrivingSoon ? .black : .bold,
                    design: .rounded
                ))
                .monospacedDigit()
                .foregroundStyle(color.opacity(tier == .arrivingSoon ? 1.0 : 0.78))
                .contentTransition(.numericText())
                .animation(.smooth(duration: 0.25), value: timeText)
                .widgetAccentable()
        } else {
            // Follow-up trains: Soon stays crisp; Far (6m+) steps down to calm 0.65 opacity
            Text(timeText)
                .font(.system(size: followUpFontSize, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(color.opacity(tier == .arrivingSoon ? 0.95 : 0.65))
                .contentTransition(.numericText())
                .animation(.smooth(duration: 0.25), value: timeText)
        }
    }
}

/// Renders a 1 Line / 2 Line circular badge that adapts to iOS Clear & Tinted (`.accented`)
/// Home Screen rendering: Line 1 uses a solid accented circle with a knocked-out "1", while
/// Line 2 uses a crisp outlined ring with a bright "2" so both lines stay unmistakable without color.
struct WidgetLineBadgeDot: View {
    @Environment(\.widgetRenderingMode) private var widgetRenderingMode

    let number: String
    let color: Color
    var diameter: CGFloat = 13

    var body: some View {
        let fontSize = max(6.8, diameter * 0.66)
        if widgetRenderingMode == .accented {
            if number == "2" {
                ZStack {
                    Circle()
                        .fill(Color.primary.opacity(0.14))
                    Circle()
                        .strokeBorder(Color.primary, lineWidth: diameter >= 12 ? 1.15 : 1.0)
                    Text(number)
                        .font(.system(size: fontSize, weight: .black, design: .rounded))
                        .foregroundStyle(.primary)
                }
                .frame(width: diameter, height: diameter)
                .widgetAccentable()
            } else {
                ZStack {
                    Circle()
                        .fill(Color.primary)
                    Text(number)
                        .font(.system(size: fontSize, weight: .black, design: .rounded))
                        .blendMode(.destinationOut)
                }
                .frame(width: diameter, height: diameter)
                .compositingGroup()
                .widgetAccentable()
            }
        } else {
            Text(number)
                .font(.system(size: fontSize, weight: .black, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: diameter, height: diameter)
                .background(color, in: Circle())
        }
    }
}

struct WidgetLineLegendItem: View {
    let number: String
    let label: String
    let color: Color

    var body: some View {
        HStack(spacing: 4) {
            WidgetLineBadgeDot(number: number, color: color, diameter: 13)

            Text(label)
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

struct PlatformLayoutGlyphView: View {
    let layout: StationPlatformLayout
    let color: Color

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height

            if layout == .centerIsland {
                ZStack {
                    Capsule()
                        .fill(color)
                        .frame(width: 1.6, height: h - 2)
                        .position(x: 3, y: h / 2)
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(color)
                        .frame(width: 4, height: h - 4)
                        .position(x: w / 2, y: h / 2)
                    Capsule()
                        .fill(color)
                        .frame(width: 1.6, height: h - 2)
                        .position(x: w - 3, y: h / 2)
                }
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(color)
                        .frame(width: 3.2, height: h - 4)
                        .position(x: 2.5, y: h / 2)
                    Capsule()
                        .fill(color)
                        .frame(width: 1.6, height: h - 2)
                        .position(x: w / 2 - 1.6, y: h / 2)
                    Capsule()
                        .fill(color)
                        .frame(width: 1.6, height: h - 2)
                        .position(x: w / 2 + 1.6, y: h / 2)
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(color)
                        .frame(width: 3.2, height: h - 4)
                        .position(x: w - 2.5, y: h / 2)
                }
            }
        }
    }
}

// MARK: - Option 1: Station-Accurate 3-Tier Open-Door LRV + Ghost Cars Meridian

struct StationAccurateMeridianView: View {
    enum StyleMode {
        case live
        case mutedPreview
        case nightClosed
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetRenderingMode) private var widgetRenderingMode

    let platformLayout: StationPlatformLayout
    let trainStyle: WidgetTrainStyle
    let northboundArrivals: [Arrival]
    let southboundArrivals: [Arrival]
    let entryDate: Date
    let isSmall: Bool
    let styleMode: StyleMode
    var isCompactMedium: Bool = false
    var fetchedAt: Date? = nil
    var differentiateLinesInAccented: Bool = false

    private var isAccented: Bool {
        widgetRenderingMode == .accented
    }

    private func isOutlinedAccentedTrain(_ train: PlottedTrain) -> Bool {
        isAccented && differentiateLinesInAccented && train.lineBadge == "2"
    }

    private struct PlottedTrain: Identifiable {
        let id: String
        let minutes: Int
        let tier: WidgetProximityTier
        let color: Color
        let lineBadge: String
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let midY = h / 2
            let platH: CGFloat = isSmall ? 34 : (isCompactMedium ? 26 : 30)
            let platTop = midY - platH / 2
            let platBot = midY + platH / 2
            let nearZoneHalf = (platH / 2) + (isSmall ? 29 : (isCompactMedium ? 18 : 22))
            let topSplitY = midY - nearZoneHalf
            let botSplitY = midY + nearZoneHalf

            let northPlotted = plottedTrains(from: northboundArrivals, prefix: "N")
            let southPlotted = plottedTrains(from: southboundArrivals, prefix: "S")
            let northLead = northPlotted.last // Lead is drawn last (on top)
            let southLead = southPlotted.last

            let nPlatEdgeX = platformEdgeX(isNorthbound: true, width: w)
            let sPlatEdgeX = platformEdgeX(isNorthbound: false, width: w)

            ZStack {
                // 1. Far Horizon Dashed Outer Track Segments
                railSegmentPath(isLeft: true, y1: 6, y2: topSplitY, width: w, height: h)
                    .stroke(farRailColor, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [2.5, 2.5]))
                railSegmentPath(isLeft: true, y1: botSplitY, y2: h - 5, width: w, height: h)
                    .stroke(farRailColor, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [2.5, 2.5]))
                railSegmentPath(isLeft: false, y1: 5, y2: topSplitY, width: w, height: h)
                    .stroke(farRailColor, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [2.5, 2.5]))
                railSegmentPath(isLeft: false, y1: botSplitY, y2: h - 6, width: w, height: h)
                    .stroke(farRailColor, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [2.5, 2.5]))

                // 2. Near-Approach Cross-Ties + Solid Track Segments
                nearApproachTiesPath(topSplitY: topSplitY, botSplitY: botSplitY, width: w, height: h)
                    .stroke(tieColor, style: StrokeStyle(lineWidth: 1.7, lineCap: .round))
                railSegmentPath(isLeft: true, y1: topSplitY, y2: botSplitY, width: w, height: h)
                    .stroke(nearRailColor, style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
                railSegmentPath(isLeft: false, y1: topSplitY, y2: botSplitY, width: w, height: h)
                    .stroke(nearRailColor, style: StrokeStyle(lineWidth: 2.4, lineCap: .round))

                // 3. Subtle 5m Near/Far Horizon Threshold Ticks
                Path { path in
                    path.move(to: CGPoint(x: 3, y: topSplitY))
                    path.addLine(to: CGPoint(x: w - 3, y: topSplitY))
                    path.move(to: CGPoint(x: 3, y: botSplitY))
                    path.addLine(to: CGPoint(x: w - 3, y: botSplitY))
                }
                .stroke(tieColor, style: StrokeStyle(lineWidth: 1, lineCap: .round))

                // 4. Directional Rail Portal Chevrons (Left = ↑ North, Right = ↓ South/East)
                railEndArrowsPath(width: w, height: h)
                    .stroke(arrowColor, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))

                // 5. Station Platform Architecture (Center Island vs. Split Side Platforms)
                stationPlatformsLayer(
                    width: w,
                    midY: midY,
                    platTop: platTop,
                    platBot: platBot,
                    platH: platH,
                    northBoardingColor: northLead?.tier == .atPlatform ? northLead?.color : nil,
                    southBoardingColor: southLead?.tier == .atPlatform ? southLead?.color : nil
                )

                // 6. Plotted Bullet Trains (Far Ghost Bullet -> Approaching Dual-Cone Bullet -> Docked Open-Door Bullet)
                ForEach(northPlotted) { train in
                    let y = trainY(minutes: train.minutes, isNorthbound: true, height: h, platformHeight: platH)
                    let x = railX(isLeft: true, y: y, width: w, height: h)
                    trainMarkerView(
                        train: train,
                        x: x,
                        y: y,
                        canvasHeight: h,
                        platformEdgeX: nPlatEdgeX,
                        isNorthbound: true
                    )
                }

                ForEach(southPlotted) { train in
                    let y = trainY(minutes: train.minutes, isNorthbound: false, height: h, platformHeight: platH)
                    let x = railX(isLeft: false, y: y, width: w, height: h)
                    trainMarkerView(
                        train: train,
                        x: x,
                        y: y,
                        canvasHeight: h,
                        platformEdgeX: sPlatEdgeX,
                        isNorthbound: false
                    )
                }
            }
        }
    }

    // MARK: - Platform Sublayer

    @ViewBuilder
    private func stationPlatformsLayer(
        width: CGFloat,
        midY: CGFloat,
        platTop: CGFloat,
        platBot: CGFloat,
        platH: CGFloat,
        northBoardingColor: Color?,
        southBoardingColor: Color?
    ) -> some View {
        if platformLayout == .centerIsland {
            let islandW: CGFloat = isSmall ? 9.5 : 11.0
            let ix = (width - islandW) / 2

            ZStack {
                Capsule()
                    .fill(platformFillColor)
                    .frame(width: islandW, height: platH)
                    .overlay(
                        Capsule()
                            .strokeBorder(platformStrokeColor, lineWidth: 1.2)
                    )
                    .position(x: width / 2, y: midY)

                if let northBoardingColor {
                    Path { p in
                        p.move(to: CGPoint(x: ix, y: platTop + 3.5))
                        p.addLine(to: CGPoint(x: ix, y: platBot - 3.5))
                    }
                    .stroke(northBoardingColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .widgetAccentable()
                }

                if let southBoardingColor {
                    Path { p in
                        p.move(to: CGPoint(x: ix + islandW, y: platTop + 3.5))
                        p.addLine(to: CGPoint(x: ix + islandW, y: platBot - 3.5))
                    }
                    .stroke(southBoardingColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .widgetAccentable()
                }

                Circle()
                    .fill(islandCenterDotColor)
                    .frame(width: 4.4, height: 4.4)
                    .position(x: width / 2, y: midY)
            }
        } else {
            let sideW: CGFloat = isSmall ? 5.0 : 5.8
            let leftCenterX = 1.5 + sideW / 2
            let rightCenterX = width - 1.5 - sideW / 2
            let nCurbX = 1.5 + sideW
            let sCurbX = width - 1.5 - sideW

            ZStack {
                Capsule()
                    .fill(platformFillColor)
                    .frame(width: sideW, height: platH)
                    .overlay(
                        Capsule()
                            .strokeBorder(platformStrokeColor, lineWidth: 1.15)
                    )
                    .position(x: leftCenterX, y: midY)

                Capsule()
                    .fill(platformFillColor)
                    .frame(width: sideW, height: platH)
                    .overlay(
                        Capsule()
                            .strokeBorder(platformStrokeColor, lineWidth: 1.15)
                    )
                    .position(x: rightCenterX, y: midY)

                if let northBoardingColor {
                    Path { p in
                        p.move(to: CGPoint(x: nCurbX, y: platTop + 3.5))
                        p.addLine(to: CGPoint(x: nCurbX, y: platBot - 3.5))
                    }
                    .stroke(northBoardingColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .widgetAccentable()
                }

                if let southBoardingColor {
                    Path { p in
                        p.move(to: CGPoint(x: sCurbX, y: platTop + 3.5))
                        p.addLine(to: CGPoint(x: sCurbX, y: platBot - 3.5))
                    }
                    .stroke(southBoardingColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .widgetAccentable()
                }
            }
        }
    }

    // MARK: - 3-Tier Train Silhouette Views (1. Aero, 2. Chevrons, 3. 1▲/2▼ Pucks)

    @ViewBuilder
    private func trainMarkerView(
        train: PlottedTrain,
        x: CGFloat,
        y: CGFloat,
        canvasHeight: CGFloat,
        platformEdgeX: CGFloat,
        isNorthbound: Bool
    ) -> some View {
        let effectiveColor = train.color.opacity(styleOpacity(1.0))
        let safeH = max(1, canvasHeight)

        if train.tier == .furtherAway {
            // Tier 3 (6m+): Compact hollow wireframe marker on outer dashed horizon matching selected silhouette
            let ghostFill = isAccented ? Color.clear : ghostInteriorColor
            switch trainStyle {
            case .aeroN700:
                let ghostShape = bulletTrainBodyPath(
                    x: x,
                    y: y,
                    halfWidth: 2.8,
                    noseLength: 6.4,
                    tailLength: 5.0,
                    noseCurvePull: 0.62,
                    isNorthbound: isNorthbound
                )
                ZStack {
                    ghostShape
                        .fill(ghostFill)
                    ghostShape
                        .stroke(effectiveColor.opacity(0.85), lineWidth: 1.4)
                        .widgetAccentable()
                }

            case .chevrons:
                let ghostChevron = deltaChevronPath(
                    x: x,
                    y: y,
                    halfWidth: 3.9,
                    tipOffset: 4.2,
                    tailOffset: 3.0,
                    notchOffset: nil,
                    isNorthbound: isNorthbound
                )
                ZStack {
                    ghostChevron
                        .fill(ghostFill)
                    ghostChevron
                        .stroke(
                            effectiveColor.opacity(0.85),
                            style: StrokeStyle(lineWidth: 1.4, lineJoin: .round)
                        )
                        .widgetAccentable()
                }

            case .linePucks:
                Circle()
                    .fill(ghostFill)
                    .frame(width: 6.8, height: 6.8)
                    .overlay(
                        Circle()
                            .strokeBorder(effectiveColor.opacity(0.85), lineWidth: 1.55)
                            .widgetAccentable()
                    )
                    .position(x: x, y: y)
            }
        } else {
            let isDocked = train.tier == .atPlatform
            let isOutlinedAccented = isOutlinedAccentedTrain(train)
            switch trainStyle {
            case .aeroN700:
                aeroN700TrainView(
                    effectiveColor: effectiveColor,
                    x: x,
                    y: y,
                    safeH: safeH,
                    platformEdgeX: platformEdgeX,
                    isNorthbound: isNorthbound,
                    isDocked: isDocked,
                    isOutlinedAccented: isOutlinedAccented
                )

            case .chevrons:
                chevronsTrainView(
                    effectiveColor: effectiveColor,
                    x: x,
                    y: y,
                    safeH: safeH,
                    platformEdgeX: platformEdgeX,
                    isNorthbound: isNorthbound,
                    isDocked: isDocked,
                    isOutlinedAccented: isOutlinedAccented
                )

            case .linePucks:
                linePucksTrainView(
                    effectiveColor: effectiveColor,
                    lineBadge: train.lineBadge,
                    x: x,
                    y: y,
                    platformEdgeX: platformEdgeX,
                    isNorthbound: isNorthbound,
                    isDocked: isDocked,
                    isOutlinedAccented: isOutlinedAccented
                )
            }
        }
    }

    // MARK: - Option 1 (Default): Aero (Sculpted N700 Visor + Spine Stripe + Warm-Ivory Cones)

    @ViewBuilder
    private func aeroN700TrainView(
        effectiveColor: Color,
        x: CGFloat,
        y: CGFloat,
        safeH: CGFloat,
        platformEdgeX: CGFloat,
        isNorthbound: Bool,
        isDocked: Bool,
        isOutlinedAccented: Bool
    ) -> some View {
        let dir: CGFloat = isNorthbound ? -1 : 1
        let bodyShape = bulletTrainBodyPath(
            x: x,
            y: y,
            halfWidth: isDocked ? 4.3 : 4.1,
            noseLength: isDocked ? 10.5 : 10.2,
            tailLength: isDocked ? 9.2 : 7.6,
            noseCurvePull: 0.62,
            isNorthbound: isNorthbound
        )
        let visor = n700VisorPath(x: x, y: y, isNorthbound: isNorthbound, scale: isDocked ? 1.05 : 1.0)
        let spinePath = Path { p in
            p.move(to: CGPoint(x: x, y: y - dir * 1.2))
            p.addLine(to: CGPoint(x: x, y: y - dir * (isDocked ? 7.2 : 6.0)))
        }
        let lampY = y + dir * (isDocked ? 8.0 : 7.6)
        let coneEndY = lampY + dir * (isDocked ? 3.6 : 7.4)
        let warmBeam = Color.soundlyWarmBeam

        if isAccented {
            ZStack {
                if isDocked {
                    dockedAuraAndDoorBridges(effectiveColor: effectiveColor, x: x, y: y, platformEdgeX: platformEdgeX)
                }

                if isOutlinedAccented {
                    // 2 Line on shared corridor: frosted translucent fill + crisp stroke + bright visor
                    ZStack {
                        bodyShape
                            .fill(Color.primary.opacity(0.18))
                        bodyShape
                            .stroke(Color.primary, style: StrokeStyle(lineWidth: 1.3, lineJoin: .round))
                        visor
                            .fill(Color.primary)
                        spinePath
                            .stroke(Color.primary.opacity(0.75), style: StrokeStyle(lineWidth: 1.0, lineCap: .round))
                    }
                    .widgetAccentable()
                } else {
                    // 1 Line (or single-line station): solid accented fuselage with knocked-out visor & spine
                    ZStack {
                        bodyShape
                            .fill(Color.primary)
                        visor
                            .fill(Color.black)
                            .blendMode(.destinationOut)
                        spinePath
                            .stroke(Color.black, style: StrokeStyle(lineWidth: 1.15, lineCap: .round))
                            .blendMode(.destinationOut)
                    }
                    .compositingGroup()
                    .widgetAccentable()
                }
            }
        } else {
            ZStack {
                if isDocked {
                    dockedAuraAndDoorBridges(effectiveColor: effectiveColor, x: x, y: y, platformEdgeX: platformEdgeX)
                }

                // Swept Twin Warm-Ivory Headlight Cones
                dualHeadlightConesPath(
                    x: x,
                    lampOffset: 1.45,
                    outerFlare: 2.65,
                    innerFlare: 0.75,
                    lampY: lampY,
                    coneEndY: coneEndY
                )
                .fill(
                    LinearGradient(
                        colors: [
                            warmBeam.opacity(styleOpacity(isDocked ? 0.55 : (colorScheme == .dark ? 0.90 : 0.85))),
                            warmBeam.opacity(styleOpacity(isDocked ? 0.18 : 0.36)),
                            Color.clear,
                        ],
                        startPoint: UnitPoint(x: 0.5, y: lampY / safeH),
                        endPoint: UnitPoint(x: 0.5, y: coneEndY / safeH)
                    )
                )

                bodyShape
                    .fill(effectiveColor)
                    .widgetAccentable()

                bodyShape
                    .stroke(Color.white.opacity(styleOpacity(1.0)), lineWidth: isDocked ? 1.25 : 1.15)

                // Aero Fuselage Spine Stripe
                spinePath
                    .stroke(Color.white.opacity(styleOpacity(0.45)), style: StrokeStyle(lineWidth: 1.0, lineCap: .round))

                // Dark Recessed Wrap-Around Cockpit Visor
                visor.fill(Color.soundlyCabVisor.opacity(styleOpacity(1.0)))
                visor.stroke(Color.white.opacity(styleOpacity(0.85)), lineWidth: 0.65)

                // Angled Dual Tip Warm-Ivory Headlamps
                Ellipse()
                    .fill(warmBeam.opacity(styleOpacity(1.0)))
                    .frame(width: 1.7, height: 2.3)
                    .rotationEffect(.degrees(isNorthbound ? -14 : 14))
                    .position(x: x - 1.45, y: lampY)

                Ellipse()
                    .fill(warmBeam.opacity(styleOpacity(1.0)))
                    .frame(width: 1.7, height: 2.3)
                    .rotationEffect(.degrees(isNorthbound ? 14 : -14))
                    .position(x: x + 1.45, y: lampY)
            }
        }
    }

    // MARK: - Option 2: Chevrons (Notched Arrowheads + Motion Wake + Stationary Docked Beacon)

    @ViewBuilder
    private func chevronsTrainView(
        effectiveColor: Color,
        x: CGFloat,
        y: CGFloat,
        safeH: CGFloat,
        platformEdgeX: CGFloat,
        isNorthbound: Bool,
        isDocked: Bool,
        isOutlinedAccented: Bool
    ) -> some View {
        if isDocked {
            if isAccented {
                ZStack {
                    dockedAuraAndDoorBridges(effectiveColor: effectiveColor, x: x, y: y, platformEdgeX: platformEdgeX)

                    if isOutlinedAccented {
                        ZStack {
                            Capsule()
                                .fill(Color.primary.opacity(0.18))
                                .frame(width: 8.8, height: 18.0)
                            Capsule()
                                .strokeBorder(Color.primary, lineWidth: 1.35)
                                .frame(width: 8.8, height: 18.0)
                            Circle()
                                .fill(Color.primary)
                                .frame(width: 3.6, height: 3.6)
                        }
                        .position(x: x, y: y)
                        .widgetAccentable()
                    } else {
                        ZStack {
                            Capsule()
                                .fill(Color.primary)
                                .frame(width: 8.8, height: 18.0)
                            Circle()
                                .fill(Color.black)
                                .frame(width: 4.0, height: 4.0)
                                .blendMode(.destinationOut)
                        }
                        .position(x: x, y: y)
                        .compositingGroup()
                        .widgetAccentable()
                    }
                }
            } else {
                ZStack {
                    dockedAuraAndDoorBridges(effectiveColor: effectiveColor, x: x, y: y, platformEdgeX: platformEdgeX)

                    Capsule()
                        .fill(effectiveColor)
                        .widgetAccentable()
                        .frame(width: 8.8, height: 18.0)
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.white.opacity(styleOpacity(1.0)), lineWidth: 1.45)
                        )
                        .position(x: x, y: y)

                    Circle()
                        .fill(Color.white.opacity(styleOpacity(1.0)))
                        .frame(width: 3.8, height: 3.8)
                        .position(x: x, y: y)
                }
            }
        } else {
            let dir: CGFloat = isNorthbound ? -1 : 1
            let wakeStartY = y - dir * 1.8
            let wakeEndY = y - dir * 14.5
            let chevronShape = deltaChevronPath(
                x: x,
                y: y,
                halfWidth: 5.3,
                tipOffset: 6.0,
                tailOffset: 4.2,
                notchOffset: 1.7,
                isNorthbound: isNorthbound
            )

            if isAccented {
                if isOutlinedAccented {
                    ZStack {
                        chevronShape
                            .fill(Color.primary.opacity(0.18))
                        chevronShape
                            .stroke(Color.primary, style: StrokeStyle(lineWidth: 1.35, lineJoin: .round))
                    }
                    .widgetAccentable()
                } else {
                    chevronShape
                        .fill(Color.primary)
                        .widgetAccentable()
                }
            } else {
                ZStack {
                    // Fading velocity wake behind moving chevron
                    Path { p in
                        p.move(to: CGPoint(x: x, y: wakeStartY))
                        p.addLine(to: CGPoint(x: x, y: wakeEndY))
                    }
                    .stroke(
                        LinearGradient(
                            colors: [
                                effectiveColor.opacity(styleOpacity(colorScheme == .dark ? 0.56 : 0.42)),
                                Color.clear,
                            ],
                            startPoint: UnitPoint(x: 0.5, y: wakeStartY / safeH),
                            endPoint: UnitPoint(x: 0.5, y: wakeEndY / safeH)
                        ),
                        style: StrokeStyle(lineWidth: 3.6, lineCap: .round)
                    )

                    chevronShape
                        .fill(effectiveColor)
                        .widgetAccentable()

                    chevronShape
                        .stroke(
                            Color.white.opacity(styleOpacity(1.0)),
                            style: StrokeStyle(lineWidth: 1.3, lineJoin: .round)
                        )
                }
            }
        }
    }

    // MARK: - Option 3: 1▲/2▼ Pucks (Directional Line Capsules + Flush Berthed Platform Block)

    @ViewBuilder
    private func linePucksTrainView(
        effectiveColor: Color,
        lineBadge: String,
        x: CGFloat,
        y: CGFloat,
        platformEdgeX: CGFloat,
        isNorthbound: Bool,
        isDocked: Bool,
        isOutlinedAccented: Bool
    ) -> some View {
        if isDocked {
            if isAccented {
                ZStack {
                    dockedAuraAndDoorBridges(effectiveColor: effectiveColor, x: x, y: y, platformEdgeX: platformEdgeX)

                    if isOutlinedAccented {
                        ZStack {
                            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                .fill(Color.primary.opacity(0.18))
                                .frame(width: 11.8, height: 18.2)
                            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                .strokeBorder(Color.primary, lineWidth: 1.35)
                                .frame(width: 11.8, height: 18.2)
                            Text(lineBadge)
                                .font(.system(size: 8.5, weight: .black, design: .rounded))
                                .foregroundStyle(.primary)
                        }
                        .position(x: x, y: y)
                        .widgetAccentable()
                    } else {
                        ZStack {
                            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                .fill(Color.primary)
                                .frame(width: 11.8, height: 18.2)
                            Text(lineBadge)
                                .font(.system(size: 8.5, weight: .black, design: .rounded))
                                .blendMode(.destinationOut)
                        }
                        .position(x: x, y: y)
                        .compositingGroup()
                        .widgetAccentable()
                    }
                }
            } else {
                ZStack {
                    dockedAuraAndDoorBridges(effectiveColor: effectiveColor, x: x, y: y, platformEdgeX: platformEdgeX)

                    RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                        .fill(effectiveColor)
                        .widgetAccentable()
                        .frame(width: 11.8, height: 18.2)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                .strokeBorder(Color.white.opacity(styleOpacity(1.0)), lineWidth: 1.4)
                        )
                        .position(x: x, y: y)

                    Text(lineBadge)
                        .font(.system(size: 8.5, weight: .black, design: .rounded))
                        .foregroundStyle(Color.white.opacity(styleOpacity(1.0)))
                        .position(x: x, y: y)
                }
            }
        } else {
            if isAccented {
                if isOutlinedAccented {
                    ZStack {
                        Capsule()
                            .fill(Color.primary.opacity(0.18))
                            .frame(width: 12.0, height: 16.8)
                            .position(x: x, y: y)
                        Capsule()
                            .strokeBorder(Color.primary, lineWidth: 1.3)
                            .frame(width: 12.0, height: 16.8)
                            .position(x: x, y: y)
                        puckArrowPath(
                            x: x,
                            y: y + (isNorthbound ? -3.9 : 3.9),
                            isNorthbound: isNorthbound
                        )
                        .fill(Color.primary)
                        Text(lineBadge)
                            .font(.system(size: 7.6, weight: .black, design: .rounded))
                            .foregroundStyle(.primary)
                            .position(x: x, y: y + (isNorthbound ? 2.4 : -2.4))
                    }
                    .widgetAccentable()
                } else {
                    ZStack {
                        Capsule()
                            .fill(Color.primary)
                            .frame(width: 12.0, height: 16.8)
                            .position(x: x, y: y)
                        puckArrowPath(
                            x: x,
                            y: y + (isNorthbound ? -3.9 : 3.9),
                            isNorthbound: isNorthbound
                        )
                        .fill(Color.black)
                        .blendMode(.destinationOut)
                        Text(lineBadge)
                            .font(.system(size: 7.6, weight: .black, design: .rounded))
                            .blendMode(.destinationOut)
                            .position(x: x, y: y + (isNorthbound ? 2.4 : -2.4))
                    }
                    .compositingGroup()
                    .widgetAccentable()
                }
            } else {
                ZStack {
                    Capsule()
                        .fill(effectiveColor)
                        .widgetAccentable()
                        .frame(width: 12.0, height: 16.8)
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.white.opacity(styleOpacity(1.0)), lineWidth: 1.25)
                        )
                        .position(x: x, y: y)

                    puckArrowPath(
                        x: x,
                        y: y + (isNorthbound ? -3.9 : 3.9),
                        isNorthbound: isNorthbound
                    )
                    .fill(Color.white.opacity(styleOpacity(1.0)))

                    Text(lineBadge)
                        .font(.system(size: 7.6, weight: .black, design: .rounded))
                        .foregroundStyle(Color.white.opacity(styleOpacity(1.0)))
                        .position(x: x, y: y + (isNorthbound ? 2.4 : -2.4))
                }
            }
        }
    }

    @ViewBuilder
    private func dockedAuraAndDoorBridges(
        effectiveColor: Color,
        x: CGFloat,
        y: CGFloat,
        platformEdgeX: CGFloat
    ) -> some View {
        if isAccented {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.primary.opacity(0.16))
                .frame(width: 12.6, height: 24.0)
                .position(x: x, y: y)
                .widgetAccentable()
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(effectiveColor.opacity(colorScheme == .dark ? 0.40 : 0.24))
                    .frame(width: 12.6, height: 24.0)
                    .position(x: x, y: y)

                Path { p in
                    let x1 = min(x, platformEdgeX)
                    let x2 = max(x, platformEdgeX)
                    for dy in [-5.5, 0.0, 5.5] {
                        p.move(to: CGPoint(x: x1, y: y + dy))
                        p.addLine(to: CGPoint(x: x2, y: y + dy))
                    }
                }
                .stroke(Color.white.opacity(styleOpacity(1.0)), style: StrokeStyle(lineWidth: 2.0, lineCap: .round))
            }
        }
    }

    // MARK: - Coordinate & Vector Path Math

    private static func resolvedLineBadge(for arrival: Arrival) -> String {
        (arrival.transitMethod == .line2 || arrival.routeLabel.contains("2")) ? "2" : "1"
    }

    private func plottedTrains(from arrivals: [Arrival], prefix: String) -> [PlottedTrain] {
        guard !arrivals.isEmpty else { return [] }
        let lead = arrivals[0]
        let leadMin = WidgetArrivalFormatting.minutesUntil(lead, relativeTo: entryDate, fetchedAt: fetchedAt)
        let leadTrain = PlottedTrain(
            id: "\(prefix)-lead",
            minutes: leadMin,
            tier: WidgetProximityTier(minutes: leadMin),
            color: lead.transitMethod?.lineColor ?? Color.soundlyRailTeal,
            lineBadge: Self.resolvedLineBadge(for: lead)
        )

        // Include first 'furtherAway' follow-up behind an 'atPlatform' or 'arrivingSoon' lead train
        // (drawn first so lead always layers cleanly on top).
        if leadTrain.tier != .furtherAway,
           let farFollowUp = arrivals.dropFirst().first(where: {
               WidgetProximityTier(
                   minutes: WidgetArrivalFormatting.minutesUntil($0, relativeTo: entryDate, fetchedAt: fetchedAt)
               ) == .furtherAway
           }) {
            let farMin = WidgetArrivalFormatting.minutesUntil(farFollowUp, relativeTo: entryDate, fetchedAt: fetchedAt)
            let farTrain = PlottedTrain(
                id: "\(prefix)-far",
                minutes: farMin,
                tier: .furtherAway,
                color: farFollowUp.transitMethod?.lineColor ?? Color.soundlyRailTeal,
                lineBadge: Self.resolvedLineBadge(for: farFollowUp)
            )
            return [farTrain, leadTrain]
        }

        return [leadTrain]
    }

    private func platformEdgeX(isNorthbound: Bool, width: CGFloat) -> CGFloat {
        if platformLayout == .centerIsland {
            let islandW: CGFloat = isSmall ? 9.5 : 11.0
            let ix = (width - islandW) / 2
            return isNorthbound ? ix : (ix + islandW)
        } else {
            let sideW: CGFloat = isSmall ? 5.0 : 5.8
            return isNorthbound ? (1.5 + sideW) : (width - 1.5 - sideW)
        }
    }

    private func railX(isLeft: Bool, y: CGFloat, width: CGFloat, height: CGFloat) -> CGFloat {
        let midY = height / 2
        let endLeftX = width * 0.36
        let endRightX = width * 0.64
        let midLeftX = platformLayout == .centerIsland ? width * 0.21 : width * 0.37
        let midRightX = platformLayout == .centerIsland ? width * 0.79 : width * 0.63

        if platformLayout == .sidePlatforms {
            return isLeft ? midLeftX : midRightX
        }

        let dist = abs(y - midY) / (height * 0.45)
        let bow = dist >= 1 ? 0 : 0.5 * (1 + cos(.pi * dist))
        return isLeft
            ? endLeftX + (midLeftX - endLeftX) * bow
            : endRightX + (midRightX - endRightX) * bow
    }

    private func trainY(minutes: Int, isNorthbound: Bool, height: CGFloat, platformHeight: CGFloat) -> CGFloat {
        let midY = height / 2
        let dir: CGFloat = isNorthbound ? 1 : -1
        let tier = WidgetProximityTier(minutes: minutes)

        switch tier {
        case .atPlatform:
            return midY
        case .arrivingSoon:
            let nearMin = (platformHeight / 2) + (isSmall ? 11 : (isCompactMedium ? 8 : 9))
            let nearMax = (platformHeight / 2) + (isSmall ? 24 : (isCompactMedium ? 15 : 18))
            let t = CGFloat(min(5, max(1, minutes)) - 1) / 4.0
            return midY + dir * (nearMin + t * (nearMax - nearMin))
        case .furtherAway:
            let farMin = (platformHeight / 2) + (isSmall ? 35 : (isCompactMedium ? 20 : 26))
            let farMax = (height / 2) - (isSmall ? 10 : 8)
            let t = CGFloat(min(18, max(6, minutes)) - 6) / 12.0
            let spanFloor: CGFloat = isCompactMedium ? 2 : 4
            return midY + dir * (farMin + t * max(spanFloor, farMax - farMin))
        }
    }

    private func railSegmentPath(isLeft: Bool, y1: CGFloat, y2: CGFloat, width: CGFloat, height: CGFloat) -> Path {
        Path { path in
            let steps = 16
            for i in 0...steps {
                let y = y1 + (y2 - y1) * CGFloat(i) / CGFloat(steps)
                let x = railX(isLeft: isLeft, y: y, width: width, height: height)
                if i == 0 {
                    path.move(to: CGPoint(x: x, y: y))
                } else {
                    path.addLine(to: CGPoint(x: x, y: y))
                }
            }
        }
    }

    private func nearApproachTiesPath(topSplitY: CGFloat, botSplitY: CGFloat, width: CGFloat, height: CGFloat) -> Path {
        Path { path in
            let count = isSmall ? 6 : 5
            for i in 1...count {
                let y = topSplitY + (botSplitY - topSplitY) * CGFloat(i) / CGFloat(count + 1)
                let lx = railX(isLeft: true, y: y, width: width, height: height)
                let rx = railX(isLeft: false, y: y, width: width, height: height)
                path.move(to: CGPoint(x: lx - 2.8, y: y))
                path.addLine(to: CGPoint(x: lx + 2.8, y: y))
                path.move(to: CGPoint(x: rx - 2.8, y: y))
                path.addLine(to: CGPoint(x: rx + 2.8, y: y))
            }
        }
    }

    private func railEndArrowsPath(width: CGFloat, height: CGFloat) -> Path {
        Path { path in
            let topX = railX(isLeft: true, y: 5, width: width, height: height)
            path.move(to: CGPoint(x: topX - 2.8, y: 8.0))
            path.addLine(to: CGPoint(x: topX, y: 3.5))
            path.addLine(to: CGPoint(x: topX + 2.8, y: 8.0))

            let botX = railX(isLeft: false, y: height - 5, width: width, height: height)
            path.move(to: CGPoint(x: botX - 2.8, y: height - 8.0))
            path.addLine(to: CGPoint(x: botX, y: height - 3.5))
            path.addLine(to: CGPoint(x: botX + 2.8, y: height - 8.0))
        }
    }

    private func dualHeadlightConesPath(
        x: CGFloat,
        lampOffset: CGFloat,
        outerFlare: CGFloat,
        innerFlare: CGFloat,
        lampY: CGFloat,
        coneEndY: CGFloat
    ) -> Path {
        Path { p in
            // Left headlight small cone
            let lx = x - lampOffset
            p.move(to: CGPoint(x: lx - 0.5, y: lampY))
            p.addLine(to: CGPoint(x: lx - outerFlare, y: coneEndY))
            p.addLine(to: CGPoint(x: lx + innerFlare, y: coneEndY))
            p.addLine(to: CGPoint(x: lx + 0.5, y: lampY))
            p.closeSubpath()

            // Right headlight small cone
            let rx = x + lampOffset
            p.move(to: CGPoint(x: rx - 0.5, y: lampY))
            p.addLine(to: CGPoint(x: rx - innerFlare, y: coneEndY))
            p.addLine(to: CGPoint(x: rx + outerFlare, y: coneEndY))
            p.addLine(to: CGPoint(x: rx + 0.5, y: lampY))
            p.closeSubpath()
        }
    }

    private func bulletTrainBodyPath(
        x: CGFloat,
        y: CGFloat,
        halfWidth hw: CGFloat,
        noseLength noseLen: CGFloat,
        tailLength tailLen: CGFloat,
        noseCurvePull: CGFloat,
        isNorthbound: Bool
    ) -> Path {
        Path { p in
            let dir: CGFloat = isNorthbound ? -1 : 1
            let noseTipY = y + dir * noseLen
            let shoulderY = y + dir * (noseLen * 0.14)
            let tailY = y - dir * tailLen
            let tailCorner: CGFloat = min(2.2, hw * 0.55)
            let tailBodyEndY = tailY + dir * tailCorner

            p.move(to: CGPoint(x: x - hw, y: tailBodyEndY))
            p.addLine(to: CGPoint(x: x - hw, y: shoulderY))
            p.addCurve(
                to: CGPoint(x: x, y: noseTipY),
                control1: CGPoint(x: x - hw, y: y + dir * (noseLen * noseCurvePull)),
                control2: CGPoint(x: x - hw * 0.36, y: noseTipY)
            )
            p.addCurve(
                to: CGPoint(x: x + hw, y: shoulderY),
                control1: CGPoint(x: x + hw * 0.36, y: noseTipY),
                control2: CGPoint(x: x + hw, y: y + dir * (noseLen * noseCurvePull))
            )
            p.addLine(to: CGPoint(x: x + hw, y: tailBodyEndY))
            p.addQuadCurve(
                to: CGPoint(x: x + hw - tailCorner, y: tailY),
                control: CGPoint(x: x + hw, y: tailY)
            )
            p.addLine(to: CGPoint(x: x - hw + tailCorner, y: tailY))
            p.addQuadCurve(
                to: CGPoint(x: x - hw, y: tailBodyEndY),
                control: CGPoint(x: x - hw, y: tailY)
            )
            p.closeSubpath()
        }
    }

    private func n700VisorPath(x: CGFloat, y: CGFloat, isNorthbound: Bool, scale: CGFloat) -> Path {
        Path { p in
            let dir: CGFloat = isNorthbound ? -1 : 1
            let baseY = y + dir * (2.6 * scale)
            let outerApexY = y + dir * (4.8 * scale)
            let innerApexY = y + dir * (3.2 * scale)
            let span = 2.5 * scale
            p.move(to: CGPoint(x: x - span, y: baseY))
            p.addQuadCurve(to: CGPoint(x: x + span, y: baseY), control: CGPoint(x: x, y: outerApexY))
            p.addQuadCurve(to: CGPoint(x: x - span, y: baseY), control: CGPoint(x: x, y: innerApexY))
            p.closeSubpath()
        }
    }

    private func deltaChevronPath(
        x: CGFloat,
        y: CGFloat,
        halfWidth hw: CGFloat,
        tipOffset: CGFloat,
        tailOffset: CGFloat,
        notchOffset: CGFloat?,
        isNorthbound: Bool
    ) -> Path {
        Path { p in
            let dir: CGFloat = isNorthbound ? -1 : 1
            let tipY = y + dir * tipOffset
            let tailY = y - dir * tailOffset
            p.move(to: CGPoint(x: x, y: tipY))
            p.addLine(to: CGPoint(x: x + hw, y: tailY))
            if let notchOffset {
                p.addLine(to: CGPoint(x: x, y: y - dir * notchOffset))
            }
            p.addLine(to: CGPoint(x: x - hw, y: tailY))
            p.closeSubpath()
        }
    }

    private func puckArrowPath(x: CGFloat, y: CGFloat, isNorthbound: Bool) -> Path {
        Path { p in
            let dir: CGFloat = isNorthbound ? -1 : 1
            p.move(to: CGPoint(x: x, y: y + dir * 1.6))
            p.addLine(to: CGPoint(x: x + 2.2, y: y - dir * 1.4))
            p.addLine(to: CGPoint(x: x - 2.2, y: y - dir * 1.4))
            p.closeSubpath()
        }
    }

    // MARK: - Style Palette

    private func styleOpacity(_ base: Double) -> Double {
        switch styleMode {
        case .live:
            return base
        case .mutedPreview:
            return base * 0.72
        case .nightClosed:
            return base * 0.55
        }
    }

    private var nearRailColor: Color {
        if styleMode == .nightClosed {
            return Color.purple.opacity(0.42)
        }
        return Color.soundlyRailTeal.opacity(styleOpacity(colorScheme == .dark ? 0.54 : 0.42))
    }

    private var farRailColor: Color {
        if styleMode == .nightClosed {
            return Color.purple.opacity(0.24)
        }
        return Color.soundlyRailTeal.opacity(styleOpacity(colorScheme == .dark ? 0.30 : 0.24))
    }

    private var tieColor: Color {
        if styleMode == .nightClosed {
            return Color.white.opacity(0.14)
        }
        return Color.soundlyRailTeal.opacity(styleOpacity(colorScheme == .dark ? 0.20 : 0.16))
    }

    private var arrowColor: Color {
        if styleMode == .nightClosed {
            return Color.purple.opacity(0.65)
        }
        return Color.soundlyRailTeal.opacity(styleOpacity(1.0))
    }

    private var islandCenterDotColor: Color {
        if styleMode == .nightClosed {
            return Color.soundlyIslandOrange.opacity(0.72)
        }
        return Color.soundlyIslandOrange.opacity(styleOpacity(1.0))
    }

    private var platformFillColor: Color {
        if styleMode == .nightClosed {
            return Color.white.opacity(0.10)
        }
        return colorScheme == .dark
            ? Color.white.opacity(styleOpacity(0.14))
            : Color.white.opacity(styleOpacity(0.88))
    }

    private var platformStrokeColor: Color {
        if styleMode == .nightClosed {
            return Color.purple.opacity(0.36)
        }
        return colorScheme == .dark
            ? Color.white.opacity(styleOpacity(0.26))
            : Color.soundlyRailTeal.opacity(styleOpacity(0.30))
    }

    private var ghostInteriorColor: Color {
        if styleMode == .nightClosed {
            return Color(red: 18.0 / 255.0, green: 11.0 / 255.0, blue: 40.0 / 255.0)
        }
        return colorScheme == .dark
            ? Color(red: 23.0 / 255.0, green: 34.0 / 255.0, blue: 37.0 / 255.0)
            : Color(red: 236.0 / 255.0, green: 243.0 / 255.0, blue: 244.0 / 255.0)
    }
}

enum WidgetArrivalFormatting {
    static func minutesUntil(_ arrival: Arrival, relativeTo entryDate: Date, fetchedAt: Date? = nil) -> Int {
        TabbedMeridianWidgetConfig.minutesUntilArrivalInWidget(
            arrival,
            at: entryDate,
            fetchedAt: fetchedAt ?? entryDate
        )
    }

    static func minutesText(for arrival: Arrival, relativeTo entryDate: Date, fetchedAt: Date? = nil) -> String {
        let minutes = minutesUntil(arrival, relativeTo: entryDate, fetchedAt: fetchedAt)
        return minutes == 0 ? "Now" : "\(minutes)m"
    }

    static func compactHeadsign(_ headsign: String) -> String {
        let trimmed = headsign.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.contains("lynnwood") {
            return "Lynnwood"
        }
        if lower.contains("federal way") {
            return "Federal Way"
        }
        if lower.contains("redmond") && !lower.contains("tech") {
            return "Redmond"
        }
        if lower.contains("angle lake") {
            return "Angle Lake"
        }
        if lower.contains("northgate") {
            return "Northgate"
        }
        return TransitActivityAttributes.compactStationTitle(trimmed)
    }

    static func uniqueCompactHeadsigns(from arrivals: [Arrival]) -> [String] {
        arrivals.prefix(visibleWidgetArrivalLimit).reduce(into: [String]()) { result, arrival in
            let compact = compactHeadsign(arrival.tripHeadsign)
            if !result.contains(compact) {
                result.append(compact)
            }
        }
    }
}

extension Color {
    static var soundlyRailTeal: Color {
        Color(UIColor { traitCollection in
            if traitCollection.userInterfaceStyle == .dark {
                return UIColor(red: 25.0 / 255.0, green: 167.0 / 255.0, blue: 179.0 / 255.0, alpha: 1.0)
            } else {
                return UIColor(red: 10.0 / 255.0, green: 124.0 / 255.0, blue: 134.0 / 255.0, alpha: 1.0)
            }
        })
    }

    /// Darker burnt transit orange for the central dot inside Center Island Platforms.
    static var soundlyIslandOrange: Color {
        Color(UIColor { traitCollection in
            if traitCollection.userInterfaceStyle == .dark {
                return UIColor(red: 217.0 / 255.0, green: 102.0 / 255.0, blue: 20.0 / 255.0, alpha: 1.0)
            } else {
                return UIColor(red: 194.0 / 255.0, green: 84.0 / 255.0, blue: 12.0 / 255.0, alpha: 1.0)
            }
        })
    }

    /// Warm-ivory headlight beam color for Option B (Aero N700) that pops on both Light & Dark surfaces.
    static var soundlyWarmBeam: Color {
        Color(UIColor { traitCollection in
            if traitCollection.userInterfaceStyle == .dark {
                return UIColor(red: 255.0 / 255.0, green: 244.0 / 255.0, blue: 184.0 / 255.0, alpha: 1.0)
            } else {
                return UIColor(red: 255.0 / 255.0, green: 224.0 / 255.0, blue: 102.0 / 255.0, alpha: 1.0)
            }
        })
    }

    static var soundlyCabVisor: Color {
        Color(UIColor { traitCollection in
            if traitCollection.userInterfaceStyle == .dark {
                return UIColor(red: 11.0 / 255.0, green: 20.0 / 255.0, blue: 23.0 / 255.0, alpha: 1.0)
            } else {
                return UIColor(red: 22.0 / 255.0, green: 36.0 / 255.0, blue: 41.0 / 255.0, alpha: 1.0)
            }
        })
    }
}

extension TransitMethod {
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
            return Color.soundlyRailTeal
        }
    }
}

struct WidgetNightSkyBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 10.0 / 255.0, green: 8.0 / 255.0, blue: 32.0 / 255.0),
                    Color(red: 28.0 / 255.0, green: 14.0 / 255.0, blue: 50.0 / 255.0)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            
            GeometryReader { geometry in
                Path { path in
                    let stars = [
                        CGPoint(x: 0.15, y: 0.2),
                        CGPoint(x: 0.85, y: 0.15),
                        CGPoint(x: 0.45, y: 0.4),
                        CGPoint(x: 0.72, y: 0.75),
                        CGPoint(x: 0.28, y: 0.8)
                    ]
                    for star in stars {
                        let x = star.x * geometry.size.width
                        let y = star.y * geometry.size.height
                        path.addEllipse(in: CGRect(x: x, y: y, width: 2, height: 2))
                    }
                }
                .fill(Color.white.opacity(0.65))
            }
        }
    }
}

struct TransitLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: TransitActivityAttributes.self) { context in
            LockScreenActivityView(context: context)
        } dynamicIsland: { context in
            let accent = Self.lineColor(for: context.attributes.lineName)
            let badgeNum = Self.shortLineBadge(for: context.attributes.lineName)
            let rangeStart = min(context.state.trackingStartDate, context.state.arrivalDate.addingTimeInterval(-30))
            let rangeEnd = max(rangeStart.addingTimeInterval(1), context.state.arrivalDate)

            return DynamicIsland {
                // Top-left slot beside TrueDepth camera (~92pt wide): keep strictly to the line capsule
                // so nothing collides with the physical camera cutout or top-left capsule curve.
                DynamicIslandExpandedRegion(.leading) {
                    Text(context.attributes.lineName)
                        .font(.system(size: 12, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(accent, in: Capsule())
                        .padding(.leading, 4)
                        .padding(.top, 2)
                }

                // Top-right slot beside TrueDepth camera (~92pt wide): single-line bounded countdown
                // so digits stay right-aligned and clear of the top-right capsule curve.
                DynamicIslandExpandedRegion(.trailing) {
                    Self.countdownView(
                        arrivalDate: context.state.arrivalDate,
                        referenceDate: .now,
                        minimumRemainingSeconds: context.state.effectiveMinimumRemainingSeconds(at: .now),
                        isConfirmedUpstream: context.state.isConfirmedUpstream(
                            at: .now,
                            boardingStation: context.attributes.stationName
                        ),
                        accent: accent,
                        font: .system(size: 19, weight: .black, design: .rounded),
                        maxWidth: 80
                    )
                    .padding(.trailing, 4)
                    .padding(.top, 2)
                }

                // Full-width region below TrueDepth camera (~330pt wide): hosts Origin -> Destination,
                // status badge, clean rail progress bar (without ProgressView(timerInterval:)'s extra
                // system timer text), and live approach + schedule summary.
                DynamicIslandExpandedRegion(.bottom) {
                    TimelineView(.periodic(from: .now, by: 10)) { timeline in
                        let progress = Self.clampedProgress(
                            at: timeline.date,
                            start: rangeStart,
                            end: rangeEnd
                        )

                        VStack(alignment: .leading, spacing: 7) {
                            HStack(alignment: .center, spacing: 8) {
                                Text("\(context.attributes.stationName) → \(context.attributes.destinationName)")
                                    .font(.system(size: 15, weight: .bold, design: .rounded))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.76)
                                    .allowsTightening(true)
                                    .layoutPriority(1)

                                Spacer(minLength: 6)

                                LiveActivityStatusBadge(
                                    status: context.state.status,
                                    font: .caption2
                                )
                            }

                            LiveActivityRailProgressBar(progress: progress, accent: accent)

                            HStack(spacing: 5) {
                                Image(systemName: "tram.fill")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(accent)

                                Text(
                                    context.state.liveApproachStatus(
                                        at: timeline.date,
                                        boardingStation: context.attributes.stationName
                                    )
                                )
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.88))
                                .lineLimit(1)
                                .minimumScaleFactor(0.80)
                                .allowsTightening(true)
                                .layoutPriority(1)
                                .contentTransition(.interpolate)

                                Spacer(minLength: 6)

                                Text(Self.expandedScheduleSummaryText(context: context))
                                    .font(.caption2.weight(.bold))
                                    .monospacedDigit()
                                    .foregroundStyle(.white.opacity(0.90))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        }
                        .padding(.top, 2)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 6)
                    }
                }
            } compactLeading: {
                HStack(spacing: 5) {
                    Text(badgeNum)
                        .font(.system(size: 11, weight: .black, design: .rounded))
                        .foregroundStyle(.white)
                        .frame(width: 18, height: 18)
                        .background(accent, in: Circle())

                    Text(context.attributes.shortStationName)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                        .allowsTightening(true)
                }
            } compactTrailing: {
                Self.countdownView(
                    arrivalDate: context.state.arrivalDate,
                    referenceDate: .now,
                    minimumRemainingSeconds: context.state.effectiveMinimumRemainingSeconds(at: .now),
                    isConfirmedUpstream: context.state.isConfirmedUpstream(
                        at: .now,
                        boardingStation: context.attributes.stationName
                    ),
                    accent: accent,
                    font: .caption.weight(.heavy),
                    maxWidth: 46
                )
            } minimal: {
                ProgressView(
                    timerInterval: rangeStart...rangeEnd,
                    countsDown: true,
                    label: { EmptyView() },
                    currentValueLabel: {
                        Text(badgeNum)
                            .font(.system(size: 10, weight: .black, design: .rounded))
                            .foregroundStyle(.white)
                    }
                )
                .progressViewStyle(.circular)
                .tint(accent)
            }
            .keylineTint(accent)
        }
    }

    @ViewBuilder
    fileprivate static func countdownView(
        arrivalDate: Date,
        referenceDate: Date = .now,
        minimumRemainingSeconds: Int = 0,
        isConfirmedUpstream: Bool = false,
        accent: Color,
        font: Font,
        maxWidth: CGFloat
    ) -> some View {
        let floorSec = max(0, minimumRemainingSeconds)
        let remaining = arrivalDate.timeIntervalSince(referenceDate)

        if floorSec > 0 && remaining > 0 && remaining <= TimeInterval(floorSec + 12) {
            // Lock visually at the hard stage floor while foreground telemetry is fresh so SpringBoard's
            // 1 Hz timer never dips below the physical threshold between live polls.
            Text(TransitActivityAttributes.ContentState.formattedFloorCountdown(seconds: floorSec))
                .font(font.monospacedDigit())
                .foregroundStyle(accent)
                .multilineTextAlignment(.trailing)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
                .frame(maxWidth: maxWidth, alignment: .trailing)
        } else if remaining <= 5 {
            Text(isConfirmedUpstream ? "<1m" : "Now")
                .font(font)
                .foregroundStyle(accent)
                .lineLimit(1)
                .frame(maxWidth: maxWidth, alignment: .trailing)
        } else {
            Text(
                timerInterval: referenceDate...arrivalDate,
                countsDown: true,
                showsHours: remaining >= 3600
            )
            .font(font.monospacedDigit())
            .foregroundStyle(accent)
            .multilineTextAlignment(.trailing)
            .lineLimit(1)
            .minimumScaleFactor(0.72)
            .frame(maxWidth: maxWidth, alignment: .trailing)
        }
    }

    fileprivate static func clampedProgress(at now: Date, start: Date, end: Date) -> CGFloat {
        let total = max(1, end.timeIntervalSince(start))
        let elapsed = now.timeIntervalSince(start)
        return CGFloat(min(1.0, max(0.08, elapsed / total)))
    }

    fileprivate static func lineColor(for lineName: String) -> Color {
        if lineName.contains("2") || lineName.contains("2 Line") {
            return Color(red: 0.0 / 255.0, green: 162.0 / 255.0, blue: 232.0 / 255.0)
        }
        return Color(red: 46.0 / 255.0, green: 184.0 / 255.0, blue: 62.0 / 255.0)
    }

    fileprivate static func shortLineBadge(for lineName: String) -> String {
        if lineName.contains("2") {
            return "2"
        }
        return "1"
    }

    fileprivate static func secondaryETAText(context: ActivityViewContext<TransitActivityAttributes>) -> String {
        if let rideMinutes = context.attributes.rideMinutes, rideMinutes > 0 {
            let destDate = context.state.arrivalDate.addingTimeInterval(Double(rideMinutes * 60))
            return "ETA \(destDate.formatted(date: .omitted, time: .shortened))"
        }
        return context.state.arrivalDate.formatted(date: .omitted, time: .shortened)
    }

    fileprivate static func expandedScheduleSummaryText(context: ActivityViewContext<TransitActivityAttributes>) -> String {
        let boardText = context.state.arrivalDate.formatted(date: .omitted, time: .shortened)
        if let rideMinutes = context.attributes.rideMinutes, rideMinutes > 0 {
            let destDate = context.state.arrivalDate.addingTimeInterval(Double(rideMinutes * 60))
            let etaText = destDate.formatted(date: .omitted, time: .shortened)
            return "\(boardText) · ETA \(etaText)"
        }
        return "Board \(boardText)"
    }
}

private struct LiveActivityStatusBadge: View {
    let status: String
    let font: Font

    private var normalizedLower: String {
        status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    var body: some View {
        if normalizedLower == "scheduled" {
            HStack(spacing: 3.5) {
                Image(systemName: "clock")
                    .font(.system(size: 9, weight: .semibold))
                Text("Scheduled")
                    .font(font.weight(.semibold))
            }
            .foregroundStyle(.white.opacity(0.68))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
        } else if normalizedLower == "delayed" || normalizedLower == "late" || normalizedLower == "canceled" {
            HStack(spacing: 4) {
                Circle()
                    .fill(Color.orange)
                    .frame(width: 6, height: 6)
                Text(status)
                    .font(font.weight(.semibold))
            }
            .foregroundStyle(.orange)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
        } else {
            HStack(spacing: 4) {
                Circle()
                    .fill(Color.green)
                    .frame(width: 6, height: 6)
                Text(status)
                    .font(font.weight(.semibold))
            }
            .foregroundStyle(.green)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
        }
    }
}

private struct LiveActivityRailProgressBar: View {
    let progress: CGFloat
    let accent: Color

    var body: some View {
        GeometryReader { geo in
            let width = max(12, geo.size.width)
            let fillWidth = min(width, max(10, width * progress))

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.white.opacity(0.16))
                    .frame(height: 4.5)

                Capsule()
                    .fill(accent)
                    .frame(width: fillWidth, height: 4.5)

                Circle()
                    .fill(accent)
                    .frame(width: 7.5, height: 7.5)
                    .overlay(
                        Circle()
                            .strokeBorder(Color.white, lineWidth: 1.5)
                    )
                    .offset(x: max(0, min(width - 7.5, fillWidth - 5.5)))
            }
            .frame(maxHeight: .infinity, alignment: .center)
        }
        .frame(height: 8)
    }
}

struct LockScreenActivityView: View {
    let context: ActivityViewContext<TransitActivityAttributes>

    var body: some View {
        let accent = TransitLiveActivityWidget.lineColor(for: context.attributes.lineName)
        let rangeStart = min(context.state.trackingStartDate, context.state.arrivalDate.addingTimeInterval(-30))
        let rangeEnd = max(rangeStart.addingTimeInterval(1), context.state.arrivalDate)

        TimelineView(.periodic(from: .now, by: 10)) { timeline in
            let progress = TransitLiveActivityWidget.clampedProgress(
                at: timeline.date,
                start: rangeStart,
                end: rangeEnd
            )

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Text(context.attributes.lineName)
                                .font(.system(size: 11, weight: .heavy, design: .rounded))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(accent, in: Capsule())

                            LiveActivityStatusBadge(
                                status: context.state.status,
                                font: .caption
                            )
                        }

                        Text("\(context.attributes.stationName) → \(context.attributes.destinationName)")
                            .font(.headline.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                            .allowsTightening(true)
                    }
                    .layoutPriority(1)

                    Spacer(minLength: 8)

                    VStack(alignment: .trailing, spacing: 2) {
                        TransitLiveActivityWidget.countdownView(
                            arrivalDate: context.state.arrivalDate,
                            referenceDate: timeline.date,
                            minimumRemainingSeconds: context.state.effectiveMinimumRemainingSeconds(at: timeline.date),
                            isConfirmedUpstream: context.state.isConfirmedUpstream(
                                at: timeline.date,
                                boardingStation: context.attributes.stationName
                            ),
                            accent: accent,
                            font: .system(size: 21, weight: .black, design: .rounded),
                            maxWidth: 88
                        )

                        Text(TransitLiveActivityWidget.secondaryETAText(context: context))
                            .font(.caption2.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.68))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }

                LiveActivityRailProgressBar(progress: progress, accent: accent)

                HStack(spacing: 6) {
                    Image(systemName: "tram.fill")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(accent)

                    Text(
                        context.state.liveApproachStatus(
                            at: timeline.date,
                            boardingStation: context.attributes.stationName
                        )
                    )
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.86))
                    .lineLimit(1)
                    .minimumScaleFactor(0.80)
                    .allowsTightening(true)
                    .layoutPriority(1)

                    Spacer(minLength: 6)

                    Text("Board \(context.state.arrivalDate.formatted(date: .omitted, time: .shortened))")
                        .font(.caption.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(16)
            .activityBackgroundTint(Color(red: 12.0 / 255.0, green: 14.0 / 255.0, blue: 19.0 / 255.0).opacity(0.92))
            .activitySystemActionForegroundColor(.white)
        }
    }
}

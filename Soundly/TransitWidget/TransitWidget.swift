//
//  TransitWidget.swift
//  TransitWidget
//
//  Created by Marcus Curry on 3/18/26.
//

import WidgetKit
import SwiftUI
import ActivityKit

private let visibleWidgetArrivalLimit = 3
private let widgetLoadedRefreshInterval: TimeInterval = 5 * 60
private let widgetErrorRefreshInterval: TimeInterval = 2 * 60
private let widgetNeedsSelectionRefreshInterval: TimeInterval = 15 * 60
private let widgetLockedProRefreshInterval: TimeInterval = 60 * 60

@main
struct TransitWidgetBundle: WidgetBundle {
    var body: some Widget {
        TransitWidget()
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
    }
}

struct Provider: TimelineProvider {
    private let api = TransitAPI()

    func placeholder(in context: Context) -> TransitWidgetEntry {
        TransitWidgetEntry.placeholder
    }

    func getSnapshot(in context: Context, completion: @escaping (TransitWidgetEntry) -> Void) {
        completion(TransitWidgetEntry.placeholder)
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

        guard ProAccessRules.isProEnabled(in: defaults) else {
            let entry = TransitWidgetEntry(
                date: .now,
                fetchedAt: .now,
                state: .lockedPro,
                stopName: "Soundly Pro",
                arrivals: [],
                selectedMethod: method,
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
                message: "Open Soundly and choose a location."
            )
            completion(Provider.timeline(from: entry, refreshInterval: widgetNeedsSelectionRefreshInterval))
            return
        }

        Task {
            do {
                let arrivals = try await fetchArrivals(stopIDs: stopIDs, method: method)
                let isClosed = method.isCurrentlyClosedForNight
                let entry = TransitWidgetEntry(
                    date: .now,
                    fetchedAt: .now,
                    state: isClosed ? .closed : (arrivals.isEmpty ? .empty : .loaded),
                    stopName: stopName,
                    arrivals: Provider.visibleArrivalsByDirection(from: arrivals),
                    selectedMethod: method,
                    message: isClosed
                        ? "Service closed for the night. Resumes at \(method.serviceResumeTimeText)."
                        : (arrivals.isEmpty ? "No matching trains in the next hour." : nil)
                )
                completion(Provider.timeline(from: entry, refreshInterval: isClosed ? widgetNeedsSelectionRefreshInterval : widgetLoadedRefreshInterval))
            } catch {
                let entry = TransitWidgetEntry(
                    date: .now,
                    fetchedAt: .now,
                    state: .error,
                    stopName: stopName,
                    arrivals: [],
                    selectedMethod: method,
                    message: error.localizedDescription
                )
                completion(Provider.timeline(from: entry, refreshInterval: widgetErrorRefreshInterval))
            }
        }
    }

    private static func timeline(from entry: TransitWidgetEntry, refreshInterval: TimeInterval) -> Timeline<TransitWidgetEntry> {
        let startDate = Date()
        let entryCount = max(1, Int(refreshInterval / 60))
        let entries = (0..<entryCount).map { offset in
            TransitWidgetEntry(
                date: startDate.addingTimeInterval(TimeInterval(offset) * 60),
                fetchedAt: entry.fetchedAt,
                state: entry.state,
                stopName: entry.stopName,
                arrivals: entry.arrivals,
                selectedMethod: entry.selectedMethod,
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
            ]
        }

        return stopID.isEmpty ? [] : [stopID]
    }

    private static func visibleArrivalsByDirection(from arrivals: [Arrival]) -> [Arrival] {
        let primaryArrivals = arrivals
            .filter { $0.routeDirection == .primary }
            .prefix(visibleWidgetArrivalLimit)
        let secondaryArrivals = arrivals
            .filter { $0.routeDirection == .secondary }
            .prefix(visibleWidgetArrivalLimit)
        let unknownArrivals = arrivals
            .filter { $0.routeDirection == .unknown }
            .prefix(visibleWidgetArrivalLimit)

        return (Array(primaryArrivals) + Array(secondaryArrivals) + Array(unknownArrivals))
            .sorted { $0.effectiveArrivalDate < $1.effectiveArrivalDate }
    }

    private func fetchArrivals(stopIDs: [String], method: TransitMethod) async throws -> [Arrival] {
        try await withThrowingTaskGroup(of: [Arrival].self) { group in
            for stopID in stopIDs {
                group.addTask {
                    try await api.fetchArrivals(stopID: stopID, method: method)
                }
            }

            var arrivals: [Arrival] = []
            for try await stopArrivals in group {
                arrivals.append(contentsOf: stopArrivals)
            }

            return arrivals.sorted { $0.effectiveArrivalDate < $1.effectiveArrivalDate }
        }
    }
}

struct TransitWidgetEntry: TimelineEntry {
    let date: Date
    let fetchedAt: Date
    let state: WidgetState
    let stopName: String
    let arrivals: [Arrival]
    let selectedMethod: TransitMethod
    let message: String?

    static let placeholder = TransitWidgetEntry(
        date: .now,
        fetchedAt: .now,
        state: .loaded,
        stopName: "Westlake Station",
        arrivals: [
            Arrival(
                routeShortName: "1 Line",
                tripHeadsign: "Federal Way Downtown",
                scheduledArrivalTimeMs: Int64(Date().addingTimeInterval(3 * 60).timeIntervalSince1970 * 1_000),
                predictedArrivalTimeMs: Int64(Date().addingTimeInterval(2 * 60).timeIntervalSince1970 * 1_000),
                status: "On time"
            ),
            Arrival(
                routeShortName: "1 Line",
                tripHeadsign: "Lynnwood City Center",
                scheduledArrivalTimeMs: Int64(Date().addingTimeInterval(8 * 60).timeIntervalSince1970 * 1_000),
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

struct TransitWidgetEntryView: View {
    @Environment(\.widgetFamily) private var widgetFamily

    var entry: Provider.Entry

    var body: some View {
        ZStack {
            HStack(spacing: widgetFamily == .systemSmall ? 18 : 32) {
                WidgetTrackView()
                WidgetTrackView()
            }
            .padding(.horizontal, widgetFamily == .systemSmall ? 10 : 24)
            .opacity(entry.state == .closed ? 0.08 : (entry.state == .lockedPro ? 0.32 : 0.72))

            VStack(alignment: .leading, spacing: widgetFamily == .systemSmall ? 8 : 12) {
                VStack(alignment: .leading, spacing: 3) {
                    if entry.state == .lockedPro {
                        HStack(spacing: 6) {
                            Image(systemName: "lock.fill")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.tint)
                            Text("SOUNDLY PRO")
                                .font(.caption2.weight(.heavy))
                                .foregroundStyle(.tint)
                        }
                    } else {
                        Text("Nearest trains")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(entry.state == .closed ? .white.opacity(0.6) : .secondary)
                    }

                    Text(entry.state == .lockedPro ? (widgetFamily == .systemSmall ? "Unlock Widget" : "Unlock Home Screen Widgets") : entry.stopName)
                        .font(widgetFamily == .systemSmall ? .headline : .title3.weight(.bold))
                        .lineLimit(2)
                        .minimumScaleFactor(0.82)
                        .foregroundStyle(entry.state == .closed ? .white : .primary)
                }

                Spacer(minLength: 2)

                switch entry.state {
                case .loaded:
                    if widgetFamily == .systemMedium {
                        HStack(spacing: 12) {
                            WidgetDirectionView(title: entry.selectedMethod.primaryDirectionTitle, arrivals: primaryDirectionArrivals, entryDate: entry.date)
                            WidgetDirectionView(title: entry.selectedMethod.secondaryDirectionTitle, arrivals: secondaryDirectionArrivals, entryDate: entry.date)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            WidgetDirectionView(title: entry.selectedMethod.primaryDirectionTitle, arrivals: primaryDirectionArrivals, entryDate: entry.date)
                            WidgetDirectionView(title: entry.selectedMethod.secondaryDirectionTitle, arrivals: secondaryDirectionArrivals, entryDate: entry.date)
                        }
                    }
                case .lockedPro:
                    Text(widgetFamily == .systemSmall ? "Upgrade for live Link countdowns." : "See live 1 Line & 2 Line countdowns right from your Home Screen.")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(widgetFamily == .systemSmall ? 3 : 2)
                        .minimumScaleFactor(0.85)
                case .closed:
                    HStack(spacing: 12) {
                        Image(systemName: "moon.stars.fill")
                            .font(.system(size: widgetFamily == .systemSmall ? 28 : 34))
                            .foregroundStyle(
                                LinearGradient(
                                    colors: [.purple, .indigo],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .shadow(color: .purple.opacity(0.8), radius: 6, x: 0, y: 0)
                            .frame(width: widgetFamily == .systemSmall ? 40 : 48)
                        
                        VStack(alignment: .leading, spacing: widgetFamily == .systemSmall ? 2 : 4) {
                            Text("Closed for the Night")
                                .font(widgetFamily == .systemSmall ? .subheadline.bold() : .headline)
                                .foregroundStyle(.white)
                            
                            Text("Resumes at \(entry.selectedMethod.serviceResumeTimeText)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.purple)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(Color.purple.opacity(0.15), in: Capsule())
                                .overlay(
                                    Capsule()
                                        .strokeBorder(Color.purple.opacity(0.3), lineWidth: 1)
                                )
                        }
                    }
                    .padding(.vertical, 2)

                case .empty, .error, .needsSelection:
                    Text(entry.message ?? "No data available.")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(entry.state == .closed ? .white.opacity(0.7) : .secondary)
                        .lineLimit(3)
                        .minimumScaleFactor(0.82)
                }

                if entry.state == .lockedPro {
                    HStack(spacing: 4) {
                        Text("Tap to upgrade")
                        Image(systemName: "arrow.up.right")
                    }
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.tint)
                    .lineLimit(1)
                } else {
                    Text("Updated \(entry.fetchedAt.formatted(date: .omitted, time: .shortened))")
                        .font(.caption2)
                        .foregroundStyle(entry.state == .closed ? .white.opacity(0.5) : .secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .padding(widgetFamily == .systemSmall ? 14 : 18)
        }
        .widgetURL(entry.state == .lockedPro ? ProDeepLink.paywallURL : nil)
        .containerBackground(for: .widget) {
            if entry.state == .closed {
                WidgetNightSkyBackground()
            } else {
                LinearGradient(
                    colors: [
                        Color(.secondarySystemBackground),
                        Color.accentColor.opacity(0.18),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        }
    }

    private var primaryDirectionArrivals: [Arrival] {
        entry.arrivals.filter { $0.routeDirection == .primary }
    }

    private var secondaryDirectionArrivals: [Arrival] {
        entry.arrivals.filter { $0.routeDirection == .secondary }
    }
}

private struct WidgetDirectionView: View {
    @Environment(\.widgetFamily) private var widgetFamily

    let title: String
    let arrivals: [Arrival]
    let entryDate: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)

            if arrivals.isEmpty {
                Text("No trains")
                    .font(timeFont)
                    .lineLimit(1)
                    .minimumScaleFactor(0.68)
            } else {
                HStack(spacing: 4) {
                    ForEach(Array(arrivals.prefix(visibleWidgetArrivalLimit).enumerated()), id: \.offset) { index, arrival in
                        Text(widgetMinutesText(for: arrival))
                            .font(timeFont)
                            .foregroundStyle(arrival.transitMethod?.lineColor ?? Color.secondary)
                            .contentTransition(.numericText())
                            .animation(.smooth(duration: 0.25), value: widgetMinutesText(for: arrival))
                            .lineLimit(1)

                        if index < min(arrivals.count, visibleWidgetArrivalLimit) - 1 {
                            Text(",")
                                .font(timeFont)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.68)
            }

            Text(destinationText)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var timeFont: Font {
        .system(size: widgetFamily == .systemSmall ? 17 : 22, weight: .bold, design: .rounded)
    }

    private func widgetMinutesText(for arrival: Arrival) -> String {
        let minutes = max(0, Int((arrival.effectiveArrivalDate.timeIntervalSince(entryDate) / 60).rounded()))
        return minutes == 0 ? "Now" : "\(minutes)m"
    }

    private var destinationText: String {
        guard let firstArrival = arrivals.first else {
            return "next hour"
        }

        return "to \(firstArrival.tripHeadsign)"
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

private struct WidgetTrackView: View {
    var body: some View {
        ZStack {
            HStack(spacing: 14) {
                Capsule()
                    .fill(.white.opacity(0.82))
                    .frame(width: 4)
                Capsule()
                    .fill(.white.opacity(0.82))
                    .frame(width: 4)
            }

            VStack(spacing: 10) {
                ForEach(0..<10, id: \.self) { _ in
                    Capsule()
                        .fill(.white.opacity(0.36))
                        .frame(width: 32, height: 3)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct WidgetNightSkyBackground: View {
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
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        Image(systemName: "tram.fill")
                            .foregroundStyle(lineColor(for: context.attributes.lineName))
                        Text(context.attributes.lineName)
                            .font(.headline)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.arrivalDate, style: .timer)
                        .multilineTextAlignment(.trailing)
                        .font(.title2.bold().monospacedDigit())
                        .foregroundStyle(lineColor(for: context.attributes.lineName))
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Text("\(context.attributes.stationName) ➔ \(context.attributes.destinationName)")
                            .font(.subheadline.bold())
                            .lineLimit(1)
                        Spacer()
                        Text(context.state.status)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            } compactLeading: {
                Image(systemName: "tram.fill")
                    .foregroundStyle(lineColor(for: context.attributes.lineName))
            } compactTrailing: {
                Text(context.state.arrivalDate, style: .timer)
                    .font(.caption.bold().monospacedDigit())
                    .foregroundStyle(lineColor(for: context.attributes.lineName))
            } minimal: {
                Image(systemName: "tram.fill")
                    .foregroundStyle(lineColor(for: context.attributes.lineName))
            }
        }
    }

    private func lineColor(for lineName: String) -> Color {
        if lineName.contains("1") || lineName.contains("1 Line") {
            return Color(red: 67.0 / 255.0, green: 174.0 / 255.0, blue: 43.0 / 255.0)
        } else if lineName.contains("2") || lineName.contains("2 Line") {
            return Color(red: 0.0 / 255.0, green: 160.0 / 255.0, blue: 223.0 / 255.0)
        }
        return Color.accentColor
    }
}

struct LockScreenActivityView: View {
    let context: ActivityViewContext<TransitActivityAttributes>

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "tram.fill")
                        .foregroundStyle(lineColor(for: context.attributes.lineName))
                    Text(context.attributes.lineName)
                        .font(.caption.bold())
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(lineColor(for: context.attributes.lineName).opacity(0.12), in: Capsule())
                
                Spacer()
                
                Text(context.state.status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(context.attributes.stationName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("To \(context.attributes.destinationName)")
                        .font(.headline.bold())
                }
                
                Spacer()
                
                VStack(alignment: .trailing, spacing: 2) {
                    Text(context.state.arrivalDate, style: .timer)
                        .font(.title2.bold().monospacedDigit())
                        .foregroundStyle(lineColor(for: context.attributes.lineName))
                    Text("until arrival")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding()
    }
    
    private func lineColor(for lineName: String) -> Color {
        if lineName.contains("1") || lineName.contains("1 Line") {
            return Color(red: 67.0 / 255.0, green: 174.0 / 255.0, blue: 43.0 / 255.0)
        } else if lineName.contains("2") || lineName.contains("2 Line") {
            return Color(red: 0.0 / 255.0, green: 160.0 / 255.0, blue: 223.0 / 255.0)
        }
        return Color.accentColor
    }
}

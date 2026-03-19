//
//  TransitWidget.swift
//  TransitWidget
//
//  Created by Marcus Curry on 3/18/26.
//

import WidgetKit
import SwiftUI

// TODO: Define WidgetConfiguration with StaticConfiguration or AppIntentConfiguration
// TODO: Implement TimelineProvider (getTimeline, getSnapshot, placeholder)
// TODO: In getTimeline: read stopId from App Group UserDefaults
// TODO: In getTimeline: URLSession fetch from OneBusAway or Cloud Function
// TODO: Filter arrivals to Link routes (shortName "1" and "2")
// TODO: Build Timeline with entries, policy .after(nextUpdate) for 2-5 min refresh
// TODO: SwiftUI view: list next 3-5 trains with "X min" format
// TODO: Handle no station selected, network error, empty arrivals

@main
struct TransitWidgetBundle: WidgetBundle {
    var body: some Widget {
        TransitWidget()
    }
}

// TODO: Replace with real implementation
struct TransitWidget: Widget {
    let kind: String = "TransitWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: Provider()) { _ in
            Text("Soundly")
        }
        .configurationDisplayName("Transit")
        .description("Shows next Link trains.")
    }
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> SimpleEntry { SimpleEntry(date: .now) }
    func getSnapshot(in context: Context, completion: @escaping (SimpleEntry) -> Void) { completion(SimpleEntry(date: .now)) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<SimpleEntry>) -> Void) { completion(Timeline(entries: [SimpleEntry(date: .now)], policy: .after(.now.addingTimeInterval(60)))) }
}

struct SimpleEntry: TimelineEntry {
    let date: Date
}

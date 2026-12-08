//
//  AppAnalytics.swift
//  Soundly
//

import Foundation
#if canImport(FirebaseAnalytics)
import FirebaseAnalytics
#endif

/// Privacy-conscious analytics wrapper (no PII or identity-linked fields).
enum AppAnalytics {
    static func logStationSelected(
        stationID: String,
        stationName: String,
        method: TransitMethod,
        source: String
    ) {
        log("station_selected", parameters: [
            "station_id": stationID,
            "station_name": stationName,
            "method": method.rawValue,
            "source": source,
        ])
    }

    static func logStopSearch(queryLength: Int, resultCount: Int, method: TransitMethod) {
        let eventName = resultCount == 0 ? "stop_search_no_results" : "stop_search"
        log(eventName, parameters: [
            "query_length": queryLength,
            "result_count": resultCount,
            "method": method.rawValue,
        ])
    }

    static func logWidgetConfigured(stationName: String, method: TransitMethod) {
        log("widget_configured", parameters: [
            "station_name": stationName,
            "method": method.rawValue,
        ])
    }

    static func logAuthEvent(_ action: String) {
        log("auth_event", parameters: [
            "action": action,
        ])
    }

    static func logPaywallViewed(trigger: String) {
        log("paywall_viewed", parameters: [
            "trigger": trigger,
        ])
    }

    static func logProPurchaseCompleted(productID: String) {
        log("pro_purchase_completed", parameters: [
            "product_id": productID,
        ])
    }

    static func logProRestored(plan: String) {
        log("pro_restored", parameters: [
            "plan": plan,
        ])
    }

    static func logFeedbackSubmitted(
        category: String,
        entryPoint: String,
        accuracyRating: String? = nil
    ) {
        var params: [String: Any] = [
            "category": category,
            "entry_point": entryPoint,
        ]
        if let accuracyRating {
            params["accuracy_rating"] = accuracyRating
        }
        log("feedback_submitted", parameters: params)
    }

    private static func log(_ name: String, parameters: [String: Any]) {
        #if canImport(FirebaseAnalytics)
        Analytics.logEvent(name, parameters: parameters)
        #endif
    }
}

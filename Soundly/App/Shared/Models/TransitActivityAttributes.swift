import ActivityKit
import Foundation

nonisolated struct TransitActivityAttributes: ActivityAttributes {
    public nonisolated struct ContentState: Codable, Hashable {
        // Dynamic data that changes during the activity
        var arrivalDate: Date
        var status: String
    }

    // Static data that doesn't change
    var stationName: String
    var destinationName: String
    var lineName: String
}

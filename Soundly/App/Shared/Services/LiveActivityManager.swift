import ActivityKit
import Foundation

@MainActor
final class LiveActivityManager {
    static let shared = LiveActivityManager()
    
    private init() {}

    nonisolated deinit {}
    
    var isLiveActivitiesEnabled: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }
    
    func startActivity(for arrival: Arrival, stationName: String) {
        guard isLiveActivitiesEnabled else { return }
        
        // Clean up any lingering expired activities first
        cleanUpLingeringActivities()
        
        // Stop any running activities first so the user only tracks one train at a time
        stopAllActivities()
        
        let attributes = TransitActivityAttributes(
            stationName: stationName,
            destinationName: arrival.tripHeadsign,
            lineName: arrival.transitMethod?.rawValue ?? arrival.routeLabel
        )
        
        let state = TransitActivityAttributes.ContentState(
            arrivalDate: arrival.effectiveArrivalDate,
            status: arrival.statusText ?? "On time"
        )
        
        let staleDate = arrival.effectiveArrivalDate.addingTimeInterval(300)
        let content = ActivityContent(state: state, staleDate: staleDate)
        
        do {
            let activity = try Activity<TransitActivityAttributes>.request(
                attributes: attributes,
                content: content
            )
            
            // Auto-dismiss Task: wait until the train arrival time + 2 minutes buffer, then end the activity
            let arrivalDate = arrival.effectiveArrivalDate
            Task {
                let userDelay = SharedStore.defaults.integer(forKey: SharedStore.liveActivityDismissDelayKey)
        let delaySeconds = userDelay > 0 ? userDelay : 120
        let delay = arrivalDate.timeIntervalSinceNow + Double(delaySeconds) // user-configurable delay after arrival
                if delay > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                }
                
                // End the activity gracefully
                if activity.activityState == .active {
                    await activity.end(nil, dismissalPolicy: .immediate)
                }
            }
        } catch {
            print("Failed to start Live Activity: \(error.localizedDescription)")
        }
    }
    
    func cleanUpLingeringActivities() {
        let now = Date()
        for activity in Activity<TransitActivityAttributes>.activities {
            if activity.activityState == .active {
                let arrivalDate = activity.content.state.arrivalDate
                let userDelay = SharedStore.defaults.integer(forKey: SharedStore.liveActivityDismissDelayKey)
                let delaySeconds = userDelay > 0 ? userDelay : 120
                if now.timeIntervalSince(arrivalDate) > Double(delaySeconds) {
                    let activeActivity = activity
                    Task {
                        await activeActivity.end(nil, dismissalPolicy: .immediate)
                    }
                }
            }
        }
    }
    
    func stopAllActivities() {
        guard isLiveActivitiesEnabled else { return }
        for activity in Activity<TransitActivityAttributes>.activities {
            let activeActivity = activity
            Task {
                await activeActivity.end(nil, dismissalPolicy: .immediate)
            }
        }
    }
}

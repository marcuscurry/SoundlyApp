import UIKit

enum HapticFeedback {
    static func playImpact(style: UIImpactFeedbackGenerator.FeedbackStyle = .medium) {
        // Respect user preference for haptics. If the setting hasn't been stored yet, default to enabled.
        let hapticsEnabled = SharedStore.defaults.object(forKey: SharedStore.hapticsEnabledKey) == nil || SharedStore.defaults.bool(forKey: SharedStore.hapticsEnabledKey)
        guard hapticsEnabled else { return }
        let generator = UIImpactFeedbackGenerator(style: style)
        generator.prepare()
        generator.impactOccurred()
    }
        

    
    static func playNotification(type: UINotificationFeedbackGenerator.FeedbackType) {
        let generator = UINotificationFeedbackGenerator()
        generator.prepare()
        generator.notificationOccurred(type)
    }
}

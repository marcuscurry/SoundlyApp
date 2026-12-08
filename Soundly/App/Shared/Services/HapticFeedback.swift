import UIKit

enum HapticFeedback {
    static func isEnabled(in defaults: UserDefaults = SharedStore.defaults) -> Bool {
        defaults.object(forKey: SharedStore.hapticsEnabledKey) == nil
            || defaults.bool(forKey: SharedStore.hapticsEnabledKey)
    }

    static func playImpact(style: UIImpactFeedbackGenerator.FeedbackStyle = .medium) {
        guard isEnabled() else { return }
        let generator = UIImpactFeedbackGenerator(style: style)
        generator.prepare()
        generator.impactOccurred()
    }

    static func playNotification(type: UINotificationFeedbackGenerator.FeedbackType) {
        guard isEnabled() else { return }
        let generator = UINotificationFeedbackGenerator()
        generator.prepare()
        generator.notificationOccurred(type)
    }
}

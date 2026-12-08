import Foundation

nonisolated enum WidgetTrainStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case aeroN700 = "aeroN700"   // 1. Aero (Default)
    case chevrons = "chevrons"   // 2. Chevrons
    case linePucks = "linePucks" // 3. 1▲/2▼ Pucks

    nonisolated static let defaultStyle: WidgetTrainStyle = .aeroN700

    nonisolated var id: String { rawValue }

    nonisolated var pickerTitle: String {
        switch self {
        case .aeroN700:
            return "Aero"
        case .chevrons:
            return "Chevrons"
        case .linePucks:
            return "1▲/2▼ Pucks"
        }
    }

    nonisolated var displayName: String {
        switch self {
        case .aeroN700:
            return "Aero (Default)"
        case .chevrons:
            return "Chevrons"
        case .linePucks:
            return "1▲/2▼ Pucks"
        }
    }

    nonisolated var subtitleText: String {
        switch self {
        case .aeroN700:
            return "Sculpted N700 visor, spine stripe, and warm-ivory dual lightcones."
        case .chevrons:
            return "Pointed directional arrowheads with fading motion wakes and hollow horizon pips."
        case .linePucks:
            return "Line-numbered directional capsules (1▲ / 2▼) that dock flush at the platform."
        }
    }
}

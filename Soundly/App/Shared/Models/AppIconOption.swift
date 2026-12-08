import Foundation

nonisolated enum AppIconOption: String, CaseIterable, Identifiable, Codable, Sendable {
    case pugetTeal = "pugetTeal"               // Default (03: Inverted Deep Puget Teal)
    case classicAlabaster = "classicAlabaster" // Option 01: Puget Teal on Warm Alabaster
    case dualLine = "dualLine"                 // Option 02: 1 Line Emerald & 2 Line Cobalt

    nonisolated static let defaultOption: AppIconOption = .pugetTeal

    nonisolated var id: String { rawValue }

    /// Bundle icon name passed to `UIApplication.shared.setAlternateIconName(_:)`.
    /// `nil` restores the primary default `AppIcon`.
    nonisolated var alternateIconName: String? {
        switch self {
        case .pugetTeal:
            return nil
        case .classicAlabaster:
            return "AppIconClassic"
        case .dualLine:
            return "AppIconDualLine"
        }
    }

    /// Image asset name in `Assets.xcassets` used for crisp in-app Settings previews.
    nonisolated var previewAssetName: String {
        switch self {
        case .pugetTeal:
            return "AppIconPreviewDefault"
        case .classicAlabaster:
            return "AppIconPreviewClassic"
        case .dualLine:
            return "AppIconPreviewDualLine"
        }
    }

    nonisolated var pickerTitle: String {
        switch self {
        case .pugetTeal:
            return "Puget Teal"
        case .classicAlabaster:
            return "Alabaster"
        case .dualLine:
            return "1 & 2 Line"
        }
    }

    nonisolated var displayName: String {
        switch self {
        case .pugetTeal:
            return "Puget Teal (Default)"
        case .classicAlabaster:
            return "Classic Alabaster"
        case .dualLine:
            return "1 & 2 Line Weave"
        }
    }

    nonisolated var subtitleText: String {
        switch self {
        case .pugetTeal:
            return "Deep Puget Sound teal gradient with warm cream station rings and S-rail."
        case .classicAlabaster:
            return "Warm alabaster canvas with crisp Puget Sound teal station rings and S-rail."
        case .dualLine:
            return "Interlocking 1 Line emerald green and 2 Line cobalt blue rails on warm alabaster."
        }
    }

    nonisolated init(alternateIconName: String?) {
        switch alternateIconName {
        case "AppIconClassic":
            self = .classicAlabaster
        case "AppIconDualLine":
            self = .dualLine
        default:
            self = .pugetTeal
        }
    }
}

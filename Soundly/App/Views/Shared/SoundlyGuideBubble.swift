import SwiftUI

enum GuidePointerEdge: Sendable {
    case top
    case bottom
    case none
}

enum GuidePointerAlignment: Sendable {
    case leading
    case center
    case trailing
    case farTrailing

    var horizontalFraction: CGFloat {
        switch self {
        case .leading:
            return 0.22
        case .center:
            return 0.50
        case .trailing:
            return 0.80
        case .farTrailing:
            return 0.91
        }
    }
}

/// Structured feature bullet row rendered inside `SoundlyGuideBubble` for multi-feature steps.
struct GuideHighlightItem: Identifiable {
    let id: String
    let systemImage: String
    let title: String
    let detailText: Text

    init(
        id: String? = nil,
        systemImage: String,
        title: String,
        detail: String
    ) {
        self.id = id ?? title
        self.systemImage = systemImage
        self.title = title
        self.detailText = Text(detail)
    }

    init(
        id: String? = nil,
        systemImage: String,
        title: String,
        detailText: Text
    ) {
        self.id = id ?? title
        self.systemImage = systemImage
        self.title = title
        self.detailText = detailText
    }
}

/// Anchored Liquid Glass Callout Bubble with a directional pointer arrow,
/// structured guided-tour header & footer (`Step 1 of 4` + progress capsules + `Skip tour` / `Next`),
/// optional highlight items, and full multi-line wrapping so text is never truncated.
struct SoundlyGuideBubble: View {
    let title: String
    let messageText: Text
    let systemImage: String
    var tint: Color = .accentColor
    var badgeText: String? = nil
    var highlights: [GuideHighlightItem] = []
    var stepIndex: Int? = nil
    var totalSteps: Int? = nil
    var pointerEdge: GuidePointerEdge = .top
    var pointerAlignment: GuidePointerAlignment = .leading
    var actionTitle: String = "Got it"
    var onSkipTour: (() -> Void)? = nil
    let onDismiss: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private let pointerWidth: CGFloat = 15
    private let pointerHeight: CGFloat = 8
    private let cornerRadius: CGFloat = 20

    init(
        title: String,
        message: String,
        systemImage: String,
        tint: Color = .accentColor,
        badgeText: String? = nil,
        highlights: [GuideHighlightItem] = [],
        stepIndex: Int? = nil,
        totalSteps: Int? = nil,
        pointerEdge: GuidePointerEdge = .top,
        pointerAlignment: GuidePointerAlignment = .leading,
        actionTitle: String = "Got it",
        onSkipTour: (() -> Void)? = nil,
        onDismiss: @escaping () -> Void
    ) {
        self.title = title
        self.messageText = Text(message)
        self.systemImage = systemImage
        self.tint = tint
        self.badgeText = badgeText
        self.highlights = highlights
        self.stepIndex = stepIndex
        self.totalSteps = totalSteps
        self.pointerEdge = pointerEdge
        self.pointerAlignment = pointerAlignment
        self.actionTitle = actionTitle
        self.onSkipTour = onSkipTour
        self.onDismiss = onDismiss
    }

    init(
        title: String,
        messageText: Text,
        systemImage: String,
        tint: Color = .accentColor,
        badgeText: String? = nil,
        highlights: [GuideHighlightItem] = [],
        stepIndex: Int? = nil,
        totalSteps: Int? = nil,
        pointerEdge: GuidePointerEdge = .top,
        pointerAlignment: GuidePointerAlignment = .leading,
        actionTitle: String = "Got it",
        onSkipTour: (() -> Void)? = nil,
        onDismiss: @escaping () -> Void
    ) {
        self.title = title
        self.messageText = messageText
        self.systemImage = systemImage
        self.tint = tint
        self.badgeText = badgeText
        self.highlights = highlights
        self.stepIndex = stepIndex
        self.totalSteps = totalSteps
        self.pointerEdge = pointerEdge
        self.pointerAlignment = pointerAlignment
        self.actionTitle = actionTitle
        self.onSkipTour = onSkipTour
        self.onDismiss = onDismiss
    }

    private var isGuidedStep: Bool {
        if let stepIndex, let totalSteps, totalSteps > 1, stepIndex >= 1, stepIndex <= totalSteps {
            return true
        }
        return false
    }

    private var isFinalGuidedStep: Bool {
        guard isGuidedStep, let stepIndex, let totalSteps else { return false }
        return stepIndex == totalSteps
    }

    var body: some View {
        let bubbleShape = GuideCalloutBubbleShape(
            cornerRadius: cornerRadius,
            pointerEdge: pointerEdge,
            pointerFraction: pointerAlignment.horizontalFraction,
            pointerWidth: pointerWidth,
            pointerHeight: pointerHeight
        )

        VStack(alignment: .leading, spacing: 11) {
            if isGuidedStep, let stepIndex, let totalSteps {
                HStack(spacing: 8) {
                    Text("QUICK START · STEP \(stepIndex) OF \(totalSteps)")
                        .font(.system(size: 10.5, weight: .heavy, design: .rounded))
                        .tracking(0.5)
                        .foregroundStyle(tint)
                        .fixedSize(horizontal: true, vertical: false)

                    Spacer(minLength: 6)

                    HStack(spacing: 4) {
                        ForEach(1...totalSteps, id: \.self) { idx in
                            Capsule()
                                .fill(idx <= stepIndex ? tint : tint.opacity(0.22))
                                .frame(width: idx == stepIndex ? 16 : 6, height: 5)
                        }
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }
            }

            HStack(alignment: .top, spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(tint.opacity(colorScheme == .dark ? 0.24 : 0.15))
                        .frame(width: 32, height: 32)
                    Image(systemName: systemImage)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(tint)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(title)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)

                        if let badgeText {
                            ProFeatureBadge(title: badgeText)
                                .fixedSize()
                        }
                    }

                    messageText
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .lineSpacing(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !highlights.isEmpty {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(highlights) { item in
                        HStack(alignment: .top, spacing: 9) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(tint.opacity(colorScheme == .dark ? 0.22 : 0.13))
                                    .frame(width: 24, height: 24)
                                Image(systemName: item.systemImage)
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(tint)
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)

                                item.detailText
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .lineSpacing(1.5)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.045),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
            }

            HStack(alignment: .center, spacing: 12) {
                if let onSkipTour, !isFinalGuidedStep {
                    Button {
                        HapticFeedback.playImpact(style: .light)
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                            onSkipTour()
                        }
                    } label: {
                        Text("Skip guide")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityLabel("Skip quick-start guide")
                }

                Spacer(minLength: 4)

                Button {
                    HapticFeedback.playImpact(style: .light)
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                        onDismiss()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(actionTitle)
                            .font(.caption.weight(.bold))
                        if isGuidedStep, let stepIndex, let totalSteps {
                            Image(systemName: stepIndex < totalSteps ? "chevron.right" : "checkmark")
                                .font(.system(size: 9.5, weight: .heavy))
                        }
                    }
                    .foregroundStyle(isGuidedStep ? Color.white : tint)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(
                        isGuidedStep
                            ? tint
                            : tint.opacity(colorScheme == .dark ? 0.20 : 0.13),
                        in: Capsule()
                    )
                    .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(actionTitle): \(title)")
            }
        }
        .padding(.horizontal, 15)
        .padding(.top, 13 + (pointerEdge == .top ? pointerHeight : 0))
        .padding(.bottom, 13 + (pointerEdge == .bottom ? pointerHeight : 0))
        .background {
            ZStack {
                bubbleShape
                    .fill(Color(.secondarySystemBackground).opacity(colorScheme == .dark ? 0.94 : 0.97))
                bubbleShape
                    .fill(.ultraThinMaterial)
                bubbleShape
                    .fill(
                        LinearGradient(
                            colors: [
                                tint.opacity(colorScheme == .dark ? 0.16 : 0.10),
                                Color.clear,
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            }
        }
        .overlay {
            bubbleShape
                .stroke(
                    LinearGradient(
                        colors: [
                            tint.opacity(colorScheme == .dark ? 0.65 : 0.50),
                            Color.white.opacity(colorScheme == .dark ? 0.22 : 0.70),
                            tint.opacity(0.28),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.25
                )
        }
        .shadow(
            color: tint.opacity(colorScheme == .dark ? 0.18 : 0.10),
            radius: 12,
            y: 5
        )
        .shadow(
            color: .black.opacity(colorScheme == .dark ? 0.28 : 0.08),
            radius: 8,
            y: 3
        )
        .transition(
            .asymmetric(
                insertion: .scale(scale: 0.94, anchor: pointerAnchorPoint).combined(with: .opacity),
                removal: .scale(scale: 0.96, anchor: pointerAnchorPoint).combined(with: .opacity)
            )
        )
    }

    private var pointerAnchorPoint: UnitPoint {
        let x = pointerAlignment.horizontalFraction
        switch pointerEdge {
        case .top:
            return UnitPoint(x: x, y: 0)
        case .bottom:
            return UnitPoint(x: x, y: 1)
        case .none:
            return .center
        }
    }
}

/// Custom single-path speech-bubble shape with a rounded pointer notch on either the top or bottom edge,
/// so the glass fill and specular stroke outline wrap seamlessly around the pointer arrow.
private struct GuideCalloutBubbleShape: Shape {
    let cornerRadius: CGFloat
    let pointerEdge: GuidePointerEdge
    let pointerFraction: CGFloat
    let pointerWidth: CGFloat
    let pointerHeight: CGFloat

    func path(in rect: CGRect) -> Path {
        let topInset: CGFloat = pointerEdge == .top ? pointerHeight : 0
        let bottomInset: CGFloat = pointerEdge == .bottom ? pointerHeight : 0
        let bodyRect = CGRect(
            x: rect.minX,
            y: rect.minY + topInset,
            width: rect.width,
            height: max(1, rect.height - topInset - bottomInset)
        )

        let r = min(cornerRadius, min(bodyRect.width, bodyRect.height) * 0.5)
        let minPointerCenter = bodyRect.minX + r + pointerWidth * 0.5 + 6
        let maxPointerCenter = bodyRect.maxX - r - pointerWidth * 0.5 - 6
        let pointerCenterX = min(max(bodyRect.minX + bodyRect.width * pointerFraction, minPointerCenter), maxPointerCenter)
        let halfW = pointerWidth * 0.5

        var path = Path()
        path.move(to: CGPoint(x: bodyRect.minX + r, y: bodyRect.minY))

        if pointerEdge == .top && maxPointerCenter >= minPointerCenter {
            path.addLine(to: CGPoint(x: pointerCenterX - halfW, y: bodyRect.minY))
            path.addLine(to: CGPoint(x: pointerCenterX, y: rect.minY))
            path.addLine(to: CGPoint(x: pointerCenterX + halfW, y: bodyRect.minY))
        }

        // Top-right corner
        path.addLine(to: CGPoint(x: bodyRect.maxX - r, y: bodyRect.minY))
        path.addArc(
            center: CGPoint(x: bodyRect.maxX - r, y: bodyRect.minY + r),
            radius: r,
            startAngle: .degrees(-90),
            endAngle: .degrees(0),
            clockwise: false
        )

        // Right edge & bottom-right corner
        path.addLine(to: CGPoint(x: bodyRect.maxX, y: bodyRect.maxY - r))
        path.addArc(
            center: CGPoint(x: bodyRect.maxX - r, y: bodyRect.maxY - r),
            radius: r,
            startAngle: .degrees(0),
            endAngle: .degrees(90),
            clockwise: false
        )

        if pointerEdge == .bottom && maxPointerCenter >= minPointerCenter {
            path.addLine(to: CGPoint(x: pointerCenterX + halfW, y: bodyRect.maxY))
            path.addLine(to: CGPoint(x: pointerCenterX, y: rect.maxY))
            path.addLine(to: CGPoint(x: pointerCenterX - halfW, y: bodyRect.maxY))
        }

        // Bottom-left corner
        path.addLine(to: CGPoint(x: bodyRect.minX + r, y: bodyRect.maxY))
        path.addArc(
            center: CGPoint(x: bodyRect.minX + r, y: bodyRect.maxY - r),
            radius: r,
            startAngle: .degrees(90),
            endAngle: .degrees(180),
            clockwise: false
        )

        // Left edge & top-left corner
        path.addLine(to: CGPoint(x: bodyRect.minX, y: bodyRect.minY + r))
        path.addArc(
            center: CGPoint(x: bodyRect.minX + r, y: bodyRect.minY + r),
            radius: r,
            startAngle: .degrees(180),
            endAngle: .degrees(270),
            clockwise: false
        )

        path.closeSubpath()
        return path
    }
}

// MARK: - Celebratory "Soundly Pro Pass Unlocked" Quick-Start Half-Sheet

struct SoundlyProWelcomePassSheet: View {
    let activePlan: ProPlanKind
    let onSelectAction: (ProWelcomeQuickAction) -> Void
    let onDismiss: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 18) {
                // Commuter Pass Header Hero
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        ProFeatureBadge(title: "PRO PASS UNLOCKED ✦")
                            .fixedSize()

                        Spacer()

                        Button {
                            HapticFeedback.playImpact(style: .light)
                            onDismiss()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.secondary)
                                .frame(width: 28, height: 28)
                                .background(Color.primary.opacity(0.08), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Close Pro quick-start guide")
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Your Pro Commuter Toolkit Is Live")
                            .font(.title3.bold())
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)

                        Text("\(activePlan.displayName) is active. Tap any Pro tool below to try or customize it right away.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    LinearGradient(
                        colors: [
                            Color(.secondarySystemBackground),
                            Color.accentColor.opacity(colorScheme == .dark ? 0.24 : 0.16),
                            Color(red: 0.14, green: 0.62, blue: 0.42).opacity(colorScheme == .dark ? 0.18 : 0.12),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    in: RoundedRectangle(cornerRadius: 26, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 26, style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.accentColor.opacity(0.45),
                                    Color.white.opacity(colorScheme == .dark ? 0.14 : 0.55),
                                    Color(red: 0.14, green: 0.62, blue: 0.42).opacity(0.35),
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1.2
                        )
                )

                // 3 Interactive Quick-Action Rows
                VStack(spacing: 10) {
                    quickActionRow(
                        title: "Live Activities & Dynamic Island",
                        subtitle: "Swipe left on any train to pin a live countdown to your Lock Screen.",
                        actionLabel: "Try",
                        systemImage: "bell.badge.fill",
                        tint: .indigo
                    ) {
                        onSelectAction(.tryDynamicIslandOnHome)
                    }

                    quickActionRow(
                        title: "Home Screen Meridian Widgets",
                        subtitle: "Style your Ogive, Aero, or Vector bullet nose and pin the widget.",
                        actionLabel: "Style",
                        systemImage: "tram.fill",
                        tint: .accentColor
                    ) {
                        onSelectAction(.styleHomeScreenWidget)
                    }

                    quickActionRow(
                        title: "10 Saved Routes, Rail Map & Stats",
                        subtitle: "Swipe custom-emoji routes on the interactive rail map and view Ride Stats.",
                        actionLabel: "Open",
                        systemImage: "map.fill",
                        tint: .green
                    ) {
                        onSelectAction(.openRoutesAndCustomIcons)
                    }
                }

                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "bubble.left.and.exclamationmark.bubble.right.fill")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.indigo)
                        .padding(.top, 1)

                    Text("Spotted an off ETA or bug? Shake your iPhone, rate watched-train accuracy on arrival, or visit Settings → Feedback & Bug Report anytime.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .lineSpacing(1.5)
                }
                .padding(.horizontal, 13)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.045),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )

                Button {
                    HapticFeedback.playImpact(style: .light)
                    onDismiss()
                } label: {
                    Text("Start Riding")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .liquidGlassCapsule(tint: .accentColor, interactive: true)
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }
            .padding(18)
        }
        .background(Color(.systemGroupedBackground))
    }

    private func quickActionRow(
        title: String,
        subtitle: String,
        actionLabel: String,
        systemImage: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            HapticFeedback.playImpact(style: .light)
            action()
        } label: {
            HStack(alignment: .center, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(tint.opacity(0.15))
                        .frame(width: 38, height: 38)
                    Image(systemName: systemImage)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(tint)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .lineSpacing(1.5)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 3) {
                    Text(actionLabel)
                        .font(.caption.weight(.bold))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                }
                .foregroundStyle(.tint)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.14), in: Capsule())
                .fixedSize(horizontal: true, vertical: false)
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color(.secondarySystemBackground))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07), lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

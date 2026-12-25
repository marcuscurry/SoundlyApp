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

/// Prominent full-width CTA button rendered inside `SoundlyGuideBubble` (e.g. `"Create First Route"` on Step 4 empty state).
struct GuidePrimaryCTA {
    let title: String
    let systemImage: String
    let action: () -> Void
}

/// Optional secondary footer button rendered alongside the dismiss/next button on contextual guide bubbles.
struct GuideSecondaryAction {
    let title: String
    var systemImage: String? = nil
    let action: () -> Void
}

/// Anchored Liquid Glass Callout Bubble with a directional pointer arrow,
/// structured guided-tour header & footer (`Step 1 of 5` + progress capsules + `Skip guide` / `Back` / `Next`),
/// optional highlight items, optional primary/secondary CTAs, and full multi-line wrapping so text is never truncated.
struct SoundlyGuideBubble: View {
    let title: String
    let messageText: Text
    let systemImage: String
    var tint: Color = .accentColor
    var badgeText: String? = nil
    var highlights: [GuideHighlightItem] = []
    var primaryCTA: GuidePrimaryCTA? = nil
    var secondaryAction: GuideSecondaryAction? = nil
    var stepIndex: Int? = nil
    var totalSteps: Int? = nil
    var pointerEdge: GuidePointerEdge = .top
    var pointerAlignment: GuidePointerAlignment = .leading
    var actionTitle: String = "Got it"
    var onBack: (() -> Void)? = nil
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
        primaryCTA: GuidePrimaryCTA? = nil,
        secondaryAction: GuideSecondaryAction? = nil,
        stepIndex: Int? = nil,
        totalSteps: Int? = nil,
        pointerEdge: GuidePointerEdge = .top,
        pointerAlignment: GuidePointerAlignment = .leading,
        actionTitle: String = "Got it",
        onBack: (() -> Void)? = nil,
        onSkipTour: (() -> Void)? = nil,
        onDismiss: @escaping () -> Void
    ) {
        self.title = title
        self.messageText = Text(message)
        self.systemImage = systemImage
        self.tint = tint
        self.badgeText = badgeText
        self.highlights = highlights
        self.primaryCTA = primaryCTA
        self.secondaryAction = secondaryAction
        self.stepIndex = stepIndex
        self.totalSteps = totalSteps
        self.pointerEdge = pointerEdge
        self.pointerAlignment = pointerAlignment
        self.actionTitle = actionTitle
        self.onBack = onBack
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
        primaryCTA: GuidePrimaryCTA? = nil,
        secondaryAction: GuideSecondaryAction? = nil,
        stepIndex: Int? = nil,
        totalSteps: Int? = nil,
        pointerEdge: GuidePointerEdge = .top,
        pointerAlignment: GuidePointerAlignment = .leading,
        actionTitle: String = "Got it",
        onBack: (() -> Void)? = nil,
        onSkipTour: (() -> Void)? = nil,
        onDismiss: @escaping () -> Void
    ) {
        self.title = title
        self.messageText = messageText
        self.systemImage = systemImage
        self.tint = tint
        self.badgeText = badgeText
        self.highlights = highlights
        self.primaryCTA = primaryCTA
        self.secondaryAction = secondaryAction
        self.stepIndex = stepIndex
        self.totalSteps = totalSteps
        self.pointerEdge = pointerEdge
        self.pointerAlignment = pointerAlignment
        self.actionTitle = actionTitle
        self.onBack = onBack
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

            if let primaryCTA {
                Button {
                    HapticFeedback.playImpact(style: .light)
                    primaryCTA.action()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: primaryCTA.systemImage)
                            .font(.caption.weight(.bold))
                        Text(primaryCTA.title)
                            .font(.caption.weight(.bold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 38)
                    .background(tint, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(primaryCTA.title)
            }

            HStack(alignment: .center, spacing: 8) {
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

                if isGuidedStep, let stepIndex, stepIndex > 1, let onBack {
                    Button {
                        HapticFeedback.playImpact(style: .light)
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                            onBack()
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 9.5, weight: .heavy))
                            Text("Back")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(.primary.opacity(0.78))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(
                            Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.07),
                            in: Capsule()
                        )
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Previous guide step")
                }

                if let secondaryAction {
                    Button {
                        HapticFeedback.playImpact(style: .light)
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                            secondaryAction.action()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if let icon = secondaryAction.systemImage {
                                Image(systemName: icon)
                                    .font(.system(size: 10, weight: .bold))
                            }
                            Text(secondaryAction.title)
                                .font(.caption.weight(.bold))
                        }
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(
                            Color.primary.opacity(colorScheme == .dark ? 0.13 : 0.075),
                            in: Capsule()
                        )
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(secondaryAction.title)
                }

                let usesSolidActionFill = isGuidedStep && primaryCTA == nil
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
                    .foregroundStyle(usesSolidActionFill ? Color.white : tint)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(
                        usesSolidActionFill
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

                // 3 Interactive Quick-Action Rows (with embedded Live Activity & Meridian Widget visuals)
                VStack(spacing: 12) {
                    quickActionCard(
                        title: "Live Activities & Dynamic Island",
                        subtitle: "Swipe left on any train to pin a live countdown to your Lock Screen.",
                        actionLabel: "Try",
                        systemImage: "bell.badge.fill",
                        tint: .indigo,
                        action: {
                            onSelectAction(.tryDynamicIslandOnHome)
                        },
                        preview: {
                            ProPassLiveActivityVisual()
                        }
                    )

                    quickActionCard(
                        title: "Home Screen Meridian Widgets",
                        subtitle: "Style your Aero, Chevrons, or 1▲/2▼ Pucks indicator and pin the widget.",
                        actionLabel: "Style",
                        systemImage: "tram.fill",
                        tint: .accentColor,
                        action: {
                            onSelectAction(.styleHomeScreenWidget)
                        },
                        preview: {
                            ProPassMeridianWidgetVisual()
                        }
                    )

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
        quickActionCard(
            title: title,
            subtitle: subtitle,
            actionLabel: actionLabel,
            systemImage: systemImage,
            tint: tint,
            action: action
        ) {
            EmptyView()
        }
    }

    private func quickActionCard<Preview: View>(
        title: String,
        subtitle: String,
        actionLabel: String,
        systemImage: String,
        tint: Color,
        action: @escaping () -> Void,
        @ViewBuilder preview: () -> Preview
    ) -> some View {
        let previewContent = preview()
        let hasVisualPreview = Preview.self != EmptyView.self

        return Button {
            HapticFeedback.playImpact(style: .light)
            action()
        } label: {
            VStack(alignment: .leading, spacing: hasVisualPreview ? 12 : 0) {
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

                if hasVisualPreview {
                    previewContent
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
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

// MARK: - Pro Pass Embedded Visuals (Dynamic Island + Lock Screen & Meridian Widget)

private struct ProPassLiveActivityVisual: View {
    private let linkGreen = Color(red: 46.0 / 255.0, green: 184.0 / 255.0, blue: 62.0 / 255.0)
    private let cardSurface = Color(red: 12.0 / 255.0, green: 14.0 / 255.0, blue: 19.0 / 255.0)

    var body: some View {
        VStack(spacing: 8) {
            // 1. Dynamic Island Compact Pill
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    Text("1")
                        .font(.system(size: 10, weight: .black, design: .rounded))
                        .foregroundStyle(.white)
                        .frame(width: 17, height: 17)
                        .background(linkGreen, in: Circle())

                    Text("Westlake")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white.opacity(0.94))
                        .lineLimit(1)
                }

                ZStack {
                    Capsule()
                        .fill(Color.black)
                        .frame(width: 44, height: 14)
                    Circle()
                        .fill(Color(red: 0.10, green: 0.13, blue: 0.22))
                        .frame(width: 7, height: 7)
                        .offset(x: 12)
                }

                Text("3:42")
                    .font(.system(size: 11.5, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(linkGreen)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color(red: 0.04, green: 0.05, blue: 0.07), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(linkGreen.opacity(0.42), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.18), radius: 5, y: 2)

            // 2. Lock Screen Live Activity Banner
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("1 Line")
                                .font(.system(size: 10, weight: .heavy, design: .rounded))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(linkGreen, in: Capsule())

                            HStack(spacing: 3.5) {
                                Circle()
                                    .fill(linkGreen)
                                    .frame(width: 5.5, height: 5.5)
                                Text("On time")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(linkGreen)
                            }
                        }

                        Text("Westlake → Univ of Washington")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }

                    Spacer(minLength: 6)

                    VStack(alignment: .trailing, spacing: 1) {
                        Text("3:42")
                            .font(.system(size: 18, weight: .black, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(linkGreen)
                        Text("ETA 5:24 PM")
                            .font(.system(size: 9.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.66))
                    }
                }

                // Rail Progress Bar
                GeometryReader { geo in
                    let w = max(20, geo.size.width)
                    let fillW = w * 0.68
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.16))
                            .frame(height: 4)
                        Capsule()
                            .fill(linkGreen)
                            .frame(width: fillW, height: 4)
                        Circle()
                            .fill(linkGreen)
                            .frame(width: 7.5, height: 7.5)
                            .overlay(
                                Circle()
                                    .strokeBorder(Color.white, lineWidth: 1.5)
                            )
                            .offset(x: max(0, fillW - 5))
                    }
                    .frame(maxHeight: .infinity, alignment: .center)
                }
                .frame(height: 8)

                HStack(spacing: 5) {
                    Image(systemName: "tram.fill")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(linkGreen)
                    Text("In transit Pioneer Sq → Westlake")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.86))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 4)
                    Text("Board 5:16 PM")
                        .font(.system(size: 10.5, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.92))
                }
            }
            .padding(12)
            .background(cardSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
            )
        }
        .padding(10)
        .frame(maxWidth: .infinity)
        .background(
            Color.primary.opacity(0.045),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
    }
}

struct ProPassMeridianWidgetVisual: View {
    var isCompact: Bool = false
    @Environment(\.colorScheme) private var colorScheme
    private let linkGreen = Color(red: 46.0 / 255.0, green: 184.0 / 255.0, blue: 62.0 / 255.0)
    private let linkBlue = Color(red: 0.0 / 255.0, green: 142.0 / 255.0, blue: 214.0 / 255.0)
    private let railTeal = Color(red: 0.14, green: 0.62, blue: 0.56)

    var body: some View {
        VStack(spacing: isCompact ? 7 : 9) {
            // Interactive Multi-Station Widget Tabs Header
            HStack(spacing: 5) {
                Text("Westlake")
                    .font(.system(size: isCompact ? 10 : 10.5, weight: .heavy))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 3)
                    .background(Color.accentColor, in: Capsule())

                Text("Cap Hill")
                    .font(.system(size: isCompact ? 9.5 : 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06), in: Capsule())

                Text("Bellevue")
                    .font(.system(size: isCompact ? 9.5 : 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06), in: Capsule())

                Spacer(minLength: 4)

                Text("LIVE")
                    .font(.system(size: 8.5, weight: .heavy, design: .rounded))
                    .tracking(0.4)
                    .foregroundStyle(railTeal)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(railTeal.opacity(0.15), in: Capsule())
            }

            // 3-Column Station-Accurate Rail Meridian Stage
            HStack(alignment: .center, spacing: 8) {
                // Northbound Deck
                VStack(alignment: .leading, spacing: isCompact ? 2 : 3) {
                    Text("↑ NORTHBOUND")
                        .font(.system(size: 8.5, weight: .heavy, design: .rounded))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    HStack(spacing: 4) {
                        Text("1")
                            .font(.system(size: 9, weight: .black, design: .rounded))
                            .foregroundStyle(.white)
                            .frame(width: 14, height: 14)
                            .background(linkGreen, in: Circle())
                        Text("Lynnwood")
                            .font(.system(size: isCompact ? 10.5 : 11, weight: .bold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }

                    Text("4 min")
                        .font(.system(size: isCompact ? 15.5 : 17, weight: .black, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(linkGreen)

                    Text("Next · 12m, 20m")
                        .font(.system(size: 9.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // Center Dual-Track Meridian Radar + Bullet-Nose Trains
                ProPassMeridianTracksCanvas(
                    linkGreen: linkGreen,
                    linkBlue: linkBlue,
                    isDark: colorScheme == .dark
                )
                .frame(width: isCompact ? 46 : 50, height: isCompact ? 68 : 78)

                // South/Eastbound Deck
                VStack(alignment: .trailing, spacing: isCompact ? 2 : 3) {
                    Text("↓ SOUTH / EAST")
                        .font(.system(size: 8.5, weight: .heavy, design: .rounded))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    HStack(spacing: 4) {
                        Text("Redmond")
                            .font(.system(size: isCompact ? 10.5 : 11, weight: .bold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text("2")
                            .font(.system(size: 9, weight: .black, design: .rounded))
                            .foregroundStyle(.white)
                            .frame(width: 14, height: 14)
                            .background(linkBlue, in: Circle())
                    }

                    Text("6 min")
                        .font(.system(size: isCompact ? 15.5 : 17, weight: .black, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(linkBlue)

                    Text("Next · 14m, 22m")
                        .font(.system(size: 9.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(isCompact ? 10.5 : 12)
        .background(
            LinearGradient(
                colors: [
                    Color(.systemBackground),
                    railTeal.opacity(colorScheme == .dark ? 0.22 : 0.14),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            railTeal.opacity(0.42),
                            Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        )
    }
}

private struct ProPassMeridianTracksCanvas: View {
    let linkGreen: Color
    let linkBlue: Color
    let isDark: Bool

    var body: some View {
        Canvas { context, size in
            let w = size.width
            let h = size.height
            let leftX = w * 0.24
            let rightX = w * 0.76
            let midY = h * 0.5
            let topSplit = h * 0.22
            let botSplit = h * 0.78

            let farStroke = Color.primary.opacity(isDark ? 0.22 : 0.18)
            let nearStroke = Color.primary.opacity(isDark ? 0.42 : 0.34)
            let tieStroke = Color.primary.opacity(isDark ? 0.18 : 0.13)

            // Cross-ties in near zone
            var ties = Path()
            var ty = topSplit + 4
            while ty <= botSplit - 3 {
                ties.move(to: CGPoint(x: leftX - 4, y: ty))
                ties.addLine(to: CGPoint(x: leftX + 4, y: ty))
                ties.move(to: CGPoint(x: rightX - 4, y: ty))
                ties.addLine(to: CGPoint(x: rightX + 4, y: ty))
                ty += 7
            }
            context.stroke(ties, with: .color(tieStroke), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))

            // Far dashed tracks
            for x in [leftX, rightX] {
                var farTop = Path()
                farTop.move(to: CGPoint(x: x, y: 4))
                farTop.addLine(to: CGPoint(x: x, y: topSplit))
                context.stroke(farTop, with: .color(farStroke), style: StrokeStyle(lineWidth: 1.8, lineCap: .round, dash: [2.5, 2.5]))

                var farBot = Path()
                farBot.move(to: CGPoint(x: x, y: botSplit))
                farBot.addLine(to: CGPoint(x: x, y: h - 4))
                context.stroke(farBot, with: .color(farStroke), style: StrokeStyle(lineWidth: 1.8, lineCap: .round, dash: [2.5, 2.5]))

                var nearSeg = Path()
                nearSeg.move(to: CGPoint(x: x, y: topSplit))
                nearSeg.addLine(to: CGPoint(x: x, y: botSplit))
                context.stroke(nearSeg, with: .color(nearStroke), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
            }

            // Center Island Platform Block
            let platRect = CGRect(x: w * 0.5 - 5.5, y: midY - 14, width: 11, height: 28)
            let platPath = Path(roundedRect: platRect, cornerRadius: 4)
            context.fill(platPath, with: .color(Color.primary.opacity(isDark ? 0.24 : 0.14)))
            context.stroke(platPath, with: .color(Color.primary.opacity(isDark ? 0.38 : 0.24)), lineWidth: 1)

            // Northbound (Left track, pointing UP) Green 1 Line Bullet Nose
            let nbRect = CGRect(x: leftX - 4.5, y: midY + 1, width: 9, height: 18)
            var nbBullet = Path()
            nbBullet.move(to: CGPoint(x: nbRect.minX, y: nbRect.maxY - 2))
            nbBullet.addLine(to: CGPoint(x: nbRect.minX, y: nbRect.minY + 6))
            nbBullet.addQuadCurve(
                to: CGPoint(x: nbRect.midX, y: nbRect.minY),
                control: CGPoint(x: nbRect.minX, y: nbRect.minY + 1)
            )
            nbBullet.addQuadCurve(
                to: CGPoint(x: nbRect.maxX, y: nbRect.minY + 6),
                control: CGPoint(x: nbRect.maxX, y: nbRect.minY + 1)
            )
            nbBullet.addLine(to: CGPoint(x: nbRect.maxX, y: nbRect.maxY - 2))
            nbBullet.closeSubpath()
            context.fill(nbBullet, with: .color(linkGreen))
            context.stroke(nbBullet, with: .color(.white.opacity(0.85)), lineWidth: 1)

            // Southbound (Right track, pointing DOWN) Blue 2 Line Bullet Nose
            let sbRect = CGRect(x: rightX - 4.5, y: midY - 21, width: 9, height: 18)
            var sbBullet = Path()
            sbBullet.move(to: CGPoint(x: sbRect.minX, y: sbRect.minY + 2))
            sbBullet.addLine(to: CGPoint(x: sbRect.minX, y: sbRect.maxY - 6))
            sbBullet.addQuadCurve(
                to: CGPoint(x: sbRect.midX, y: sbRect.maxY),
                control: CGPoint(x: sbRect.minX, y: sbRect.maxY - 1)
            )
            sbBullet.addQuadCurve(
                to: CGPoint(x: sbRect.maxX, y: sbRect.maxY - 6),
                control: CGPoint(x: sbRect.maxX, y: sbRect.maxY - 1)
            )
            sbBullet.addLine(to: CGPoint(x: sbRect.maxX, y: sbRect.minY + 2))
            sbBullet.closeSubpath()
            context.fill(sbBullet, with: .color(linkBlue))
            context.stroke(sbBullet, with: .color(.white.opacity(0.85)), lineWidth: 1)
        }
    }
}

// MARK: - Version-Gated "What's New" Card

struct SoundlyWhatsNewCard: View {
    let release: ReleaseInfo.WhatsNewRelease
    let onSelectFeature: (ReleaseInfo.WhatsNewFeatureAction) -> Void
    let onDismiss: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .center, spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10, weight: .heavy))
                    Text("WHAT'S NEW · V\(release.version.uppercased())")
                        .font(.system(size: 10.5, weight: .heavy, design: .rounded))
                        .tracking(0.5)
                }
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 9)
                .padding(.vertical, 4.5)
                .background(Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.13), in: Capsule())

                Spacer(minLength: 8)

                Button {
                    HapticFeedback.playImpact(style: .light)
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                        onDismiss()
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 26, height: 26)
                        .background(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss What's New card")
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(release.headline)
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                Text(release.subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(1.5)
            }

            VStack(spacing: 8) {
                ForEach(release.features) { item in
                    Button {
                        HapticFeedback.playImpact(style: .light)
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                            onSelectFeature(item.action)
                        }
                    } label: {
                        HStack(alignment: .center, spacing: 11) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(Color.accentColor.opacity(colorScheme == .dark ? 0.22 : 0.13))
                                    .frame(width: 30, height: 30)
                                Image(systemName: item.systemImage)
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(Color.accentColor)
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)

                                Text(item.subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .lineSpacing(1.2)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            HStack(spacing: 3) {
                                Text(item.actionLabel)
                                    .font(.caption2.weight(.bold))
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .heavy))
                            }
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Color.accentColor.opacity(colorScheme == .dark ? 0.20 : 0.12), in: Capsule())
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        .padding(11)
                        .background(
                            Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.045),
                            in: RoundedRectangle(cornerRadius: 15, style: .continuous)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack {
                Spacer(minLength: 4)
                Button {
                    HapticFeedback.playImpact(style: .light)
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                        onDismiss()
                    }
                } label: {
                    Text("Got it")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(
                            Color.accentColor.opacity(colorScheme == .dark ? 0.20 : 0.13),
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Color(.secondarySystemBackground).opacity(colorScheme == .dark ? 0.94 : 0.97))
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color.accentColor.opacity(colorScheme == .dark ? 0.16 : 0.10),
                                Color.clear,
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.accentColor.opacity(colorScheme == .dark ? 0.58 : 0.45),
                            Color.white.opacity(colorScheme == .dark ? 0.20 : 0.65),
                            Color.accentColor.opacity(0.25),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.2
                )
        }
        .shadow(
            color: Color.accentColor.opacity(colorScheme == .dark ? 0.16 : 0.08),
            radius: 12,
            y: 4
        )
    }
}

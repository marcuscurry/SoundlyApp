import SwiftUI

/// Animated Option B dual-rail & flowing cross-tie transit backdrop for `AuthGateView`,
/// sampling all 3 Soundly Customization train silhouettes (`WidgetTrainStyle`: Aero N700,
/// Chevrons, and 1/2 Line Pucks — lead units only) across curved 1 Line & 2 Line corridors.
///
/// Performance notes:
/// - Uses pure vector fills/strokes and radial gradients inside a single `Canvas` with zero
///   offscreen Gaussian blur layers (`.blur`) or `GraphicsContext.Filter.shadow` passes, avoiding
///   cold Metal filter shader compilation underneath iOS Liquid Glass (`GlassEffectContainer`).
struct AuthTransitTracksBackdropView: View {
    var isPaused: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    @State private var geometryCache = GeometryCache()
    @State private var referenceDate = Date.now

    private static let line1Green = Color(red: 0.16, green: 0.66, blue: 0.22)
    private static let line2Blue = Color(red: 0.0, green: 0.56, blue: 0.88)

    private var shouldPauseTimeline: Bool {
        isPaused || reduceMotion || scenePhase != .active
    }

    var body: some View {
        ZStack {
            Color(.systemGroupedBackground)

            TimelineView(.animation(paused: shouldPauseTimeline)) { timeline in
                let elapsed = reduceMotion ? 4.2 : timeline.date.timeIntervalSince(referenceDate)
                Canvas(opaque: false) { context, size in
                    drawBackdrop(in: &context, size: size, elapsed: elapsed)
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: - Frame Drawing

    private func drawBackdrop(in context: inout GraphicsContext, size: CGSize, elapsed: TimeInterval) {
        guard size.width > 1, size.height > 1 else { return }
        let isDark = colorScheme == .dark

        // 1. Zero-blur ambient radial color washes (replaces expensive offscreen CAFilter blur layers)
        let blueCenter = CGPoint(x: size.width * 0.22, y: size.height * 0.20)
        let blueRadius = max(size.width, size.height) * 0.42
        context.fill(
            Path(CGRect(origin: .zero, size: size)),
            with: .radialGradient(
                Gradient(colors: [
                    Self.line2Blue.opacity(isDark ? 0.17 : 0.11),
                    .clear,
                ]),
                center: blueCenter,
                startRadius: 4,
                endRadius: blueRadius
            )
        )

        let greenCenter = CGPoint(x: size.width * 0.80, y: size.height * 0.78)
        let greenRadius = max(size.width, size.height) * 0.40
        context.fill(
            Path(CGRect(origin: .zero, size: size)),
            with: .radialGradient(
                Gradient(colors: [
                    Self.line1Green.opacity(isDark ? 0.15 : 0.10),
                    .clear,
                ]),
                center: greenCenter,
                startRadius: 4,
                endRadius: greenRadius
            )
        )

        let cachedTracks = geometryCache.tracks(for: size)

        // Pre-resolve upright "1" and "2" badge glyphs once per frame for .linePucks
        let puckFontSize = round(7.6 * ((7.4 / 8.2) * 1.35))
        let badge1 = context.resolve(
            Text("1")
                .font(.system(size: max(8, puckFontSize), weight: .black, design: .rounded))
                .foregroundStyle(.white)
        )
        let badge2 = context.resolve(
            Text("2")
                .font(.system(size: max(8, round(7.6 * ((8.4 / 8.2) * 1.35))), weight: .black, design: .rounded))
                .foregroundStyle(.white)
        )

        for (index, spec) in Self.corridorSpecs.enumerated() {
            let pxTrack = cachedTracks[index]
            let lineColor = spec.isLine1 ? Self.line1Green : Self.line2Blue
            let tieShift = CGFloat(elapsed) * spec.tieFlowSpeed

            drawDualRailTrack(
                in: &context,
                pxTrack: pxTrack,
                color: lineColor,
                gauge: spec.gauge,
                tieOffset: tieShift,
                isDark: isDark
            )

            let scale = (spec.gauge / 8.2) * 1.35
            let margin = 95.0 * scale
            let loopSpan = pxTrack.totalLength + margin * 2.0
            let resolvedBadge = spec.isLine1 ? badge1 : badge2

            for slot in spec.trains {
                let rawDist = (CGFloat(elapsed) * spec.trainSpeed + slot.offsetFraction * loopSpan)
                    .truncatingRemainder(dividingBy: loopSpan)
                let dist = rawDist < 0 ? rawDist + loopSpan : rawDist
                let centerPx = spec.direction > 0
                    ? dist - margin * 0.5
                    : pxTrack.totalLength + margin * 0.5 - dist

                drawLeadTrain(
                    in: &context,
                    pxTrack: pxTrack,
                    style: slot.style,
                    centerPx: centerPx,
                    direction: spec.direction,
                    color: lineColor,
                    resolvedBadge: resolvedBadge,
                    scale: scale,
                    isDark: isDark
                )
            }
        }
    }

    private func drawDualRailTrack(
        in context: inout GraphicsContext,
        pxTrack: CachedPixelTrack,
        color: Color,
        gauge: CGFloat,
        tieOffset: CGFloat,
        isDark: Bool
    ) {
        // 1. Subtle trackbed ballast halo
        context.stroke(
            pxTrack.centerPath,
            with: .color(color.opacity(isDark ? 0.09 : 0.07)),
            style: StrokeStyle(lineWidth: gauge + 7.5, lineCap: .round, lineJoin: .round)
        )

        // 2. Perpendicular railroad cross-ties advancing along the spline
        let tieThickness = max(2.0, gauge * 0.27)
        let tiePitch = gauge * 1.15
        let tieGap = max(5.5, tiePitch - tieThickness)
        context.stroke(
            pxTrack.centerPath,
            with: .color(color.opacity(isDark ? 0.32 : 0.25)),
            style: StrokeStyle(
                lineWidth: gauge + 4.2,
                lineCap: .butt,
                dash: [tieThickness, tieGap],
                dashPhase: -tieOffset
            )
        )

        // 3. Parallel continuous left & right rails
        let railWidth = max(1.45, gauge * 0.20)
        let railShading = GraphicsContext.Shading.color(color.opacity(isDark ? 0.58 : 0.48))
        let railStroke = StrokeStyle(lineWidth: railWidth, lineCap: .round, lineJoin: .round)
        context.stroke(pxTrack.leftRailPath, with: railShading, style: railStroke)
        context.stroke(pxTrack.rightRailPath, with: railShading, style: railStroke)
    }

    // MARK: - Lead Customization Train Silhouettes (Aero N700, Chevrons, 1▲/2▼ Pucks)

    private func drawLeadTrain(
        in context: inout GraphicsContext,
        pxTrack: CachedPixelTrack,
        style: WidgetTrainStyle,
        centerPx: CGFloat,
        direction: CGFloat,
        color: Color,
        resolvedBadge: GraphicsContext.ResolvedText,
        scale S: CGFloat,
        isDark: Bool
    ) {
        guard centerPx >= -48 * S, centerPx <= pxTrack.totalLength + 48 * S else { return }

        // For Chevrons, draw curved fading velocity wake directly along the spline behind the arrowhead
        if style == .chevrons {
            let wakeStart: CGFloat = 1.8 * S
            let wakeEnd: CGFloat = 16.5 * S
            let segments = 10
            for seg in 0..<segments {
                let f0 = CGFloat(seg) / CGFloat(segments)
                let f1 = CGFloat(seg + 1) / CGFloat(segments)
                let s0 = centerPx - direction * (wakeStart + f0 * (wakeEnd - wakeStart))
                let s1 = centerPx - direction * (wakeStart + f1 * (wakeEnd - wakeStart))
                let p0 = pxTrack.sample(at: s0)
                let p1 = pxTrack.sample(at: s1)

                var segPath = Path()
                segPath.move(to: p0.point)
                segPath.addLine(to: p1.point)

                let alpha = (isDark ? 0.58 : 0.44) * Double(1.0 - f0)
                context.stroke(
                    segPath,
                    with: .color(color.opacity(alpha)),
                    style: StrokeStyle(lineWidth: 3.6 * S * (1.0 - f0 * 0.25), lineCap: .round)
                )
            }
        }

        // Chord-stabilized pose along spline for smooth rotation through curves
        let pFront = pxTrack.sample(at: centerPx + direction * (3.5 * S))
        let pBack = pxTrack.sample(at: centerPx - direction * (3.5 * S))
        let center = CGPoint(
            x: (pFront.point.x + pBack.point.x) * 0.5,
            y: (pFront.point.y + pBack.point.y) * 0.5
        )
        let angle = atan2(pFront.point.y - pBack.point.y, pFront.point.x - pBack.point.x)

        // Screen-space downward vector shadow offset rotated into local frame (zero GPU blur filter)
        let cosA = cos(-angle)
        let sinA = sin(-angle)
        let screenDropY: CGFloat = 1.35 * S
        let localShadowOffset = CGSize(
            width: -screenDropY * sinA,
            height: screenDropY * cosA
        )

        var localCtx = context
        localCtx.translateBy(x: center.x, y: center.y)
        localCtx.rotate(by: .radians(Double(angle)))

        switch style {
        case .aeroN700:
            drawAeroN700(
                in: &localCtx,
                color: color,
                shadowOffset: localShadowOffset,
                scale: S,
                isDark: isDark
            )
        case .chevrons:
            drawChevron(
                in: &localCtx,
                color: color,
                shadowOffset: localShadowOffset,
                scale: S,
                isDark: isDark
            )
        case .linePucks:
            drawLinePuck(
                in: &localCtx,
                color: color,
                resolvedBadge: resolvedBadge,
                shadowOffset: localShadowOffset,
                trackAngleRadians: Double(angle),
                scale: S,
                isDark: isDark
            )
        }
    }

    /// Exact port of `aeroN700TrainView` from `TransitWidget.swift` (local `+X` = forward).
    private func drawAeroN700(
        in context: inout GraphicsContext,
        color: Color,
        shadowOffset: CGSize,
        scale S: CGFloat,
        isDark: Bool
    ) {
        let lampX = 7.6 * S
        let coneEndX = (7.6 + 8.4) * S
        let warmBeam = isDark
            ? Color(red: 1.0, green: 244.0 / 255.0, blue: 184.0 / 255.0)
            : Color(red: 1.0, green: 224.0 / 255.0, blue: 102.0 / 255.0)
        let cabVisor = isDark
            ? Color(red: 11.0 / 255.0, green: 20.0 / 255.0, blue: 23.0 / 255.0)
            : Color(red: 22.0 / 255.0, green: 36.0 / 255.0, blue: 41.0 / 255.0)

        // 1. Swept Twin Warm-Ivory Headlight Cones
        let conesPath = Self.dualHeadlightConesPath(
            lampOffset: 1.45 * S,
            outerFlare: 2.75 * S,
            innerFlare: 0.78 * S,
            lampX: lampX,
            coneEndX: coneEndX,
            scale: S
        )
        context.fill(
            conesPath,
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: warmBeam.opacity(isDark ? 0.92 : 0.88), location: 0.0),
                    .init(color: warmBeam.opacity(0.38), location: 0.55),
                    .init(color: .clear, location: 1.0),
                ]),
                startPoint: CGPoint(x: lampX, y: 0),
                endPoint: CGPoint(x: coneEndX, y: 0)
            )
        )

        // 2. Sculpted Bullet Body + Lightweight Vector Shadow + Crisp White Casing
        let bodyPath = Self.bulletTrainBodyPath(
            halfWidth: 4.1 * S,
            noseLength: 10.2 * S,
            tailLength: 7.6 * S,
            noseCurvePull: 0.62
        )

        context.fill(
            bodyPath.offsetBy(dx: shadowOffset.width, dy: shadowOffset.height),
            with: .color(.black.opacity(isDark ? 0.38 : 0.14))
        )
        context.fill(bodyPath, with: .color(color))
        context.stroke(bodyPath, with: .color(.white), lineWidth: 1.15 * S)

        // 3. Aero Fuselage Spine Stripe
        var spinePath = Path()
        spinePath.move(to: CGPoint(x: -1.2 * S, y: 0))
        spinePath.addLine(to: CGPoint(x: -6.0 * S, y: 0))
        context.stroke(
            spinePath,
            with: .color(.white.opacity(0.48)),
            style: StrokeStyle(lineWidth: 1.0 * S, lineCap: .round)
        )

        // 4. Dark Recessed Wrap-Around Cockpit Visor
        let visorPath = Self.n700VisorPath(scale: S)
        context.fill(visorPath, with: .color(cabVisor))
        context.stroke(visorPath, with: .color(.white.opacity(0.85)), lineWidth: 0.65 * S)

        // 5. Angled Dual Tip Warm-Ivory Headlamps (±14°)
        for side: CGFloat in [-1.0, 1.0] {
            var lampCtx = context
            lampCtx.translateBy(x: lampX, y: side * 1.45 * S)
            lampCtx.rotate(by: .degrees(Double(side * 14.0)))
            let lampRect = CGRect(
                x: -1.15 * S,
                y: -0.85 * S,
                width: 2.30 * S,
                height: 1.70 * S
            )
            lampCtx.fill(Path(ellipseIn: lampRect), with: .color(warmBeam))
        }
    }

    /// Exact port of `chevronsTrainView` from `TransitWidget.swift` (local `+X` = forward).
    private func drawChevron(
        in context: inout GraphicsContext,
        color: Color,
        shadowOffset: CGSize,
        scale S: CGFloat,
        isDark: Bool
    ) {
        let chevronPath = Self.deltaChevronPath(
            halfWidth: 5.3 * S,
            tipOffset: 6.0 * S,
            tailOffset: 4.2 * S,
            notchOffset: 1.7 * S
        )

        context.fill(
            chevronPath.offsetBy(dx: shadowOffset.width, dy: shadowOffset.height),
            with: .color(.black.opacity(isDark ? 0.36 : 0.13))
        )
        context.fill(chevronPath, with: .color(color))
        context.stroke(
            chevronPath,
            with: .color(.white),
            style: StrokeStyle(lineWidth: 1.3 * S, lineJoin: .round)
        )
    }

    /// Exact port of `linePucksTrainView` from `TransitWidget.swift` (local `+X` = forward).
    private func drawLinePuck(
        in context: inout GraphicsContext,
        color: Color,
        resolvedBadge: GraphicsContext.ResolvedText,
        shadowOffset: CGSize,
        trackAngleRadians: Double,
        scale S: CGFloat,
        isDark: Bool
    ) {
        let length = 16.8 * S
        let width = 12.0 * S
        let capsuleRect = CGRect(x: -length * 0.5, y: -width * 0.5, width: length, height: width)
        let capsulePath = Path(roundedRect: capsuleRect, cornerRadius: width * 0.5, style: .continuous)

        context.fill(
            capsulePath.offsetBy(dx: shadowOffset.width, dy: shadowOffset.height),
            with: .color(.black.opacity(isDark ? 0.38 : 0.14))
        )
        context.fill(capsulePath, with: .color(color))
        context.stroke(capsulePath, with: .color(.white), lineWidth: 1.25 * S)

        // Forward Directional Triangle Arrow
        let arrowCenterX = 3.9 * S
        var arrowPath = Path()
        arrowPath.move(to: CGPoint(x: arrowCenterX + 1.65 * S, y: 0))
        arrowPath.addLine(to: CGPoint(x: arrowCenterX - 1.45 * S, y: 2.25 * S))
        arrowPath.addLine(to: CGPoint(x: arrowCenterX - 1.45 * S, y: -2.25 * S))
        arrowPath.closeSubpath()
        context.fill(arrowPath, with: .color(.white))

        // Upright Line Badge ("1" or "2")
        var textCtx = context
        textCtx.translateBy(x: -2.4 * S, y: 0)
        textCtx.rotate(by: .radians(-trackAngleRadians))
        textCtx.draw(resolvedBadge, at: .zero, anchor: .center)
    }

    // MARK: - Local Silhouette Vector Paths

    private static func bulletTrainBodyPath(
        halfWidth hw: CGFloat,
        noseLength noseLen: CGFloat,
        tailLength tailLen: CGFloat,
        noseCurvePull: CGFloat
    ) -> Path {
        Path { p in
            let noseTipX = noseLen
            let shoulderX = noseLen * 0.14
            let tailX = -tailLen
            let tailCorner = min(2.2 * (hw / 4.1), hw * 0.55)
            let tailBodyEndX = tailX + tailCorner

            p.move(to: CGPoint(x: tailBodyEndX, y: -hw))
            p.addLine(to: CGPoint(x: shoulderX, y: -hw))
            p.addCurve(
                to: CGPoint(x: noseTipX, y: 0),
                control1: CGPoint(x: noseLen * noseCurvePull, y: -hw),
                control2: CGPoint(x: noseTipX, y: -hw * 0.36)
            )
            p.addCurve(
                to: CGPoint(x: shoulderX, y: hw),
                control1: CGPoint(x: noseTipX, y: hw * 0.36),
                control2: CGPoint(x: noseLen * noseCurvePull, y: hw)
            )
            p.addLine(to: CGPoint(x: tailBodyEndX, y: hw))
            p.addQuadCurve(
                to: CGPoint(x: tailX, y: hw - tailCorner),
                control: CGPoint(x: tailX, y: hw)
            )
            p.addLine(to: CGPoint(x: tailX, y: -hw + tailCorner))
            p.addQuadCurve(
                to: CGPoint(x: tailBodyEndX, y: -hw),
                control: CGPoint(x: tailX, y: -hw)
            )
            p.closeSubpath()
        }
    }

    private static func n700VisorPath(scale S: CGFloat) -> Path {
        Path { p in
            let baseX = 2.6 * S
            let outerApexX = 4.8 * S
            let innerApexX = 3.2 * S
            let span = 2.5 * S
            p.move(to: CGPoint(x: baseX, y: -span))
            p.addQuadCurve(to: CGPoint(x: baseX, y: span), control: CGPoint(x: outerApexX, y: 0))
            p.addQuadCurve(to: CGPoint(x: baseX, y: -span), control: CGPoint(x: innerApexX, y: 0))
            p.closeSubpath()
        }
    }

    private static func dualHeadlightConesPath(
        lampOffset: CGFloat,
        outerFlare: CGFloat,
        innerFlare: CGFloat,
        lampX: CGFloat,
        coneEndX: CGFloat,
        scale S: CGFloat
    ) -> Path {
        Path { p in
            let ly = -lampOffset
            p.move(to: CGPoint(x: lampX, y: ly - 0.5 * S))
            p.addLine(to: CGPoint(x: coneEndX, y: ly - outerFlare))
            p.addLine(to: CGPoint(x: coneEndX, y: ly + innerFlare))
            p.addLine(to: CGPoint(x: lampX, y: ly + 0.5 * S))
            p.closeSubpath()

            let ry = lampOffset
            p.move(to: CGPoint(x: lampX, y: ry - 0.5 * S))
            p.addLine(to: CGPoint(x: coneEndX, y: ry - innerFlare))
            p.addLine(to: CGPoint(x: coneEndX, y: ry + outerFlare))
            p.addLine(to: CGPoint(x: lampX, y: ry + 0.5 * S))
            p.closeSubpath()
        }
    }

    private static func deltaChevronPath(
        halfWidth hw: CGFloat,
        tipOffset: CGFloat,
        tailOffset: CGFloat,
        notchOffset: CGFloat
    ) -> Path {
        Path { p in
            p.move(to: CGPoint(x: tipOffset, y: 0))
            p.addLine(to: CGPoint(x: -tailOffset, y: hw))
            p.addLine(to: CGPoint(x: -notchOffset, y: 0))
            p.addLine(to: CGPoint(x: -tailOffset, y: -hw))
            p.closeSubpath()
        }
    }

    // MARK: - Option B Corridor Specs (All 3 Silhouettes Sampled, Lead Units Only)

    private struct TrainSlot {
        let offsetFraction: CGFloat
        let style: WidgetTrainStyle
    }

    private struct CorridorSpec {
        let isLine1: Bool
        let gauge: CGFloat
        let tieFlowSpeed: CGFloat
        let trainSpeed: CGFloat
        let direction: CGFloat
        let trains: [TrainSlot]
        let normalizedPoints: [CGPoint]
    }

    private static let corridorSpecs: [CorridorSpec] = [
        // 1. Upper-left -> Upper-mid right (1 Line Green: Aero + Chevrons)
        CorridorSpec(
            isLine1: true,
            gauge: 8.0,
            tieFlowSpeed: 22,
            trainSpeed: 64,
            direction: 1,
            trains: [
                TrainSlot(offsetFraction: 0.14, style: .aeroN700),
                TrainSlot(offsetFraction: 0.64, style: .chevrons),
            ],
            normalizedPoints: sampleCubic(
                p0: CGPoint(x: -0.12, y: 0.12),
                p1: CGPoint(x: 0.28, y: 0.07),
                p2: CGPoint(x: 0.64, y: 0.22),
                p3: CGPoint(x: 1.12, y: 0.35)
            )
        ),
        // 2. Mid-upper left -> Top-right behind card top (2 Line Blue: 2▼ Puck + Aero)
        CorridorSpec(
            isLine1: false,
            gauge: 8.4,
            tieFlowSpeed: -18,
            trainSpeed: 52,
            direction: -1,
            trains: [
                TrainSlot(offsetFraction: 0.46, style: .linePucks),
                TrainSlot(offsetFraction: 0.96, style: .aeroN700),
            ],
            normalizedPoints: sampleCubic(
                p0: CGPoint(x: -0.12, y: 0.35),
                p1: CGPoint(x: 0.24, y: 0.45),
                p2: CGPoint(x: 0.62, y: 0.20),
                p3: CGPoint(x: 1.12, y: 0.10)
            )
        ),
        // 3. Center-lower S-curve behind Liquid Glass card (1 Line Green: Chevrons + Aero)
        CorridorSpec(
            isLine1: true,
            gauge: 8.4,
            tieFlowSpeed: 28,
            trainSpeed: 78,
            direction: 1,
            trains: [
                TrainSlot(offsetFraction: 0.76, style: .chevrons),
                TrainSlot(offsetFraction: 0.26, style: .aeroN700),
            ],
            normalizedPoints: sampleCubic(
                p0: CGPoint(x: -0.12, y: 0.66),
                p1: CGPoint(x: 0.28, y: 0.53),
                p2: CGPoint(x: 0.72, y: 0.78),
                p3: CGPoint(x: 1.12, y: 0.68)
            )
        ),
        // 4. Lower sweep below card (2 Line Blue: Aero + Chevrons)
        CorridorSpec(
            isLine1: false,
            gauge: 8.0,
            tieFlowSpeed: 16,
            trainSpeed: 58,
            direction: 1,
            trains: [
                TrainSlot(offsetFraction: 0.30, style: .aeroN700),
                TrainSlot(offsetFraction: 0.80, style: .chevrons),
            ],
            normalizedPoints: sampleCubic(
                p0: CGPoint(x: -0.12, y: 0.90),
                p1: CGPoint(x: 0.32, y: 0.95),
                p2: CGPoint(x: 0.68, y: 0.80),
                p3: CGPoint(x: 1.12, y: 0.89)
            )
        ),
        // 5. Left vertical-curving corridor (1 Line Green: 1▲ Puck)
        CorridorSpec(
            isLine1: true,
            gauge: 7.4,
            tieFlowSpeed: -21,
            trainSpeed: 70,
            direction: -1,
            trains: [
                TrainSlot(offsetFraction: 0.06, style: .linePucks),
            ],
            normalizedPoints: sampleCubic(
                p0: CGPoint(x: 0.13, y: -0.10),
                p1: CGPoint(x: 0.05, y: 0.34),
                p2: CGPoint(x: 0.23, y: 0.70),
                p3: CGPoint(x: 0.09, y: 1.10)
            )
        ),
    ]

    private static func sampleCubic(
        p0: CGPoint,
        p1: CGPoint,
        p2: CGPoint,
        p3: CGPoint,
        samples: Int = 110
    ) -> [CGPoint] {
        (0...samples).map { step in
            let t = CGFloat(step) / CGFloat(samples)
            let mt = 1.0 - t
            let mt2 = mt * mt
            let t2 = t * t
            let x = mt2 * mt * p0.x + 3.0 * mt2 * t * p1.x + 3.0 * mt * t2 * p2.x + t2 * t * p3.x
            let y = mt2 * mt * p0.y + 3.0 * mt2 * t * p1.y + 3.0 * mt * t2 * p2.y + t2 * t * p3.y
            return CGPoint(x: x, y: y)
        }
    }

    // MARK: - Viewport Pixel-Space Spline Cache

    private struct SampledPoint {
        let point: CGPoint
        let tangent: CGPoint
        let normal: CGPoint
    }

    private struct CachedPixelTrack {
        let samples: [SampledPoint]
        let cumulativeLengths: [CGFloat]
        let totalLength: CGFloat
        let centerPath: Path
        let leftRailPath: Path
        let rightRailPath: Path

        init(normalizedPoints: [CGPoint], size: CGSize, gauge: CGFloat) {
            let count = normalizedPoints.count
            var rawPoints: [CGPoint] = []
            rawPoints.reserveCapacity(count)
            var cum: [CGFloat] = []
            cum.reserveCapacity(count)

            for i in 0..<count {
                let pt = CGPoint(
                    x: normalizedPoints[i].x * size.width,
                    y: normalizedPoints[i].y * size.height
                )
                rawPoints.append(pt)
                if i == 0 {
                    cum.append(0)
                } else {
                    let prev = rawPoints[i - 1]
                    cum.append(cum[i - 1] + hypot(pt.x - prev.x, pt.y - prev.y))
                }
            }

            var builtSamples: [SampledPoint] = []
            builtSamples.reserveCapacity(count)
            for i in 0..<count {
                let prev = rawPoints[max(0, i - 1)]
                let next = rawPoints[min(count - 1, i + 1)]
                let dx = next.x - prev.x
                let dy = next.y - prev.y
                let len = max(1e-6, hypot(dx, dy))
                let tx = dx / len
                let ty = dy / len
                builtSamples.append(
                    SampledPoint(
                        point: rawPoints[i],
                        tangent: CGPoint(x: tx, y: ty),
                        normal: CGPoint(x: -ty, y: tx)
                    )
                )
            }

            let halfG = gauge * 0.5
            var cPath = Path()
            var lPath = Path()
            var rPath = Path()

            for (idx, s) in builtSamples.enumerated() {
                let lPt = CGPoint(
                    x: s.point.x - s.normal.x * halfG,
                    y: s.point.y - s.normal.y * halfG
                )
                let rPt = CGPoint(
                    x: s.point.x + s.normal.x * halfG,
                    y: s.point.y + s.normal.y * halfG
                )
                if idx == 0 {
                    cPath.move(to: s.point)
                    lPath.move(to: lPt)
                    rPath.move(to: rPt)
                } else {
                    cPath.addLine(to: s.point)
                    lPath.addLine(to: lPt)
                    rPath.addLine(to: rPt)
                }
            }

            self.samples = builtSamples
            self.cumulativeLengths = cum
            self.totalLength = max(1, cum.last ?? 1)
            self.centerPath = cPath
            self.leftRailPath = lPath
            self.rightRailPath = rPath
        }

        func sample(at distance: CGFloat) -> SampledPoint {
            guard let first = samples.first, let last = samples.last else {
                return SampledPoint(
                    point: .zero,
                    tangent: CGPoint(x: 1, y: 0),
                    normal: CGPoint(x: 0, y: 1)
                )
            }
            if distance <= 0 {
                return SampledPoint(
                    point: CGPoint(
                        x: first.point.x + first.tangent.x * distance,
                        y: first.point.y + first.tangent.y * distance
                    ),
                    tangent: first.tangent,
                    normal: first.normal
                )
            }
            if distance >= totalLength {
                let over = distance - totalLength
                return SampledPoint(
                    point: CGPoint(
                        x: last.point.x + last.tangent.x * over,
                        y: last.point.y + last.tangent.y * over
                    ),
                    tangent: last.tangent,
                    normal: last.normal
                )
            }

            var lo = 0
            var hi = cumulativeLengths.count - 1
            while lo < hi - 1 {
                let mid = (lo + hi) >> 1
                if cumulativeLengths[mid] <= distance {
                    lo = mid
                } else {
                    hi = mid
                }
            }

            let span = max(1e-6, cumulativeLengths[hi] - cumulativeLengths[lo])
            let frac = (distance - cumulativeLengths[lo]) / span
            let a = samples[lo]
            let b = samples[hi]
            return SampledPoint(
                point: CGPoint(
                    x: a.point.x + (b.point.x - a.point.x) * frac,
                    y: a.point.y + (b.point.y - a.point.y) * frac
                ),
                tangent: CGPoint(
                    x: a.tangent.x + (b.tangent.x - a.tangent.x) * frac,
                    y: a.tangent.y + (b.tangent.y - a.tangent.y) * frac
                ),
                normal: CGPoint(
                    x: a.normal.x + (b.normal.x - a.normal.x) * frac,
                    y: a.normal.y + (b.normal.y - a.normal.y) * frac
                )
            )
        }
    }

    private final class GeometryCache {
        private var cachedSize: CGSize = .zero
        private var cachedTracks: [CachedPixelTrack] = []

        func tracks(for size: CGSize) -> [CachedPixelTrack] {
            if abs(cachedSize.width - size.width) < 0.5,
               abs(cachedSize.height - size.height) < 0.5,
               !cachedTracks.isEmpty {
                return cachedTracks
            }
            let built = corridorSpecs.map { spec in
                CachedPixelTrack(normalizedPoints: spec.normalizedPoints, size: size, gauge: spec.gauge)
            }
            cachedSize = size
            cachedTracks = built
            return built
        }
    }
}

#Preview {
    AuthTransitTracksBackdropView()
}

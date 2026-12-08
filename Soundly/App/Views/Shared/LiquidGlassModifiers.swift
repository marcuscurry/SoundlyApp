import SwiftUI

struct LiquidGlassGroup<Content: View>: View {
    let spacing: CGFloat?
    @ViewBuilder var content: () -> Content

    init(spacing: CGFloat? = 10, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

struct SlidingLiquidGlassPicker<Option: Hashable>: View {
    struct Item: Identifiable {
        let title: String
        let value: Option
        var tint: Color? = nil
        var id: Option { value }
    }

    let items: [Item]
    @Binding var selection: Option
    var height: CGFloat = 42

    @Environment(\.colorScheme) private var colorScheme
    @State private var animatedSelection: Option
    @Namespace private var glassSelectionNamespace

    init(items: [Item], selection: Binding<Option>, height: CGFloat = 42) {
        self.items = items
        self._selection = selection
        self.height = height
        self._animatedSelection = State(initialValue: selection.wrappedValue)
    }

    var body: some View {
        ZStack {
            LiquidGlassGroup(spacing: 6) {
                HStack(spacing: 4) {
                    ForEach(items) { item in
                        let isSelected = animatedSelection == item.value
                        Button {
                            guard animatedSelection != item.value || selection != item.value else { return }
                            HapticFeedback.playImpact(style: .light)
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.76)) {
                                animatedSelection = item.value
                            }
                            if selection != item.value {
                                selection = item.value
                            }
                        } label: {
                            Text(item.title)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.secondary)
                                .opacity(isSelected ? 0 : 1)
                                .frame(maxWidth: .infinity)
                                .frame(height: height)
                                .contentShape(Capsule())
                                .background {
                                    if isSelected {
                                        slidingGlassThumb(tint: item.tint)
                                    }
                                }
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(4)
                .background(
                    Capsule()
                        .fill(Color.primary.opacity(0.06))
                )
                .overlay(
                    Capsule()
                        .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
                )
            }

            // Crisp top-surface label for the active option so glass refraction never washes it out
            HStack(spacing: 4) {
                ForEach(items) { item in
                    let isSelected = animatedSelection == item.value
                    Text(item.title)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.primary)
                        .shadow(
                            color: (colorScheme == .dark ? Color.black : Color.white).opacity(0.45),
                            radius: 1,
                            y: 0.5
                        )
                        .opacity(isSelected ? 1 : 0)
                        .scaleEffect(isSelected ? 1.02 : 0.98)
                        .frame(maxWidth: .infinity)
                        .frame(height: height)
                }
            }
            .padding(4)
            .allowsHitTesting(false)
        }
        .onChange(of: selection) { _, newValue in
            guard animatedSelection != newValue else { return }
            withAnimation(.spring(response: 0.34, dampingFraction: 0.76)) {
                animatedSelection = newValue
            }
        }
    }

    @ViewBuilder
    private func slidingGlassThumb(tint: Color?) -> some View {
        if #available(iOS 26.0, *) {
            let baseGlass: Glass = tint.map { Glass.regular.tint($0) } ?? Glass.regular
            Capsule()
                .fill(.clear)
                .glassEffect(baseGlass.interactive(), in: Capsule())
                .glassEffectID("slidingThumb", in: glassSelectionNamespace)
                .matchedGeometryEffect(id: "slidingThumbFrame", in: glassSelectionNamespace)
        } else {
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay {
                    if let tint {
                        Capsule().fill(tint.opacity(0.18))
                    }
                }
                .overlay {
                    Capsule()
                        .strokeBorder(
                            LinearGradient(
                                colors: [.white.opacity(0.65), .white.opacity(0.18)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1
                        )
                }
                .shadow(color: .black.opacity(0.10), radius: 6, y: 2)
                .matchedGeometryEffect(id: "slidingThumbFrame", in: glassSelectionNamespace)
        }
    }
}

extension View {
    @ViewBuilder
    func liquidGlassCapsule(
        tint: Color? = nil,
        interactive: Bool = true
    ) -> some View {
        if #available(iOS 26.0, *) {
            let baseGlass: Glass = tint.map { Glass.regular.tint($0) } ?? Glass.regular
            let configuredGlass = interactive ? baseGlass.interactive() : baseGlass
            self.glassEffect(configuredGlass, in: Capsule())
        } else {
            self
                .background {
                    ZStack {
                        Capsule()
                            .fill(.ultraThinMaterial)
                        if let tint {
                            Capsule()
                                .fill(tint.opacity(0.28))
                        }
                    }
                }
                .overlay {
                    Capsule()
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    .white.opacity(0.55),
                                    .white.opacity(0.14),
                                    .white.opacity(0.30),
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1
                        )
                }
                .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
        }
    }

    @ViewBuilder
    func liquidGlassCircle(
        tint: Color? = nil,
        interactive: Bool = true
    ) -> some View {
        if #available(iOS 26.0, *) {
            let baseGlass: Glass = tint.map { Glass.regular.tint($0) } ?? Glass.regular
            let configuredGlass = interactive ? baseGlass.interactive() : baseGlass
            self.glassEffect(configuredGlass, in: Circle())
        } else {
            self
                .background(.ultraThinMaterial, in: Circle())
                .overlay {
                    Circle()
                        .strokeBorder(.white.opacity(0.45), lineWidth: 1)
                }
                .shadow(color: .black.opacity(0.10), radius: 6, y: 2)
        }
    }

    @ViewBuilder
    func liquidGlassCard(
        cornerRadius: CGFloat = 28,
        tint: Color? = nil
    ) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(iOS 26.0, *) {
            let configuredGlass: Glass = tint.map { Glass.regular.tint($0) } ?? Glass.regular
            self.glassEffect(configuredGlass, in: shape)
        } else {
            self
                .background {
                    ZStack {
                        shape.fill(.ultraThinMaterial)
                        if let tint {
                            shape.fill(tint.opacity(0.14))
                        }
                    }
                }
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [
                                .white.opacity(0.45),
                                .white.opacity(0.10),
                                .white.opacity(0.22),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
                }
                .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
        }
    }
}

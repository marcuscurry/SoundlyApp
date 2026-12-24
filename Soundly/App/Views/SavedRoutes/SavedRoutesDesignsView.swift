import SwiftUI

/// Shared state & callbacks for the Saved Routes Map Commute Carousel + List experience.
struct SavedRoutesSharedContext {
    let savedRoutes: [SavedRoute]
    let activeRoutes: [SavedRoute]
    let lockedRoutes: [SavedRoute]
    let canAddAnotherRoute: Bool
    let isPro: Bool
    let showDebugControls: Bool
    let estimates: [String: SavedRouteEstimate]
    let errors: [String: String]
    let isLoadingEstimates: Bool

    let displaySymbol: (SavedRoute) -> SavedRouteSymbol
    let onSelectEdit: (SavedRoute) -> Void
    let onSwapDirection: (SavedRoute) -> Void
    let onSelectAdd: () -> Void
    let onDeleteRoute: (String) -> Void
    let onPresentPaywall: () -> Void
    let onRefresh: () async -> Void

    var isAtHardProCap: Bool {
        isPro && !canAddAnotherRoute
    }
}

// MARK: - Saved Routes Map Commute Switcher (Implementation 2)

struct SavedRoutesMapCarouselDesign: View {
    private static let addRouteCarouselID = "__soundly_add_route_card__"

    let context: SavedRoutesSharedContext

    @State private var isMapMode = false
    /// The map is created a beat after the tab appears (it sits under the list's material anyway),
    /// so the first switch from Home paints the list instantly instead of waiting on MapKit setup.
    @State private var isMapMounted = false
    @State private var recenterTrigger = 0
    @State private var needsRecenter = false
    @State private var focusedCarouselID: String?
    @State private var programmaticScrollSequence: UInt64 = 0
    @State private var previousActiveRouteIDs: [String] = []
    @AppStorage(SharedStore.departureAlertLeadMinutesKey, store: SharedStore.defaults)
    private var departureAlertLeadMinutes = SharedStore.defaultDepartureLeadMinutes
    private var tipStore = OnboardingTipStore.shared
    private var watchStore = TripWatchStore.shared

    private var hasActiveSavedRouteWatch: Bool {
        guard let active = watchStore.activeWatch else { return false }
        if case .savedRoute = active.source {
            return true
        }
        return false
    }

    private var effectiveDepartureLeadMinutes: Int {
        SharedStore.allowedDepartureLeadMinutes.contains(departureAlertLeadMinutes)
            ? departureAlertLeadMinutes
            : SharedStore.defaultDepartureLeadMinutes
    }

    private var showTrailingAddCard: Bool {
        // Show trailing Add / Pro-Unlock card unless Pro user has reached the 10-route max cap
        !context.isAtHardProCap
    }

    private var activeRoute: SavedRoute? {
        guard let focusedCarouselID else {
            return context.activeRoutes.first
        }
        if focusedCarouselID == Self.addRouteCarouselID {
            return nil
        }
        return context.activeRoutes.first(where: { $0.id == focusedCarouselID })
            ?? context.activeRoutes.first
    }

    private var isAddCardFocused: Bool {
        showTrailingAddCard && focusedCarouselID == Self.addRouteCarouselID
    }

    var body: some View {
        ZStack {
            if isMapMounted {
                SeattleTransitMapCanvas(
                route: activeRoute,
                bottomSafePadding: isMapMode ? 215 : 0,
                topSafePadding: 64,
                isInteractive: isMapMode,
                recenterTrigger: recenterTrigger,
                onNeedsRecenterChange: { needsRecenter = $0 }
            )
            .ignoresSafeArea()
            .transition(.opacity)
            } else {
                Color(.systemBackground).ignoresSafeArea()
            }

            if isMapMode {
                mapCarouselOverlay
                    .transition(
                        .asymmetric(
                            insertion: .opacity.combined(with: .move(edge: .bottom)),
                            removal: .opacity.combined(with: .move(edge: .bottom))
                        )
                    )
                    .zIndex(1)
            } else {
                cleanListOverlay
                    .transition(.opacity)
                    .zIndex(1)
            }
        }
        .animation(.smooth(duration: 0.38), value: isMapMode)
        .task {
            guard !isMapMounted else { return }
            // Wait for the tab-switch transition to finish before paying for MapKit setup.
            try? await Task.sleep(for: .milliseconds(350))
            withAnimation(.easeOut(duration: 0.2)) { isMapMounted = true }
        }
        .onAppear {
            let ids = context.activeRoutes.map(\.id)
            previousActiveRouteIDs = ids
            reconcileFocusedCarouselID(newIDs: ids, oldIDs: ids)
        }
        .onChange(of: context.activeRoutes.map(\.id)) { oldIDs, newIDs in
            previousActiveRouteIDs = newIDs
            reconcileFocusedCarouselID(newIDs: newIDs, oldIDs: oldIDs)
        }
        .onChange(of: context.isPro) {
            let ids = context.activeRoutes.map(\.id)
            reconcileFocusedCarouselID(newIDs: ids, oldIDs: ids)
        }
    }

    /// Strict Rules #3, #6, #7: Keeps `focusedCarouselID` deterministically bound to a valid active route
    /// (auto-focusing newly added routes, and clamping immediately on deletion or Pro downgrade).
    private func reconcileFocusedCarouselID(newIDs: [String], oldIDs: [String]) {
        guard !newIDs.isEmpty else {
            focusedCarouselID = nil
            isMapMode = false
            return
        }

        // Rule #6: If a brand-new route was just added, focus and highlight it immediately
        if newIDs.count > oldIDs.count,
           let newlyAddedID = newIDs.first(where: { !oldIDs.contains($0) }) {
            requestProgrammaticCarouselFocus(newlyAddedID)
            return
        }

        if let current = focusedCarouselID {
            if current == Self.addRouteCarouselID {
                if !showTrailingAddCard {
                    requestProgrammaticCarouselFocus(newIDs.last)
                }
                return
            }
            if !newIDs.contains(current) {
                requestProgrammaticCarouselFocus(newIDs.first)
            }
        } else {
            focusedCarouselID = newIDs.first
        }
    }

    private func requestProgrammaticCarouselFocus(_ id: String?) {
        focusedCarouselID = id
        programmaticScrollSequence &+= 1
    }

    // MARK: - List Mode

    private var cleanListOverlay: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                Text("Saved Routes")
                    .font(.largeTitle.bold())
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                Spacer(minLength: 4)

                #if DEBUG
                if context.showDebugControls {
                    DebugTierQuickTogglePill()
                }
                #endif

                if !context.activeRoutes.isEmpty {
                    Button {
                        HapticFeedback.playImpact(style: .light)
                        tipStore.dismiss(.savedRoutesMapAndSwap)
                        if focusedCarouselID == nil || focusedCarouselID == Self.addRouteCarouselID {
                            focusedCarouselID = context.activeRoutes.first?.id
                        }
                        isMapMode = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "map.fill")
                                .font(.caption.weight(.bold))
                            Text("Map")
                                .font(.caption.weight(.bold))
                        }
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .liquidGlassCapsule(interactive: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open map carousel")
                }

                if !context.savedRoutes.isEmpty {
                    Button {
                        Task { await context.onRefresh() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 36, height: 36)
                            .liquidGlassCircle(interactive: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Refresh route estimates")
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .padding(.bottom, 8)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    if let activeTip = tipStore.activeSavedRoutesTip(
                        hasActiveRoutes: !context.activeRoutes.isEmpty,
                        isPro: context.isPro,
                        allowWhenEmpty: tipStore.isDismissed(.homeSwipeToWatch),
                        hasActiveWatch: hasActiveSavedRouteWatch
                    ) {
                        if activeTip == .proLiveActivityPinned || activeTip == .departureLeadTimePrePrompt {
                            savedRouteWatchLeadTimeBubble(for: activeTip)
                        } else if activeTip == .savedRoutesMapAndSwap {
                            let hasRoutes = !context.activeRoutes.isEmpty
                            SoundlyGuideBubble(
                                title: "Saved Routes & Rail Map",
                                message: hasRoutes
                                    ? "Track door-to-door Link commutes with live wait and ride times."
                                    : "Save your frequent 1 Line or 2 Line trips for live door-to-door estimates.",
                                systemImage: "map.fill",
                                highlights: [
                                    GuideHighlightItem(
                                        id: "saved-routes-map",
                                        systemImage: "map.fill",
                                        title: "Interactive Rail Map",
                                        detailText: hasRoutes
                                            ? Text("Tap ")
                                                + Text("Map").fontWeight(.semibold)
                                                + Text(" above or tap any route card to view its rail corridor and swipe between routes.")
                                            : Text("Once saved, tap ")
                                                + Text("Map").fontWeight(.semibold)
                                                + Text(" or any route card to view your trip on the rail map and swipe between routes.")
                                    ),
                                    GuideHighlightItem(
                                        id: "saved-routes-swap",
                                        systemImage: "arrow.left.arrow.right",
                                        title: "1-Tap Reverse Direction",
                                        detailText: Text("Tap ")
                                            + Text(Image(systemName: "arrow.left.arrow.right")).fontWeight(.bold)
                                            + Text(" on a route card anytime to flip origin and destination.")
                                    ),
                                ],
                                primaryCTA: hasRoutes
                                    ? nil
                                    : GuidePrimaryCTA(
                                        title: "Create First Route",
                                        systemImage: "plus.circle.fill",
                                        action: {
                                            context.onSelectAdd()
                                        }
                                    ),
                                stepIndex: 4,
                                totalSteps: SoundlyGuideTip.totalGuidedSteps,
                                pointerEdge: hasRoutes ? .top : .bottom,
                                pointerAlignment: hasRoutes ? .trailing : .leading,
                                actionTitle: "Next",
                                onBack: {
                                    tipStore.rewindGuidedTour(from: .savedRoutesMapAndSwap)
                                },
                                onSkipTour: {
                                    tipStore.skipFirstTimeGuidedTour()
                                },
                                onDismiss: {
                                    tipStore.advanceGuidedTour(from: .savedRoutesMapAndSwap)
                                }
                            )
                        } else if activeTip == .milestoneFirstRoutePlanAndAlerts {
                            SoundlyGuideBubble(
                                title: "Plan Ahead & Commute Alerts",
                                message: "Your saved route is ready! Match future arrival schedules or automate weekday alerts:",
                                systemImage: "calendar.badge.clock",
                                highlights: [
                                    GuideHighlightItem(
                                        id: "milestone-route-plan",
                                        systemImage: "calendar.badge.clock",
                                        title: "Plan (Leave At & Arrive By)",
                                        detailText: Text("Tap ")
                                            + Text("Plan").fontWeight(.semibold)
                                            + Text(" on any route card to match a target time and compare earlier buffer trains.")
                                    ),
                                    GuideHighlightItem(
                                        id: "milestone-route-commute-alerts",
                                        systemImage: "clock.badge.exclamationmark.fill",
                                        title: "Recurring Commute Alerts",
                                        detailText: Text("Schedule automatic weekday “leave now” and delay alerts in ")
                                            + Text("Settings → Commute Alerts").fontWeight(.semibold)
                                            + Text(".")
                                    ),
                                ],
                                secondaryAction: GuideSecondaryAction(
                                    title: "Commute Alerts",
                                    systemImage: "bell.badge.fill",
                                    action: {
                                        tipStore.dismiss(.milestoneFirstRoutePlanAndAlerts)
                                        tipStore.requestNavigation(.openCommuteAlerts)
                                    }
                                ),
                                pointerEdge: .bottom,
                                pointerAlignment: .trailing,
                                onDismiss: {
                                    tipStore.dismiss(.milestoneFirstRoutePlanAndAlerts)
                                }
                            )
                        } else if activeTip == .proRoutesAndRideStats {
                            SoundlyGuideBubble(
                                title: "10 Routes, Rail Map & Ride Stats",
                                message: "Tap Map or any route card to swipe through up to 10 custom-emoji routes on the rail map, and view your Station Leaderboard in Account → Stats.",
                                systemImage: "sparkles",
                                tint: Color(red: 0.14, green: 0.62, blue: 0.42),
                                badgeText: "PRO",
                                pointerEdge: .top,
                                pointerAlignment: .leading,
                                onDismiss: {
                                    tipStore.dismiss(.proRoutesAndRideStats)
                                }
                            )
                        }
                    }

                    SavedRoutesListSectionContent(
                        context: context,
                        selectedRouteID: activeRoute?.id,
                        onTapRoute: { route in
                            tipStore.dismiss(.savedRoutesMapAndSwap)
                            focusedCarouselID = route.id
                            isMapMode = true
                        },
                        onRouteSwapped: { route in
                            tipStore.dismiss(.savedRoutesMapAndSwap)
                            focusedCarouselID = route.id
                        }
                    )
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 20)
            }
            .refreshable {
                await context.onRefresh()
            }
        }
        .background(.regularMaterial)
    }

    // MARK: - Map Carousel Mode

    private var mapCarouselOverlay: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    HapticFeedback.playImpact(style: .light)
                    isMapMode = false
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.left")
                            .font(.caption.weight(.bold))
                        Text("All Routes")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .liquidGlassCapsule(interactive: true)
                }
                .buttonStyle(.plain)

                Spacer(minLength: 4)

                #if DEBUG
                if context.showDebugControls {
                    DebugTierQuickTogglePill()
                }
                #endif

                if needsRecenter {
                    Button {
                        HapticFeedback.playImpact(style: .light)
                        recenterTrigger &+= 1
                    } label: {
                        Image(systemName: "location.viewfinder")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 36, height: 36)
                            .liquidGlassCircle(interactive: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Re-center on route")
                    .transition(.scale.combined(with: .opacity))
                }

                Button {
                    Task { await context.onRefresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 36, height: 36)
                        .liquidGlassCircle(interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Refresh route estimates")
            }
            .animation(.smooth(duration: 0.25), value: needsRecenter)
            .padding(.horizontal, 16)
            .padding(.top, 6)

            if let mapWatchTip = tipStore.activeSavedRoutesWatchOverlayTip(hasActiveWatch: hasActiveSavedRouteWatch) {
                savedRouteWatchLeadTimeBubble(for: mapWatchTip)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            Spacer(minLength: 12)

            if context.activeRoutes.isEmpty {
                SavedRoutesEmptyHeroCard(onAddFirstRoute: context.onSelectAdd)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            } else {
                VStack(spacing: 8) {
                    // Strict Rule #3: ScrollViewReader guarantees initial scroll offset on Map Mode mount
                    // matches `focusedCarouselID` 1:1 so the visible card and map corridor can never desync.
                    ScrollViewReader { scrollProxy in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(alignment: .bottom, spacing: 10) {
                                ForEach(context.activeRoutes) { route in
                                    let lineColor = SeattleTransitMapCanvas.lineColor(for: route.transitMethod)
                                    SavedRouteTripPlannerContent(
                                        route: route,
                                        displaySymbol: context.displaySymbol(route),
                                        estimate: context.estimates[route.id],
                                        errorMessage: context.errors[route.id],
                                        isLoading: context.isLoadingEstimates,
                                        onEdit: {
                                            context.onSelectEdit(route)
                                        },
                                        onSwapDirection: {
                                            context.onSwapDirection(route)
                                        }
                                    )
                                    .padding(15)
                                    .liquidGlassCard(cornerRadius: 24, tint: lineColor.opacity(0.12))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                                            .strokeBorder(lineColor.opacity(0.32), lineWidth: 1)
                                    }
                                    .containerRelativeFrame(.horizontal)
                                    .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                                        content
                                            .scaleEffect(x: 1.0, y: phase.isIdentity ? 1.0 : 0.94, anchor: .bottom)
                                    }
                                    .id(route.id)
                                }

                                if showTrailingAddCard {
                                    AddNewRouteCarouselCard(
                                        canAddAnotherRoute: context.canAddAnotherRoute,
                                        onTap: {
                                            if context.canAddAnotherRoute {
                                                context.onSelectAdd()
                                            } else {
                                                context.onPresentPaywall()
                                            }
                                        }
                                    )
                                    .containerRelativeFrame(.horizontal)
                                    .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                                        content
                                            .scaleEffect(x: 1.0, y: phase.isIdentity ? 1.0 : 0.94, anchor: .bottom)
                                    }
                                    .id(Self.addRouteCarouselID)
                                }
                            }
                            .scrollTargetLayout()
                        }
                        .scrollTargetBehavior(.viewAligned)
                        .scrollPosition(id: $focusedCarouselID)
                        .contentMargins(.horizontal, 28, for: .scrollContent)
                        .fixedSize(horizontal: false, vertical: true)
                        .onAppear {
                            let target = focusedCarouselID ?? context.activeRoutes.first?.id
                            if let target {
                                focusedCarouselID = target
                                DispatchQueue.main.async {
                                    scrollProxy.scrollTo(target, anchor: .center)
                                }
                            }
                        }
                        .onChange(of: programmaticScrollSequence) {
                            if let target = focusedCarouselID {
                                withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                                    scrollProxy.scrollTo(target, anchor: .center)
                                }
                            }
                        }
                    }

                    carouselPageDots
                }
                .padding(.bottom, 6)
            }
        }
        .onAppear {
            if focusedCarouselID == nil {
                focusedCarouselID = context.activeRoutes.first?.id
            }
        }
        .onChange(of: focusedCarouselID) { _, newValue in
            if newValue != nil {
                HapticFeedback.playImpact(style: .light)
            }
        }
    }

    @ViewBuilder
    private func savedRouteWatchLeadTimeBubble(for tip: SoundlyGuideTip) -> some View {
        let isDedicatedLeadPrompt = (tip == .departureLeadTimePrePrompt)
        let leadMins = effectiveDepartureLeadMinutes
        SoundlyGuideBubble(
            title: isDedicatedLeadPrompt
                ? "\(leadMins)m Departure Alert Scheduled"
                : "Pinned to Dynamic Island · \(leadMins)m Alert",
            messageText: isDedicatedLeadPrompt
                ? Text("Soundly notifies you ")
                    + Text("\(leadMins) min").fontWeight(.semibold)
                    + Text(" before departure. Tune ")
                    + Text("2m / 5m / 10m / 15m").fontWeight(.semibold)
                    + Text(" lead time anytime in Settings → Alerts & Permissions.")
                : Text("Live countdown active on your Lock Screen & Dynamic Island, with a ")
                    + Text("\(leadMins)m").fontWeight(.semibold)
                    + Text(" “Leave Soon” alert (tune ")
                    + Text("2m / 5m / 10m / 15m").fontWeight(.semibold)
                    + Text(" in Settings → Alerts & Permissions)."),
            systemImage: "bell.badge.fill",
            tint: Color(red: 0.14, green: 0.62, blue: 0.42),
            secondaryAction: GuideSecondaryAction(
                title: "Tune Lead Time",
                systemImage: "slider.horizontal.3",
                action: {
                    tipStore.dismiss(.proLiveActivityPinned)
                    tipStore.dismiss(.departureLeadTimePrePrompt)
                    tipStore.requestNavigation(.openAlertsAndPermissions)
                }
            ),
            pointerEdge: .none,
            onDismiss: {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                    tipStore.dismiss(.proLiveActivityPinned)
                    tipStore.dismiss(.departureLeadTimePrePrompt)
                }
            }
        )
        .task {
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                tipStore.dismiss(.proLiveActivityPinned)
                tipStore.dismiss(.departureLeadTimePrePrompt)
            }
        }
    }

    // MARK: - Minimal Carousel Page Indicator

    private var carouselPageDots: some View {
        HStack(spacing: 6) {
            ForEach(context.activeRoutes) { route in
                let isCurrent = !isAddCardFocused && (activeRoute?.id == route.id)
                Capsule()
                    .fill(isCurrent ? Color.primary : Color.primary.opacity(0.25))
                    .frame(width: isCurrent ? 16 : 6, height: 6)
                    .onTapGesture {
                        HapticFeedback.playImpact(style: .light)
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                            requestProgrammaticCarouselFocus(route.id)
                        }
                    }
            }

            if showTrailingAddCard {
                Image(systemName: "plus")
                    .font(.system(size: 8, weight: .heavy))
                    .foregroundStyle(isAddCardFocused ? Color.accentColor : Color.primary.opacity(0.4))
                    .onTapGesture {
                        HapticFeedback.playImpact(style: .light)
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                            requestProgrammaticCarouselFocus(Self.addRouteCarouselID)
                        }
                    }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .liquidGlassCapsule(interactive: false)
        .animation(.spring(response: 0.28, dampingFraction: 0.82), value: focusedCarouselID)
    }
}

// MARK: - Trailing "+ Add New Route" Carousel Card

private struct AddNewRouteCarouselCard: View {
    let canAddAnotherRoute: Bool
    let onTap: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(Color.accentColor.opacity(0.16))
                        .frame(width: 34, height: 34)
                    Image(systemName: canAddAnotherRoute ? "plus" : "sparkles")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.tint)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(canAddAnotherRoute ? "Add a Saved Route" : "Save Up to \(ProAccessRules.proSavedRouteLimit) Routes")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.primary)
                        if !canAddAnotherRoute {
                            ProFeatureBadge()
                        }
                    }

                    Text(
                        canAddAnotherRoute
                            ? "Pin another 1 Line or 2 Line trip to swipe on the map."
                            : "Upgrade to Soundly Pro to pin up to \(ProAccessRules.proSavedRouteLimit) Link routes."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }

            Button {
                HapticFeedback.playImpact(style: .light)
                onTap()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: canAddAnotherRoute ? "plus.circle.fill" : "lock.open.fill")
                        .font(.caption.weight(.bold))
                    Text(canAddAnotherRoute ? "Create New Route" : "Unlock Soundly Pro")
                        .font(.caption.weight(.bold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .liquidGlassCapsule(tint: .accentColor, interactive: true)
            }
            .buttonStyle(.plain)
        }
        .padding(15)
        .liquidGlassCard(cornerRadius: 24, tint: Color.accentColor.opacity(0.12))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.32), lineWidth: 1)
        }
    }
}

// MARK: - Route List Content (List Mode)

struct SavedRoutesListSectionContent: View {
    let context: SavedRoutesSharedContext
    var selectedRouteID: String? = nil
    let onTapRoute: (SavedRoute) -> Void
    var onRouteSwapped: ((SavedRoute) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if context.savedRoutes.isEmpty {
                SavedRoutesEmptyHeroCard(onAddFirstRoute: context.onSelectAdd)
            } else {
                tierCapacityHeaderRow

                VStack(spacing: 13) {
                    ForEach(context.activeRoutes) { route in
                        SavedRouteCard(
                            route: route,
                            displaySymbol: context.displaySymbol(route),
                            estimate: context.estimates[route.id],
                            errorMessage: context.errors[route.id],
                            isLoading: context.isLoadingEstimates,
                            isSelectedHighlight: selectedRouteID == route.id,
                            onTapCard: {
                                HapticFeedback.playImpact(style: .light)
                                onTapRoute(route)
                            },
                            onEdit: {
                                context.onSelectEdit(route)
                            },
                            onSwapDirection: {
                                onRouteSwapped?(route)
                                context.onSwapDirection(route)
                            }
                        )
                        .contextMenu {
                            Button {
                                onRouteSwapped?(route)
                                context.onSwapDirection(route)
                            } label: {
                                Label("Swap Direction", systemImage: "arrow.left.arrow.right")
                            }

                            Button {
                                context.onSelectEdit(route)
                            } label: {
                                Label("Edit Route", systemImage: "pencil")
                            }

                            Button(role: .destructive) {
                                context.onDeleteRoute(route.id)
                            } label: {
                                Label("Delete Route", systemImage: "trash")
                            }
                        }
                    }
                }

                if !context.lockedRoutes.isEmpty {
                    lockedRoutesSection
                }

                addRouteFooterCard
            }
        }
    }

    @ViewBuilder
    private var tierCapacityHeaderRow: some View {
        if !context.isPro {
            HStack {
                Text("\(min(context.savedRoutes.count, ProAccessRules.freeSavedRouteLimit)) of \(ProAccessRules.freeSavedRouteLimit) free routes active")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    context.onPresentPaywall()
                } label: {
                    HStack(spacing: 5) {
                        Text("Up to \(ProAccessRules.proSavedRouteLimit)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tint)
                        ProFeatureBadge()
                    }
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 4)
        } else {
            HStack {
                Text("\(min(context.savedRoutes.count, ProAccessRules.proSavedRouteLimit)) of \(ProAccessRules.proSavedRouteLimit) routes saved")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 4)
        }
    }

    private var lockedRoutesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("Saved with Soundly Pro")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                ProFeatureBadge()
                Spacer()
            }
            .padding(.horizontal, 4)

            ForEach(context.lockedRoutes) { route in
                Button {
                    HapticFeedback.playImpact(style: .light)
                    context.onPresentPaywall()
                } label: {
                    LockedSavedRouteCard(route: route)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button(role: .destructive) {
                        context.onDeleteRoute(route.id)
                    } label: {
                        Label("Delete Route", systemImage: "trash")
                    }
                }
            }
        }
        .padding(.top, 2)
    }

    @ViewBuilder
    private var addRouteFooterCard: some View {
        if context.isAtHardProCap {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)

                Text("Maximum of \(ProAccessRules.proSavedRouteLimit) saved routes reached. Remove a route to add another.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer(minLength: 0)
            }
            .padding(16)
            .background(
                Color(.secondarySystemBackground).opacity(0.75),
                in: RoundedRectangle(cornerRadius: 22, style: .continuous)
            )
            .padding(.top, 2)
        } else {
            Button {
                HapticFeedback.playImpact(style: .light)
                if context.canAddAnotherRoute {
                    context.onSelectAdd()
                } else {
                    context.onPresentPaywall()
                }
            } label: {
                HStack(spacing: 14) {
                    ZStack {
                        Circle()
                            .fill(Color.accentColor.opacity(0.16))
                            .frame(width: 42, height: 42)
                        Image(systemName: context.canAddAnotherRoute ? "plus" : "lock.fill")
                            .font(.body.weight(.bold))
                            .foregroundStyle(.tint)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(context.canAddAnotherRoute ? "Add New Route" : "Save Up to \(ProAccessRules.proSavedRouteLimit) Routes")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.primary)
                            if !context.canAddAnotherRoute {
                                ProFeatureBadge()
                            }
                        }

                        Text(
                            context.canAddAnotherRoute
                                ? "Save another 1 Line or 2 Line stop-to-stop trip"
                                : "Unlock up to \(ProAccessRules.proSavedRouteLimit) saved routes with Soundly Pro"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 6)

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                }
                .padding(16)
                .background(
                    Color(.secondarySystemBackground),
                    in: RoundedRectangle(cornerRadius: 24, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(
                            Color.accentColor.opacity(0.32),
                            style: StrokeStyle(lineWidth: 1.2, dash: [6, 4])
                        )
                }
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
        }
    }
}

// MARK: - Empty State Hero Card

struct SavedRoutesEmptyHeroCard: View {
    let onAddFirstRoute: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(0.16))
                    .frame(width: 54, height: 54)
                Image(systemName: "point.topleft.down.curvedto.point.bottomright.up")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.tint)
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("Door-to-door Link estimates.")
                    .font(.title2.bold())
                Text("Pin your frequent 1 Line or 2 Line trips — like Home to Westlake or UW to SeaTac — to see live wait plus ride time in one glance.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Button {
                HapticFeedback.playImpact(style: .light)
                onAddFirstRoute()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "plus")
                        .font(.subheadline.weight(.bold))
                    Text("Add Your First Route")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .liquidGlassCapsule(tint: .accentColor, interactive: true)
            }
            .buttonStyle(.plain)
        }
        .padding(22)
        .background(
            LinearGradient(
                colors: [
                    Color(.secondarySystemBackground),
                    Color.accentColor.opacity(0.14),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 26, style: .continuous)
        )
    }
}

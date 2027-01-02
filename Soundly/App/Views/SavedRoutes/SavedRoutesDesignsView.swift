import CoreLocation
import SwiftUI
import UIKit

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
    let userLocation: CLLocation?
    let isLocationAuthorized: Bool
    let onRequestLocation: () -> Void

    let displaySymbol: (SavedRoute) -> SavedRouteSymbol
    let onSelectEdit: (SavedRoute) -> Void
    let onSwapDirection: (SavedRoute) -> Void
    let onSelectAdd: () -> Void
    let onDeleteRoute: (String) -> Void
    let onTogglePinRoute: (String) -> Void
    let onCommitRouteOrder: ([String]) -> Void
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
    @State private var routePendingDeletion: SavedRoute?
    @State private var scrollLockController = SavedRoutesScrollLockController()
    @AppStorage(SharedStore.sortSavedRoutesByNearestKey, store: SharedStore.defaults)
    private var sortByNearest = false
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

    private var displayedActiveRoutes: [SavedRoute] {
        guard sortByNearest else { return context.activeRoutes }
        return SavedRoute.sortedByNearestOrigin(context.activeRoutes, to: context.userLocation)
    }

    private var nearestOriginStationID: String? {
        guard sortByNearest else { return nil }
        return SavedRoute.nearestOriginStationID(in: context.activeRoutes, to: context.userLocation)
    }

    private var activeRoute: SavedRoute? {
        guard let focusedCarouselID else {
            return displayedActiveRoutes.first
        }
        if focusedCarouselID == Self.addRouteCarouselID {
            return nil
        }
        return displayedActiveRoutes.first(where: { $0.id == focusedCarouselID })
            ?? displayedActiveRoutes.first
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
            let ids = displayedActiveRoutes.map(\.id)
            previousActiveRouteIDs = ids
            reconcileFocusedCarouselID(newIDs: ids, oldIDs: ids)
            if sortByNearest {
                context.onRequestLocation()
            }
        }
        .onChange(of: displayedActiveRoutes.map(\.id)) { oldIDs, newIDs in
            previousActiveRouteIDs = newIDs
            reconcileFocusedCarouselID(newIDs: newIDs, oldIDs: oldIDs)
        }
        .onChange(of: context.isPro) {
            let ids = displayedActiveRoutes.map(\.id)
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
                            focusedCarouselID = displayedActiveRoutes.first?.id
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
                        savedRoutesTipView(for: activeTip)
                    }

                    if context.savedRoutes.isEmpty {
                        SavedRoutesEmptyHeroCard(onAddFirstRoute: context.onSelectAdd)
                    } else {
                        listCapacityHeaderRow
                            .padding(.horizontal, 4)

                        InteractiveSavedRoutesStack(
                            routes: displayedActiveRoutes,
                            selectedRouteID: activeRoute?.id,
                            nearestOriginStationID: nearestOriginStationID,
                            canReorder: !sortByNearest && displayedActiveRoutes.count > 1,
                            context: context,
                            scrollLockController: scrollLockController,
                            onTapRoute: { route in
                                HapticFeedback.playImpact(style: .light)
                                tipStore.dismiss(.savedRoutesMapAndSwap)
                                focusedCarouselID = route.id
                                isMapMode = true
                            },
                            onSwapRoute: { route in
                                tipStore.dismiss(.savedRoutesMapAndSwap)
                                focusedCarouselID = route.id
                                context.onSwapDirection(route)
                            },
                            onRequestDelete: { route in
                                HapticFeedback.playImpact(style: .light)
                                routePendingDeletion = route
                            }
                        )

                        if !context.lockedRoutes.isEmpty {
                            SavedRoutesLockedSection(context: context)
                        }

                        SavedRoutesAddFooterCard(context: context)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 20)
                .background(SavedRoutesScrollLockBridge(controller: scrollLockController))
            }
            .accessibilityIdentifier("saved-routes-list-scroll")
            .refreshable {
                await context.onRefresh()
            }
            .alert(
                "Delete Route?",
                isPresented: Binding(
                    get: { routePendingDeletion != nil },
                    set: { if !$0 { routePendingDeletion = nil } }
                ),
                presenting: routePendingDeletion
            ) { route in
                Button("Delete", role: .destructive) {
                    context.onDeleteRoute(route.id)
                    routePendingDeletion = nil
                }
                Button("Cancel", role: .cancel) {
                    routePendingDeletion = nil
                }
            } message: { route in
                Text("Remove \"\(route.title)\" from your saved routes? Any commute alerts for this route will also be removed.")
            }
        }
        .background(.regularMaterial)
    }

    @ViewBuilder
    private var listCapacityHeaderRow: some View {
        HStack(spacing: 8) {
            if !context.isPro {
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
            } else {
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("\(min(context.savedRoutes.count, ProAccessRules.proSavedRouteLimit)) of \(ProAccessRules.proSavedRouteLimit) routes saved")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    if context.activeRoutes.count > 1 {
                        Text(
                            sortByNearest
                                ? (context.isLocationAuthorized ? "Sorted by nearest station" : "Allow Location for Nearest")
                                : "Hold to reorder · Swipe to pin"
                        )
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(sortByNearest ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                    }
                }

                Spacer(minLength: 8)

                if context.activeRoutes.count > 1 {
                    Button {
                        HapticFeedback.playImpact(style: .light)
                        let nextValue = !sortByNearest
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                            sortByNearest = nextValue
                        }
                        if nextValue {
                            context.onRequestLocation()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: sortByNearest ? "location.fill" : "location")
                                .font(.system(size: 10.5, weight: .bold))
                            Text("Nearest")
                                .font(.caption.weight(.bold))
                        }
                        .foregroundStyle(sortByNearest ? .white : .primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .liquidGlassCapsule(
                            tint: sortByNearest ? .accentColor : nil,
                            interactive: true
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("saved-routes-nearest-toggle")
                    .accessibilityLabel("Sort by nearest station")
                    .accessibilityValue(sortByNearest ? "On" : "Off")
                }
            }
        }
    }

    @ViewBuilder
    private func savedRoutesTipView(for activeTip: SoundlyGuideTip) -> some View {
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
                badgeText: ProAccessRules.isPaywallEnabled ? "PRO" : nil,
                pointerEdge: .top,
                pointerAlignment: .leading,
                onDismiss: {
                    tipStore.dismiss(.proRoutesAndRideStats)
                }
            )
        }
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
                                ForEach(displayedActiveRoutes) { route in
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

// MARK: - Synchronous Scroll Lock & Edge Auto-Scroll Bridge (List Mode Only)

/// Coordinates synchronous `UIScrollView` locking the exact instant a card lifts for reordering
/// or locks onto a horizontal swipe, preventing UIKit's scroll pan recognizer from ever stealing
/// the gesture, and drives smooth edge auto-scrolling when dragging near the top/bottom viewport.
@MainActor
final class SavedRoutesScrollLockController {
    weak var scrollView: UIScrollView?
    private var lockCount = 0

    func lockScrolling() {
        lockCount += 1
        if let scrollView {
            scrollView.isScrollEnabled = false
        }
    }

    func unlockScrolling() {
        lockCount = max(0, lockCount - 1)
        if lockCount == 0, let scrollView {
            scrollView.isScrollEnabled = true
        }
    }

    func forceUnlockAll() {
        lockCount = 0
        scrollView?.isScrollEnabled = true
    }

    /// Nudges `scrollView.contentOffset.y` smoothly when the dragged finger approaches the top or
    /// bottom edge of the visible scroll viewport, returning the exact delta scrolled (in points).
    func autoScrollStep(fingerGlobalY: CGFloat) -> CGFloat {
        guard let scrollView else { return 0 }
        let viewportInScreen = scrollView.convert(scrollView.bounds, to: nil)
        let edgeZone: CGFloat = 78
        let maxSpeed: CGFloat = 7.5

        let minOffsetY = -scrollView.adjustedContentInset.top
        let maxOffsetY = max(
            minOffsetY,
            scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom
        )
        guard maxOffsetY > minOffsetY + 1 else { return 0 }

        var desiredDelta: CGFloat = 0
        if fingerGlobalY < viewportInScreen.minY + edgeZone {
            let progress = min(1, max(0, (viewportInScreen.minY + edgeZone - fingerGlobalY) / edgeZone))
            desiredDelta = -progress * maxSpeed
        } else if fingerGlobalY > viewportInScreen.maxY - edgeZone {
            let progress = min(1, max(0, (fingerGlobalY - (viewportInScreen.maxY - edgeZone)) / edgeZone))
            desiredDelta = progress * maxSpeed
        }
        guard abs(desiredDelta) > 0.15 else { return 0 }

        let oldY = scrollView.contentOffset.y
        let clampedY = min(maxOffsetY, max(minOffsetY, oldY + desiredDelta))
        let appliedDelta = clampedY - oldY
        guard abs(appliedDelta) > 0.05 else { return 0 }

        scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: clampedY), animated: false)
        return appliedDelta
    }
}

private struct SavedRoutesScrollLockBridge: UIViewRepresentable {
    let controller: SavedRoutesScrollLockController

    func makeUIView(context: Context) -> ScrollResolverView {
        let view = ScrollResolverView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.onResolveScrollView = { [weak controller] scrollView in
            controller?.scrollView = scrollView
        }
        return view
    }

    func updateUIView(_ uiView: ScrollResolverView, context: Context) {
        uiView.onResolveScrollView = { [weak controller] scrollView in
            controller?.scrollView = scrollView
        }
        uiView.resolveEnclosingScrollView()
    }

    final class ScrollResolverView: UIView {
        var onResolveScrollView: ((UIScrollView?) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            resolveEnclosingScrollView()
        }

        func resolveEnclosingScrollView() {
            var current = superview
            while let view = current {
                if let scrollView = view as? UIScrollView {
                    onResolveScrollView?(scrollView)
                    return
                }
                current = view.superview
            }
        }
    }
}

// MARK: - Card Height Measurement Preference Key

private struct SavedRouteCardHeightsPreferenceKey: PreferenceKey {
    nonisolated(unsafe) static var defaultValue: [String: CGFloat] = [:]

    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

// MARK: - Interactive Reorder + Swipe Card Stack (List Mode Only)

/// Industry-standard, zero-jump interactive card reorder and swipe stack:
/// - Holding any card (~0.22s) visually lifts the live card itself (no dark UIKit drag box) with a
///   subtle drop shadow, medium haptic, and synchronous scroll lock.
/// - Dragging vertically physically glides sibling cards smoothly into vacated slots using pure
///   slot-midpoint geometry while keeping the lifted card pixel-locked under your finger.
/// - Releasing smoothly settles the card into its landing slot and commits atomically with 0px jump.
/// - Swiping right reveals amber Pin/Unpin (full-swipe enabled); swiping left reveals red Delete.
private struct InteractiveSavedRoutesStack: View {
    private static let cardSpacing: CGFloat = 13

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    let routes: [SavedRoute]
    let selectedRouteID: String?
    let nearestOriginStationID: String?
    let canReorder: Bool
    let context: SavedRoutesSharedContext
    let scrollLockController: SavedRoutesScrollLockController
    let onTapRoute: (SavedRoute) -> Void
    let onSwapRoute: (SavedRoute) -> Void
    let onRequestDelete: (SavedRoute) -> Void

    @State private var cardHeights: [String: CGFloat] = [:]
    @State private var draggingRouteID: String?
    @State private var isCardLifted = false
    @State private var baseOrder: [String] = []
    @State private var proposedOrder: [String] = []
    @State private var pinnedCountAtDragStart = 0
    @State private var hasRecordedFingerStart = false
    @State private var fingerStartY: CGFloat = 0
    @State private var lastFingerGlobalY: CGFloat = 0
    @State private var dragVisualOffsetY: CGFloat = 0
    @State private var openedSwipeRouteID: String?
    @State private var suppressTapsUntil: Date = .distantPast
    @State private var settleTask: Task<Void, Never>?
    @State private var autoScrollTask: Task<Void, Never>?

    @GestureState private var isReorderGestureActive = false

    private var baseTops: [String: CGFloat] {
        SavedRouteReorderGeometry.topOffsets(
            order: baseOrder,
            heights: cardHeights,
            spacing: Self.cardSpacing
        )
    }

    private var proposedTops: [String: CGFloat] {
        SavedRouteReorderGeometry.topOffsets(
            order: proposedOrder,
            heights: cardHeights,
            spacing: Self.cardSpacing
        )
    }

    var body: some View {
        let activeBaseTops = draggingRouteID != nil ? baseTops : [:]
        let activeProposedTops = draggingRouteID != nil ? proposedTops : [:]

        VStack(spacing: Self.cardSpacing) {
            ForEach(routes) { route in
                let isDragged = draggingRouteID == route.id
                let isLifted = isDragged && isCardLifted
                let siblingOffsetY: CGFloat = {
                    guard draggingRouteID != nil, !isDragged else { return 0 }
                    return (activeProposedTops[route.id] ?? 0) - (activeBaseTops[route.id] ?? 0)
                }()
                let effectiveOffsetY = isDragged ? dragVisualOffsetY : siblingOffsetY

                SwipeableSavedRouteRow(
                    route: route,
                    isReorderActive: draggingRouteID != nil,
                    openedSwipeRouteID: $openedSwipeRouteID,
                    scrollLockController: scrollLockController,
                    onTogglePin: {
                        suppressTapsUntil = Date().addingTimeInterval(0.22)
                        context.onTogglePinRoute(route.id)
                    },
                    onRequestDelete: {
                        suppressTapsUntil = Date().addingTimeInterval(0.22)
                        onRequestDelete(route)
                    },
                    onSwipeEnded: {
                        suppressTapsUntil = Date().addingTimeInterval(0.18)
                    }
                ) {
                    let cardContent = SavedRouteCard(
                        route: route,
                        displaySymbol: context.displaySymbol(route),
                        estimate: context.estimates[route.id],
                        errorMessage: context.errors[route.id],
                        isLoading: context.isLoadingEstimates,
                        isSelectedHighlight: selectedRouteID == route.id,
                        isNearestBadgeVisible: nearestOriginStationID == route.originStationID,
                        onTapCard: {
                            if let openID = openedSwipeRouteID {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                                    openedSwipeRouteID = nil
                                }
                                if openID == route.id { return }
                                return
                            }
                            guard draggingRouteID == nil, Date() >= suppressTapsUntil else { return }
                            onTapRoute(route)
                        },
                        onEdit: {
                            openedSwipeRouteID = nil
                            guard draggingRouteID == nil else { return }
                            context.onSelectEdit(route)
                        },
                        onSwapDirection: {
                            openedSwipeRouteID = nil
                            guard draggingRouteID == nil else { return }
                            onSwapRoute(route)
                        }
                    )

                    if canReorder {
                        cardContent
                            .simultaneousGesture(reorderGesture(for: route))
                    } else {
                        cardContent
                    }
                }
                .background {
                    // Structurally constant opaque backing (animated via opacity, never `if isDragged`)
                    // so view identity stays stable during the active gesture while preventing underlying
                    // sibling cards from bleeding through the lifted card.
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(Color(colorScheme == .dark ? UIColor.secondarySystemGroupedBackground : UIColor.systemBackground))
                        .opacity(isDragged ? 1 : 0)
                        .allowsHitTesting(false)
                }
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(
                            key: SavedRouteCardHeightsPreferenceKey.self,
                            value: [route.id: proxy.size.height]
                        )
                    }
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(
                            Color.white.opacity(isLifted ? (colorScheme == .dark ? 0.22 : 0.75) : 0),
                            lineWidth: isLifted ? 1.0 : 0
                        )
                        .allowsHitTesting(false)
                }
                .scaleEffect(isLifted ? 1.032 : 1.0)
                .shadow(
                    color: Color.black.opacity(isLifted ? (colorScheme == .dark ? 0.50 : 0.18) : 0),
                    radius: isLifted ? 18 : 0,
                    x: 0,
                    y: isLifted ? 10 : 0
                )
                .animation(.spring(response: 0.24, dampingFraction: 0.78), value: isLifted)
                .offset(y: effectiveOffsetY)
                .animation(
                    isDragged ? nil : .spring(response: 0.28, dampingFraction: 0.82),
                    value: siblingOffsetY
                )
                .zIndex(isDragged ? 100 : 0)
                .accessibilityIdentifier("saved-route-card-\(route.id)")
            }
        }
        .onPreferenceChange(SavedRouteCardHeightsPreferenceKey.self) { measured in
            // Only update intrinsic heights while not mid-drag so lifted scale never perturbs slot math.
            guard draggingRouteID == nil else { return }
            cardHeights = measured
        }
        .onChange(of: isReorderGestureActive) { wasActive, isNowActive in
            // OS-guaranteed safety net: if a drag is interrupted (e.g. control center, system alert,
            // or finger-up without movement), cleanly settle the lifted card and unlock scrolling.
            if wasActive && !isNowActive && isCardLifted {
                finishReorder()
            }
        }
        .onChange(of: canReorder) { _, allowed in
            if !allowed && draggingRouteID != nil {
                cancelReorderImmediately()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active && draggingRouteID != nil {
                cancelReorderImmediately()
            }
        }
        .onDisappear {
            cancelReorderImmediately()
        }
    }

    private func reorderGesture(for route: SavedRoute) -> some Gesture {
        LongPressGesture(minimumDuration: 0.22, maximumDistance: 10)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .global))
            .updating($isReorderGestureActive) { value, state, _ in
                if case .second(true, _) = value {
                    state = true
                }
            }
            .onChanged { value in
                handleReorderChanged(route: route, value: value)
            }
            .onEnded { _ in
                if isCardLifted {
                    finishReorder()
                }
            }
    }

    private func handleReorderChanged(
        route: SavedRoute,
        value: SequenceGesture<LongPressGesture, DragGesture>.Value
    ) {
        switch value {
        case .first:
            break

        case .second(true, let drag):
            if draggingRouteID != route.id || !isCardLifted {
                beginReorder(for: route, initialDrag: drag)
            }
            guard let drag else { return }
            if !hasRecordedFingerStart {
                hasRecordedFingerStart = true
                fingerStartY = drag.startLocation.y
            }
            lastFingerGlobalY = drag.location.y
            updateDragPosition(fingerGlobalY: drag.location.y)

        case .second(false, _):
            break
        }
    }

    private func beginReorder(for route: SavedRoute, initialDrag: DragGesture.Value?) {
        // If a previous drop-settle animation hasn't finished yet, commit it synchronously first.
        if let pendingTask = settleTask {
            pendingTask.cancel()
            settleTask = nil
            commitProposedOrderSilently()
        }

        scrollLockController.lockScrolling()
        if openedSwipeRouteID != nil {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.84)) {
                openedSwipeRouteID = nil
            }
        }

        let currentIDs = routes.map(\.id)
        baseOrder = currentIDs
        proposedOrder = currentIDs
        pinnedCountAtDragStart = routes.filter(\.isPinned).count
        draggingRouteID = route.id
        dragVisualOffsetY = 0
        if let initialDrag {
            hasRecordedFingerStart = true
            fingerStartY = initialDrag.startLocation.y
            lastFingerGlobalY = initialDrag.location.y
        } else {
            hasRecordedFingerStart = false
            fingerStartY = 0
            lastFingerGlobalY = 0
        }

        HapticFeedback.playImpact(style: .medium)
        withAnimation(.spring(response: 0.24, dampingFraction: 0.78)) {
            isCardLifted = true
        }

        startEdgeAutoScrollLoop()
    }

    private func updateDragPosition(fingerGlobalY: CGFloat) {
        guard let draggedID = draggingRouteID, isCardLifted else { return }
        let rawDelta = fingerGlobalY - fingerStartY
        let visualDelta = SavedRouteReorderGeometry.rubberBandedOffsetY(
            rawOffsetY: rawDelta,
            draggedID: draggedID,
            baseOrder: baseOrder,
            pinnedCount: pinnedCountAtDragStart,
            heights: cardHeights,
            spacing: Self.cardSpacing
        )
        dragVisualOffsetY = visualDelta

        let nextOrder = SavedRouteReorderGeometry.updatedOrder(
            draggedID: draggedID,
            dragOffsetY: visualDelta,
            baseOrder: baseOrder,
            currentProposedOrder: proposedOrder,
            pinnedCount: pinnedCountAtDragStart,
            heights: cardHeights,
            spacing: Self.cardSpacing
        )
        if nextOrder != proposedOrder {
            HapticFeedback.playImpact(style: .light)
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                proposedOrder = nextOrder
            }
        }
    }

    private func finishReorder() {
        autoScrollTask?.cancel()
        autoScrollTask = nil
        scrollLockController.unlockScrolling()
        suppressTapsUntil = Date().addingTimeInterval(0.22)

        guard let draggedID = draggingRouteID else { return }
        let landingOffsetY = (proposedTops[draggedID] ?? 0) - (baseTops[draggedID] ?? 0)

        withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
            dragVisualOffsetY = landingOffsetY
            isCardLifted = false
        }

        let orderToCommit = proposedOrder
        let didOrderChange = orderToCommit != baseOrder
        settleTask?.cancel()
        settleTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 290_000_000)
            guard !Task.isCancelled else { return }
            settleTask = nil
            commitProposedOrderSilently(overrideOrder: didOrderChange ? orderToCommit : nil)
        }
    }

    private func commitProposedOrderSilently(overrideOrder: [String]? = nil) {
        let finalOrder = overrideOrder ?? (proposedOrder != baseOrder ? proposedOrder : nil)
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            if let finalOrder {
                context.onCommitRouteOrder(finalOrder)
            }
            draggingRouteID = nil
            isCardLifted = false
            baseOrder = []
            proposedOrder = []
            dragVisualOffsetY = 0
            hasRecordedFingerStart = false
        }
    }

    private func cancelReorderImmediately() {
        autoScrollTask?.cancel()
        autoScrollTask = nil
        settleTask?.cancel()
        settleTask = nil
        scrollLockController.forceUnlockAll()
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            draggingRouteID = nil
            isCardLifted = false
            baseOrder = []
            proposedOrder = []
            dragVisualOffsetY = 0
            hasRecordedFingerStart = false
        }
    }

    private func startEdgeAutoScrollLoop() {
        autoScrollTask?.cancel()
        autoScrollTask = Task { @MainActor in
            while !Task.isCancelled && isCardLifted {
                try? await Task.sleep(nanoseconds: 16_000_000)
                guard !Task.isCancelled, isCardLifted, hasRecordedFingerStart else { continue }
                let scrolledDelta = scrollLockController.autoScrollStep(fingerGlobalY: lastFingerGlobalY)
                if abs(scrolledDelta) > 0.05 {
                    fingerStartY -= scrolledDelta
                    updateDragPosition(fingerGlobalY: lastFingerGlobalY)
                }
            }
        }
    }
}

// MARK: - Card-Matched Horizontal Swipe Row (Swipe Right = Pin, Swipe Left = Delete)

/// Wraps a `SavedRouteCard` with directional-locked horizontal swipe actions that match the card's
/// `24pt` rounded corners and never interfere with vertical scrolling or hold-to-reorder.
private struct SwipeableSavedRouteRow<Content: View>: View {
    private static var revealWidth: CGFloat { 88 }
    private static var fullSwipePinThreshold: CGFloat { 122 }
    private static var openSnapThreshold: CGFloat { 50 }
    private static var actionGap: CGFloat { 8 }

    private enum SwipeAxis {
        case undecided
        case horizontal
        case vertical
    }

    let route: SavedRoute
    let isReorderActive: Bool
    @Binding var openedSwipeRouteID: String?
    let scrollLockController: SavedRoutesScrollLockController
    let onTogglePin: () -> Void
    let onRequestDelete: () -> Void
    let onSwipeEnded: () -> Void
    @ViewBuilder let content: () -> Content

    @State private var swipeOffsetX: CGFloat = 0
    @State private var dragStartOffsetX: CGFloat = 0
    @State private var swipeAxis: SwipeAxis = .undecided
    @State private var didFireFullSwipeHaptic = false
    @State private var didLockScrollForSwipe = false

    private var isFullSwipePinArmed: Bool {
        swipeOffsetX >= Self.fullSwipePinThreshold
    }

    var body: some View {
        ZStack {
            content()
                .offset(x: swipeOffsetX)
                .zIndex(1)

            // Leading action: Amber Pin / Unpin pill placed strictly in the uncovered leading gap
            // above `content()` in z-order so taps always hit the button cleanly.
            if swipeOffsetX > 2 {
                HStack(spacing: 0) {
                    Button {
                        closeSwipe()
                        onTogglePin()
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: route.isPinned ? "pin.slash.fill" : "pin.fill")
                                .font(.system(size: 16, weight: .bold))
                                .scaleEffect(isFullSwipePinArmed ? 1.18 : 1.0)
                            Text(route.isPinned ? "Unpin" : "Pin")
                                .font(.caption2.weight(.bold))
                        }
                        .foregroundStyle(.white)
                        .frame(width: max(0, swipeOffsetX - Self.actionGap))
                        .frame(maxHeight: .infinity)
                        .background(
                            Color.orange,
                            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(route.isPinned ? "Unpin \(route.title)" : "Pin \(route.title)")

                    Spacer(minLength: 0)
                }
                .zIndex(2)
                .animation(.spring(response: 0.22, dampingFraction: 0.78), value: isFullSwipePinArmed)
            }

            // Trailing action: Red Delete pill placed strictly in the uncovered trailing gap
            // above `content()` in z-order so taps always open the confirmation alert cleanly.
            if swipeOffsetX < -2 {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)

                    Button {
                        closeSwipe()
                        onRequestDelete()
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: "trash.fill")
                                .font(.system(size: 16, weight: .bold))
                            Text("Delete")
                                .font(.caption2.weight(.bold))
                        }
                        .foregroundStyle(.white)
                        .frame(width: max(0, -swipeOffsetX - Self.actionGap))
                        .frame(maxHeight: .infinity)
                        .background(
                            Color.red,
                            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Delete \(route.title)")
                }
                .zIndex(2)
            }
        }
        .simultaneousGesture(horizontalSwipeGesture)
        .onChange(of: openedSwipeRouteID) { _, newOpenID in
            if newOpenID != route.id && swipeOffsetX != 0 {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                    swipeOffsetX = 0
                }
            }
        }
        .onChange(of: isReorderActive) { _, active in
            if active && swipeOffsetX != 0 {
                closeSwipe()
            }
        }
        .onDisappear {
            releaseScrollLockIfNeeded()
        }
    }

    private var horizontalSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 14, coordinateSpace: .local)
            .onChanged { value in
                guard !isReorderActive else { return }
                let dx = value.translation.width
                let dy = value.translation.height

                if swipeAxis == .undecided {
                    if abs(dx) > abs(dy) * 1.35 && abs(dx) >= 14 {
                        swipeAxis = .horizontal
                        dragStartOffsetX = swipeOffsetX
                        didFireFullSwipeHaptic = false
                        if openedSwipeRouteID != nil && openedSwipeRouteID != route.id {
                            openedSwipeRouteID = nil
                        }
                        if !didLockScrollForSwipe {
                            didLockScrollForSwipe = true
                            scrollLockController.lockScrolling()
                        }
                    } else if abs(dy) >= 10 {
                        swipeAxis = .vertical
                        return
                    } else {
                        return
                    }
                }

                guard swipeAxis == .horizontal else { return }

                let rawTarget = dragStartOffsetX + dx
                let dampedOffset: CGFloat
                if rawTarget > 0 {
                    // Leading Pin swipe: free travel through full-swipe trigger, then soft rubber-band
                    let softCap: CGFloat = Self.fullSwipePinThreshold + 24
                    if rawTarget > softCap {
                        dampedOffset = softCap + (rawTarget - softCap) * 0.22
                    } else {
                        dampedOffset = rawTarget
                    }
                } else {
                    // Trailing Delete swipe: soft rubber-band past revealWidth (no accidental full-swipe delete)
                    let maxTrailing = -Self.revealWidth
                    if rawTarget < maxTrailing {
                        dampedOffset = maxTrailing + (rawTarget - maxTrailing) * 0.22
                    } else {
                        dampedOffset = rawTarget
                    }
                }

                swipeOffsetX = dampedOffset

                let nowArmed = dampedOffset >= Self.fullSwipePinThreshold
                if nowArmed != didFireFullSwipeHaptic {
                    didFireFullSwipeHaptic = nowArmed
                    HapticFeedback.playImpact(style: .light)
                }
            }
            .onEnded { value in
                defer {
                    swipeAxis = .undecided
                    didFireFullSwipeHaptic = false
                    releaseScrollLockIfNeeded()
                }
                guard swipeAxis == .horizontal else { return }
                onSwipeEnded()

                let projectedX = swipeOffsetX + value.predictedEndTranslation.width * 0.12
                if swipeOffsetX >= Self.fullSwipePinThreshold {
                    closeSwipe()
                    onTogglePin()
                } else if projectedX >= Self.openSnapThreshold {
                    openedSwipeRouteID = route.id
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                        swipeOffsetX = Self.revealWidth
                    }
                } else if projectedX <= -Self.openSnapThreshold {
                    openedSwipeRouteID = route.id
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                        swipeOffsetX = -Self.revealWidth
                    }
                } else {
                    closeSwipe()
                }
            }
    }

    private func closeSwipe() {
        if openedSwipeRouteID == route.id {
            openedSwipeRouteID = nil
        }
        withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
            swipeOffsetX = 0
        }
    }

    private func releaseScrollLockIfNeeded() {
        if didLockScrollForSwipe {
            didLockScrollForSwipe = false
            scrollLockController.unlockScrolling()
        }
    }
}

// MARK: - Reusable Locked Routes & Add Footer Views

private struct SavedRoutesLockedSection: View {
    let context: SavedRoutesSharedContext

    var body: some View {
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
}

private struct SavedRoutesAddFooterCard: View {
    let context: SavedRoutesSharedContext

    var body: some View {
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
            .accessibilityIdentifier("saved-routes-add-button")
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

import CoreLocation
import SwiftUI
import UIKit

struct SavedRoutesTabView: View {
    private enum EditorDestination: Identifiable, Hashable {
        case add
        case edit(SavedRoute)

        var id: String {
            switch self {
            case .add:
                return "add-route"
            case .edit(let route):
                return "edit-\(route.id)"
            }
        }
    }

    @Environment(SubscriptionManager.self) private var subscriptionManager

    let savedRoutes: [SavedRoute]
    let savedRouteEstimates: [String: SavedRouteEstimate]
    let savedRouteErrors: [String: String]
    let isLoadingSavedRouteEstimates: Bool
    let userLocation: CLLocation?
    let isLocationAuthorized: Bool
    let onRequestLocation: () -> Void

    let onSave: (SavedRoute) -> Void
    let onDeleteRoute: (String) -> Void
    let onTogglePinRoute: (String) -> Void
    let onCommitRouteOrder: ([String]) -> Void
    let onRefresh: () async -> Void

    @State private var editorDestination: EditorDestination?

    private var partitioned: (active: [SavedRoute], locked: [SavedRoute]) {
        ProAccessRules.partitionedRoutes(savedRoutes, isPro: subscriptionManager.isPro)
    }

    private var canAddAnotherRoute: Bool {
        ProAccessRules.canAddSavedRoute(currentCount: savedRoutes.count, isPro: subscriptionManager.isPro)
    }

    private var showDebugControls: Bool {
        #if DEBUG
        return subscriptionManager.showDebugTierPill
        #else
        return false
        #endif
    }

    private var sharedContext: SavedRoutesSharedContext {
        SavedRoutesSharedContext(
            savedRoutes: savedRoutes,
            activeRoutes: partitioned.active,
            lockedRoutes: partitioned.locked,
            canAddAnotherRoute: canAddAnotherRoute,
            isPro: subscriptionManager.isPro,
            showDebugControls: showDebugControls,
            estimates: savedRouteEstimates,
            errors: savedRouteErrors,
            isLoadingEstimates: isLoadingSavedRouteEstimates,
            userLocation: userLocation,
            isLocationAuthorized: isLocationAuthorized,
            onRequestLocation: onRequestLocation,
            displaySymbol: { route in
                ProAccessRules.effectiveRouteSymbol(route.symbol, isPro: subscriptionManager.isPro)
            },
            onSelectEdit: { route in
                editorDestination = .edit(route)
            },
            onSwapDirection: { route in
                onSave(route.reversedDirection())
            },
            onSelectAdd: {
                editorDestination = .add
            },
            onDeleteRoute: onDeleteRoute,
            onTogglePinRoute: onTogglePinRoute,
            onCommitRouteOrder: onCommitRouteOrder,
            onPresentPaywall: {
                subscriptionManager.presentPaywall(trigger: .savedRoutesLimit)
            },
            onRefresh: onRefresh
        )
    }

    var body: some View {
        NavigationStack {
            SavedRoutesMapCarouselDesign(context: sharedContext)
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(item: $editorDestination) { destination in
                    switch destination {
                    case .add:
                        SavedRouteEditorView(onSave: onSave)
                    case .edit(let route):
                        SavedRouteEditorView(
                            route: route,
                            onSave: onSave,
                            onDelete: {
                                onDeleteRoute(route.id)
                            }
                        )
                    }
                }
        }
    }
}

struct SavedRouteCard: View {
    @Environment(SubscriptionManager.self) private var subscriptionManager
    private var watchStore = TripWatchStore.shared

    let route: SavedRoute
    let displaySymbol: SavedRouteSymbol
    let estimate: SavedRouteEstimate?
    let errorMessage: String?
    let isLoading: Bool
    var isSelectedHighlight: Bool = false
    var isNearestBadgeVisible: Bool = false
    let onTapCard: () -> Void
    let onEdit: () -> Void
    let onSwapDirection: () -> Void

    @State private var isPlanAheadExpanded = false
    @State private var hasInitializedTargetTime = false
    @State private var planMode: SavedRouteSchedulePlanner.PlanMode = .leaveAt
    @State private var targetTime: Date = Date.now.addingTimeInterval(30 * 60)
    @State private var selectedPriorTrainKey: String?
    @State private var swapIconRotation: Double = 0

    private var rideMinutes: Int {
        estimate?.rideMinutes ?? route.plan?.rideMinutes ?? 0
    }

    private var isEstimateFreshForRoute: Bool {
        guard let estimate else { return false }
        return estimate.matches(route)
    }

    private var watchedRouteTrain: Arrival? {
        guard isEstimateFreshForRoute else { return nil }
        return watchStore.watchedSavedRouteArrival(for: route)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            // Row 1: Unified Header (Icon actions + Line roundel + Route title/endpoints + Hero countdown)
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Button {
                            HapticFeedback.playImpact(style: .light)
                            onEdit()
                        } label: {
                            Image(systemName: "pencil")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.secondary)
                                .frame(width: 26, height: 26)
                                .background(Color.primary.opacity(0.07), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Edit \(route.title)")

                        Button {
                            HapticFeedback.playImpact(style: .medium)
                            withAnimation(.spring(response: 0.34, dampingFraction: 0.78)) {
                                swapIconRotation += 180
                            }
                            onSwapDirection()
                        } label: {
                            Image(systemName: "arrow.left.arrow.right")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(.secondary)
                                .rotationEffect(.degrees(swapIconRotation))
                                .frame(width: 26, height: 26)
                                .background(Color.primary.opacity(0.07), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Swap direction for \(route.title)")

                        Button(action: onTapCard) {
                            HStack(spacing: 6) {
                                if isNearestBadgeVisible {
                                    HStack(spacing: 2.5) {
                                        Image(systemName: "location.fill")
                                            .font(.system(size: 8.5, weight: .bold))
                                        Text("Near")
                                            .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                    }
                                    .foregroundStyle(.tint)
                                    .padding(.horizontal, 5.5)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                                    .accessibilityLabel("Nearest station")
                                }

                                if route.isPinned {
                                    Image(systemName: "pin.fill")
                                        .font(.system(size: 10.5, weight: .bold))
                                        .foregroundStyle(.orange)
                                        .accessibilityLabel("Pinned")
                                }

                                SavedRouteLineRoundel(route: route)

                                if displaySymbol != .default {
                                    switch displaySymbol.kind {
                                    case .systemImage:
                                        Image(systemName: displaySymbol.value)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(routeLineColor)
                                    case .emoji:
                                        Text(displaySymbol.value)
                                            .font(.caption)
                                    }
                                }

                                Text(route.title)
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .contentTransition(.interpolate)
                                    .animation(.smooth(duration: 0.28), value: route.title)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    Button(action: onTapCard) {
                        let endpointSummary = "\(SeattleTransitMapCanvas.compactStationName(route.originStationID)) → \(SeattleTransitMapCanvas.compactStationName(route.destinationStationID)) · \(rideMinutes)m ride"
                        Text(endpointSummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .padding(.leading, 2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .contentTransition(.interpolate)
                            .animation(.smooth(duration: 0.28), value: endpointSummary)
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 6)

                heroCountdownColumn
                    .fixedSize(horizontal: true, vertical: false)
            }

            Divider()
                .opacity(0.45)

            // Row 2: 1-Tap Watchable Upcoming Train Chips + Compact Plan Pill
            HStack(spacing: 6) {
                if let estimate {
                    let displayedTrains = SavedRouteSchedulePlanner.collapsedWatchRowTrains(
                        upcomingArrivals: estimate.upcomingArrivals,
                        watchedTrain: watchedRouteTrain
                    )
                    HStack(spacing: 6) {
                        Text("Watch:")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)

                        ForEach(displayedTrains, id: \.stableWatchKey) { train in
                            let mins = train.minutesUntilArrival
                            let chipLabel = mins <= 0 ? "Now" : "\(mins)m"
                            let isWatched = isEstimateFreshForRoute && watchStore.isWatchingSavedRouteArrival(train, route: route)

                            Button {
                                guard isEstimateFreshForRoute else { return }
                                watchStore.toggleSavedRouteWatch(
                                    arrival: train,
                                    route: route,
                                    rideMinutes: rideMinutes,
                                    isPro: subscriptionManager.isPro
                                )
                            } label: {
                                HStack(spacing: 3) {
                                    if isWatched {
                                        Image(systemName: "bell.badge.fill")
                                            .font(.system(size: 9, weight: .bold))
                                    }
                                    if route.isSharedCorridor {
                                        ArrivalMiniLineBadge(
                                            arrival: train,
                                            fallbackMethod: route.transitMethod,
                                            isHighlightedOnDarkFill: isWatched
                                        )
                                    }
                                    Text(chipLabel)
                                        .font(.caption.weight(.bold))
                                        .monospacedDigit()
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .contentTransition(.numericText())
                                        .animation(.smooth(duration: 0.28), value: chipLabel)
                                }
                                .foregroundStyle(isWatched ? .white : .primary)
                                .padding(.horizontal, route.isSharedCorridor ? 7.5 : 9)
                                .padding(.vertical, 4.5)
                                .background(
                                    isWatched
                                        ? AnyShapeStyle(Color.green)
                                        : AnyShapeStyle(Color.primary.opacity(0.075)),
                                    in: Capsule()
                                )
                                .fixedSize(horizontal: true, vertical: false)
                            }
                            .buttonStyle(.plain)
                            .disabled(!isEstimateFreshForRoute)
                            .accessibilityLabel("Watch \((train.transitMethod ?? route.transitMethod).rawValue) train in \(chipLabel)")
                        }
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
                    .opacity(isEstimateFreshForRoute ? 1.0 : 0.45)

                    Spacer(minLength: 4)
                        .frame(minHeight: 24)
                        .contentShape(Rectangle())
                        .onTapGesture(perform: onTapCard)
                } else {
                    Button(action: onTapCard) {
                        HStack(spacing: 4) {
                            if let errorMessage {
                                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                                    .lineLimit(1)
                            } else if isLoading {
                                HStack(spacing: 6) {
                                    ProgressView()
                                        .controlSize(.small)
                                    Text("Updating live estimate...")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } else {
                                Text("Tap to view route on map")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    HapticFeedback.playImpact(style: .light)
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                        if !isPlanAheadExpanded {
                            prepareInitialTargetTimeIfNeeded()
                        }
                        isPlanAheadExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("Plan")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9.5, weight: .bold))
                            .rotationEffect(.degrees(isPlanAheadExpanded ? 180 : 0))
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5.5)
                    .background(Color.primary.opacity(0.08), in: Capsule())
                    .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isPlanAheadExpanded ? "Collapse Leave At and Arrive By planner" : "Expand Leave At and Arrive By planner")
            }

            if isPlanAheadExpanded {
                SavedRoutePlanAheadDrawer(
                    route: route,
                    baseArrivals: estimate?.upcomingArrivals ?? [],
                    rideMinutes: rideMinutes,
                    lineColor: routeLineColor,
                    isEstimateFreshForRoute: isEstimateFreshForRoute,
                    planMode: $planMode,
                    targetTime: $targetTime,
                    selectedPriorTrainKey: $selectedPriorTrainKey
                )
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .onChange(of: route.id) {
            isPlanAheadExpanded = false
            hasInitializedTargetTime = false
            selectedPriorTrainKey = nil
        }
        .padding(16)
        .background(
            LinearGradient(
                colors: [
                    Color(.secondarySystemBackground),
                    routeLineColor.opacity(isSelectedHighlight ? 0.14 : 0.07),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(
                    isSelectedHighlight ? routeLineColor.opacity(0.65) : Color.primary.opacity(0.06),
                    lineWidth: isSelectedHighlight ? 1.5 : 1
                )
        }
    }

    @ViewBuilder
    private var heroCountdownColumn: some View {
        if let heroTrain = watchedRouteTrain ?? estimate?.arrival {
            let mins = heroTrain.minutesUntilArrival
            let waitStr = mins <= 0 ? "Now" : "\(mins) min"
            let destTime = heroTrain.effectiveArrivalDate.addingTimeInterval(Double(rideMinutes * 60))
            let etaStr = "ETA \(destTime.formatted(date: .omitted, time: .shortened))"
            let isWatched = isEstimateFreshForRoute && watchStore.isWatchingSavedRouteArrival(heroTrain, route: route)
            let heroMethod = heroTrain.transitMethod ?? route.transitMethod
            let heroColor = route.isSharedCorridor
                ? SeattleTransitMapCanvas.lineColor(for: heroMethod)
                : routeLineColor

            Button {
                guard isEstimateFreshForRoute else { return }
                watchStore.toggleSavedRouteWatch(
                    arrival: heroTrain,
                    route: route,
                    rideMinutes: rideMinutes,
                    isPro: subscriptionManager.isPro
                )
            } label: {
                VStack(alignment: .trailing, spacing: 1) {
                    HStack(spacing: 4) {
                        if isWatched {
                            Image(systemName: "bell.badge.fill")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                        }
                        Text(waitStr)
                            .font(.title3.weight(.heavy))
                            .monospacedDigit()
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .foregroundStyle(isWatched ? .white : heroColor)
                            .contentTransition(.numericText())
                            .animation(.smooth(duration: 0.28), value: waitStr)
                    }

                    Text(etaStr)
                        .font(.caption2.weight(.medium))
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(isWatched ? .white.opacity(0.9) : .secondary)
                        .contentTransition(.numericText())
                        .animation(.smooth(duration: 0.28), value: etaStr)
                }
                .padding(.horizontal, isWatched ? 10 : 2)
                .padding(.vertical, isWatched ? 5 : 0)
                .background {
                    if isWatched {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.green)
                    }
                }
                .opacity(isEstimateFreshForRoute ? 1.0 : 0.45)
            }
            .buttonStyle(.plain)
            .disabled(!isEstimateFreshForRoute)
            .accessibilityLabel("\(heroMethod.rawValue) in \(waitStr), \(etaStr). Tap to toggle departure alert.")
        } else {
            Button(action: onTapCard) {
                Image(systemName: isLoading ? "clock.arrow.circlepath" : "clock.badge.exclamationmark")
                    .font(.subheadline)
                    .foregroundStyle(isLoading ? Color.secondary : Color.orange)
                    .padding(.top, 4)
            }
            .buttonStyle(.plain)
        }
    }

    private func prepareInitialTargetTimeIfNeeded() {
        if let watched = watchedRouteTrain {
            if planMode == .arriveBy {
                targetTime = watched.effectiveArrivalDate.addingTimeInterval(Double(rideMinutes * 60))
            } else {
                targetTime = watched.effectiveArrivalDate
            }
            hasInitializedTargetTime = true
            return
        }

        if !hasInitializedTargetTime || targetTime < Date.now {
            if planMode == .arriveBy {
                targetTime = Date.now.addingTimeInterval(Double((rideMinutes + 25) * 60))
            } else {
                targetTime = Date.now.addingTimeInterval(30 * 60)
            }
            hasInitializedTargetTime = true
        }
    }

    private var routeLineColor: Color {
        SeattleTransitMapCanvas.lineColor(for: route.transitMethod)
    }
}

struct LockedSavedRouteCard: View {
    let route: SavedRoute

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(Color.secondary.opacity(0.14))
                    .frame(width: 42, height: 42)
                Image(systemName: "lock.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(route.title)
                    .font(.headline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Text("Tap to unlock live estimates with Soundly Pro")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            Spacer()

            ProFeatureBadge()
        }
        .padding(18)
        .background(Color(.secondarySystemBackground).opacity(0.75), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

private struct SavedRouteEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(SubscriptionManager.self) private var subscriptionManager

    let onSave: (SavedRoute) -> Void
    var onDelete: (() -> Void)? = nil

    private let routeID: String?
    private let initialIsPinned: Bool

    @State private var routeName = ""
    @State private var selectedSymbol: SavedRouteSymbol = .default
    @State private var customEmoji = ""
    @State private var transitMethod: TransitMethod = .line1
    @State private var originStationID = TransitStation.line1StationPairs.first?.id ?? ""
    @State private var destinationStationID = TransitStation.line1StationPairs.dropFirst().first?.id ?? ""
    @State private var activeStationPickerRole: StationPickerRole?
    @FocusState private var focusedField: EditorField?

    private enum EditorField: Hashable {
        case routeName
        case customEmoji
    }

    private enum StationPickerRole: String, Identifiable {
        case origin
        case destination

        var id: String { rawValue }
    }

    init(
        route: SavedRoute? = nil,
        onSave: @escaping (SavedRoute) -> Void,
        onDelete: (() -> Void)? = nil
    ) {
        self.routeID = route?.id
        self.initialIsPinned = route?.isPinned ?? false
        self.onSave = onSave
        self.onDelete = onDelete

        if let route {
            _routeName = State(initialValue: route.name ?? "")
            _selectedSymbol = State(initialValue: route.displaySymbol)
            if route.displaySymbol.kind == .emoji {
                _customEmoji = State(initialValue: route.displaySymbol.value)
            }
            _transitMethod = State(initialValue: route.transitMethod)
            _originStationID = State(initialValue: route.originStationID)
            _destinationStationID = State(initialValue: route.destinationStationID)
        }
    }

    private var originStation: TransitStationPair? {
        TransitStation.stationPair(id: originStationID)
    }

    private var destinationStation: TransitStationPair? {
        TransitStation.stationPair(id: destinationStationID)
    }

    private var resolvedTransitMethod: TransitMethod {
        if let inferred = SavedRoute.inferredTransitMethod(origin: originStation, destination: destinationStation) {
            return inferred
        }
        if let origin = originStation {
            return origin.isOnLine2 && !origin.isOnLine1 ? .line2 : .line1
        }
        return transitMethod == .line2 ? .line2 : .line1
    }

    private var canSave: Bool {
        SavedRoute.inferredTransitMethod(origin: originStation, destination: destinationStation) != nil
    }

    private var routeLineColor: Color {
        if previewRoute?.isSharedCorridor == true {
            return Color.accentColor
        }
        switch resolvedTransitMethod {
        case .line1:
            return Color(red: 0.18, green: 0.58, blue: 0.16)
        case .line2:
            return Color(red: 0.0, green: 0.52, blue: 0.78)
        case .allRail:
            return Color.accentColor
        }
    }

    private var effectiveDisplaySymbol: SavedRouteSymbol {
        ProAccessRules.effectiveRouteSymbol(selectedSymbol, isPro: subscriptionManager.isPro)
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 22) {
                routePreviewHeroCard

                stationsSection

                customLabelSection

                iconSection

                if routeID != nil, let onDelete {
                    Button(role: .destructive) {
                        onDelete()
                        dismiss()
                    } label: {
                        Label("Delete Route", systemImage: "trash")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .liquidGlassCapsule(tint: .red.opacity(0.28), interactive: true)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                }
            }
            .padding()
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color(.systemGroupedBackground))
        .navigationTitle(routeID == nil ? "Add Route" : "Edit Route")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    if let route = previewRoute {
                        onSave(route)
                        dismiss()
                    }
                }
                .fontWeight(.semibold)
                .disabled(!canSave)
            }
        }
        .sheet(item: $activeStationPickerRole) { role in
            RouteStationSelectionSheet(
                title: role == .origin ? "Origin Station" : "Destination Station",
                selectedStationID: role == .origin ? originStationID : destinationStationID,
                excludedStationID: role == .destination ? originStationID : nil,
                excludedStationName: role == .destination ? originStation?.name : nil
            ) { chosenStation in
                switch role {
                case .origin:
                    originStationID = chosenStation.id
                    reconcileStopsAfterSelectingOrigin(chosenStation)
                case .destination:
                    destinationStationID = chosenStation.id
                    reconcileStopsAfterSelectingDestination(chosenStation)
                }
            }
        }
    }

    private var routePreviewHeroCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    Circle()
                        .fill(Color.accentColor.opacity(0.16))
                        .frame(width: 44, height: 44)
                    SavedRouteSymbolView(symbol: effectiveDisplaySymbol)
                }

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        if previewRoute?.isSharedCorridor == true {
                            Text("1 Line")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color(red: 0.18, green: 0.58, blue: 0.16), in: Capsule())

                            Text("2 Line")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color(red: 0.0, green: 0.52, blue: 0.78), in: Capsule())
                        } else {
                            Text(resolvedTransitMethod.rawValue)
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(routeLineColor, in: Capsule())
                        }

                        if let directionTitle = previewRoute?.plan?.directionTitle {
                            Text(directionTitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    Text(previewRoute?.title ?? "Choose two stations")
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(2)

                    if let previewRoute, SavedRoute.normalizedName(routeName) != nil {
                        Text(previewRoute.defaultTitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                if let plan = previewRoute?.plan {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text("~\(plan.rideMinutes)m")
                            .font(.title3.bold())
                            .foregroundStyle(.primary)
                            .contentTransition(.numericText())
                            .animation(.smooth(duration: 0.25), value: plan.rideMinutes)
                        Text("RIDE")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .liquidGlassCapsule(interactive: false)
                }
            }

            HStack {
                Label("Live wait + onboard ride time", systemImage: "tram.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if originStation?.isOnLine1 == true && originStation?.isOnLine2 == true,
                   destinationStation?.isOnLine1 == true && destinationStation?.isOnLine2 == true {
                    Text("Includes 1 & 2 Line trains")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(routeLineColor)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .liquidGlassCapsule(interactive: false)
        }
        .padding(20)
        .background(
            LinearGradient(
                colors: [
                    Color(.secondarySystemBackground),
                    routeLineColor.opacity(0.14),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 28, style: .continuous)
        )
    }

    private var stationsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                editorSectionHeader("Stops")
                Spacer()
                Button {
                    swapOriginAndDestination()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.caption2.weight(.bold))
                        Text("Swap")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.tint)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .liquidGlassCapsule(tint: .accentColor.opacity(0.20), interactive: true)
                }
                .buttonStyle(.plain)
                .disabled(!canSave)
                .accessibilityLabel("Swap origin and destination stations")
            }

            VStack(spacing: 0) {
                stationRowButton(
                    label: "Origin",
                    station: originStation,
                    systemImage: "location.circle.fill",
                    tint: routeLineColor
                ) {
                    focusedField = nil
                    HapticFeedback.playImpact(style: .light)
                    activeStationPickerRole = .origin
                }

                Divider().padding(.leading, 58)

                stationRowButton(
                    label: "Destination",
                    station: destinationStation,
                    systemImage: "mappin.and.ellipse",
                    tint: .accentColor
                ) {
                    focusedField = nil
                    HapticFeedback.playImpact(style: .light)
                    activeStationPickerRole = .destination
                }
            }
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }

    private func stationRowButton(
        label: String,
        station: TransitStationPair?,
        systemImage: String,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                editorIconBadge(systemImage: systemImage, tint: tint)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(label)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        if let station, station.isOnLine1 && station.isOnLine2 {
                            SharedLinesBadge()
                        }
                    }

                    Text(station?.name ?? "Select station")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }

                Spacer(minLength: 8)

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var customLabelSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                editorSectionHeader("Route Label")
                Spacer()
                Text("\(routeName.count)/\(SavedRoute.maximumNameLength)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.trailing, 4)
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    editorIconBadge(systemImage: "tag.fill", tint: .teal)

                    TextField("Optional (e.g. Morning Commute)", text: $routeName)
                        .font(.body)
                        .focused($focusedField, equals: .routeName)
                        .submitLabel(.done)
                        .onChange(of: routeName) {
                            enforceNameLimit()
                        }

                    if !routeName.isEmpty {
                        Button {
                            routeName = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear custom route label")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
        }
    }

    private var iconSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                editorSectionHeader("Route Icon")
                if !subscriptionManager.isPro {
                    ProFeatureBadge()
                }
                Spacer()
            }

            VStack(alignment: .leading, spacing: 14) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 10)], spacing: 10) {
                    ForEach(SavedRouteSymbol.presets) { symbol in
                        let isLockedOption = !subscriptionManager.isPro && symbol != .default
                        Button {
                            focusedField = nil
                            if isLockedOption {
                                HapticFeedback.playImpact(style: .light)
                                subscriptionManager.presentPaywall(trigger: .customRouteIcons)
                                return
                            }
                            HapticFeedback.playImpact(style: .light)
                            selectedSymbol = symbol
                            if symbol.kind == .emoji {
                                customEmoji = symbol.value
                            }
                        } label: {
                            SavedRouteSymbolOption(
                                symbol: symbol,
                                isSelected: (subscriptionManager.isPro ? selectedSymbol : .default) == symbol,
                                isLocked: isLockedOption
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }

                Divider()

                if subscriptionManager.isPro {
                    HStack(spacing: 12) {
                        editorIconBadge(systemImage: "face.smiling.inverse", tint: .orange)

                        TextField("Or type any custom emoji", text: $customEmoji)
                            .font(.subheadline)
                            .focused($focusedField, equals: .customEmoji)
                            .onChange(of: customEmoji) {
                                enforceEmojiLimit()
                            }

                        if !customEmoji.isEmpty {
                            Button {
                                customEmoji = ""
                                if selectedSymbol.kind == .emoji && !SavedRouteSymbol.presets.contains(selectedSymbol) {
                                    selectedSymbol = .default
                                }
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.subheadline)
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Clear custom emoji")
                        }
                    }
                } else {
                    Button {
                        HapticFeedback.playImpact(style: .light)
                        subscriptionManager.presentPaywall(trigger: .customRouteIcons)
                    } label: {
                        HStack(spacing: 12) {
                            editorIconBadge(systemImage: "lock.fill", tint: .accentColor)

                            VStack(alignment: .leading, spacing: 2) {
                                Text("Custom Icons & Emojis")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text("Personalize routes with preset icons or any emoji.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            ProFeatureBadge()

                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }

    private func editorSectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
    }

    private func editorIconBadge(systemImage: String, tint: Color) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(tint.opacity(0.14))
                .frame(width: 30, height: 30)
            Image(systemName: systemImage)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(tint)
        }
    }

    private var previewRoute: SavedRoute? {
        guard canSave else { return nil }
        let savedSymbol = subscriptionManager.isPro ? selectedSymbol : (routeID != nil ? selectedSymbol : .default)
        return SavedRoute(
            id: routeID ?? UUID().uuidString,
            name: routeName,
            symbol: savedSymbol,
            transitMethod: resolvedTransitMethod,
            originStationID: originStationID,
            destinationStationID: destinationStationID,
            isPinned: initialIsPinned
        )
    }

    /// Keeps destination compatible on the same Link line after the user picks a new origin stop.
    private func reconcileStopsAfterSelectingOrigin(_ chosenOrigin: TransitStationPair) {
        if let inferred = SavedRoute.inferredTransitMethod(origin: chosenOrigin, destination: destinationStation) {
            transitMethod = inferred
            return
        }
        let targetMethod: TransitMethod = (chosenOrigin.isOnLine2 && !chosenOrigin.isOnLine1) ? .line2 : .line1
        transitMethod = targetMethod
        let compatibleStops = TransitStation.stationPairs(for: targetMethod).filter { $0.id != chosenOrigin.id }
        if let fallback = compatibleStops.first(where: { $0.id == "Westlake Station" }) ?? compatibleStops.first {
            destinationStationID = fallback.id
        }
    }

    /// Keeps origin compatible on the same Link line if the user picks a destination on the other branch first.
    private func reconcileStopsAfterSelectingDestination(_ chosenDestination: TransitStationPair) {
        if let inferred = SavedRoute.inferredTransitMethod(origin: originStation, destination: chosenDestination) {
            transitMethod = inferred
            return
        }
        let targetMethod: TransitMethod = (chosenDestination.isOnLine2 && !chosenDestination.isOnLine1) ? .line2 : .line1
        transitMethod = targetMethod
        let compatibleStops = TransitStation.stationPairs(for: targetMethod).filter { $0.id != chosenDestination.id }
        if let fallback = compatibleStops.first(where: { $0.id == "Westlake Station" }) ?? compatibleStops.first {
            originStationID = fallback.id
        }
    }

    private func swapOriginAndDestination() {
        guard canSave else { return }
        HapticFeedback.playImpact(style: .light)
        let previousOrigin = originStationID
        originStationID = destinationStationID
        destinationStationID = previousOrigin
    }

    private func enforceNameLimit() {
        guard routeName.count > SavedRoute.maximumNameLength else { return }
        routeName = String(routeName.prefix(SavedRoute.maximumNameLength))
    }

    private func enforceEmojiLimit() {
        let trimmedEmoji = customEmoji.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEmoji.isEmpty else {
            if !customEmoji.isEmpty {
                customEmoji = ""
            }
            if selectedSymbol.kind == .emoji && !SavedRouteSymbol.presets.contains(selectedSymbol) {
                selectedSymbol = .default
            }
            return
        }
        let limitedEmoji = String(trimmedEmoji.suffix(1))
        if customEmoji != limitedEmoji {
            customEmoji = limitedEmoji
        }
        selectedSymbol = .emoji(limitedEmoji)
    }
}

private struct SharedLinesBadge: View {
    var body: some View {
        HStack(spacing: 3) {
            Circle()
                .fill(Color(red: 0.18, green: 0.58, blue: 0.16))
                .frame(width: 6, height: 6)
            Circle()
                .fill(Color(red: 0.0, green: 0.52, blue: 0.78))
                .frame(width: 6, height: 6)
            Text("1 & 2 Line")
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(Color.primary.opacity(0.06), in: Capsule())
    }
}

private struct RouteStationSelectionSheet: View {
    @Environment(\.dismiss) private var dismiss

    let title: String
    let selectedStationID: String
    let excludedStationID: String?
    let excludedStationName: String?
    let onSelect: (TransitStationPair) -> Void

    @State private var filterMethod: TransitMethod = .allRail
    @State private var searchText = ""

    private var stations: [TransitStationPair] {
        let all = TransitStation.stationPairs(for: filterMethod)
        if let excludedStationID {
            return all.filter { $0.id != excludedStationID }
        }
        return all
    }

    private var filteredStations: [TransitStationPair] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return stations }
        return stations.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
    }

    private var linePickerItems: [SlidingLiquidGlassPicker<TransitMethod>.Item] {
        [
            .init(title: "All", value: .allRail),
            .init(
                title: TransitMethod.line1.rawValue,
                value: .line1,
                tint: Color(red: 0.18, green: 0.62, blue: 0.16).opacity(0.28)
            ),
            .init(
                title: TransitMethod.line2.rawValue,
                value: .line2,
                tint: Color(red: 0.0, green: 0.56, blue: 0.84).opacity(0.28)
            ),
        ]
    }

    private var filterTintColor: Color {
        switch filterMethod {
        case .line1:
            return Color(red: 0.18, green: 0.58, blue: 0.16)
        case .line2:
            return Color(red: 0.0, green: 0.52, blue: 0.78)
        case .allRail:
            return Color.accentColor
        }
    }

    private var filterBadgeTitle: String {
        filterMethod == .allRail ? "All Stations" : filterMethod.rawValue
    }

    private var searchPrompt: String {
        filterMethod == .allRail ? "Search all Link stations" : "Search \(filterMethod.rawValue) stations"
    }

    private func stationSubtitle(for station: TransitStationPair) -> String {
        if filterMethod != .allRail {
            return "\(filterMethod.primaryDirectionTitle) · \(filterMethod.secondaryDirectionTitle)"
        }
        if station.isOnLine1 && station.isOnLine2 {
            return "\(TransitMethod.allRail.primaryDirectionTitle) · \(TransitMethod.allRail.secondaryDirectionTitle)"
        }
        if station.isOnLine2 {
            return "\(TransitMethod.line2.primaryDirectionTitle) · \(TransitMethod.line2.secondaryDirectionTitle)"
        }
        return "\(TransitMethod.line1.primaryDirectionTitle) · \(TransitMethod.line1.secondaryDirectionTitle)"
    }

    private func stationAccentColor(for station: TransitStationPair) -> Color {
        if filterMethod != .allRail {
            return filterTintColor
        }
        if station.isOnLine1 && station.isOnLine2 {
            return Color.accentColor
        }
        return station.isOnLine2
            ? Color(red: 0.0, green: 0.52, blue: 0.78)
            : Color(red: 0.18, green: 0.58, blue: 0.16)
    }

    var body: some View {
        NavigationStack {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    SlidingLiquidGlassPicker(
                        items: linePickerItems,
                        selection: $filterMethod
                    )

                    HStack(spacing: 8) {
                        Text(filterBadgeTitle)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(filterTintColor, in: Capsule())

                        Text("\(filteredStations.count) \(filteredStations.count == 1 ? "station" : "stations")")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)

                        if let excludedStationName {
                            Spacer()
                            Text("From \(excludedStationName)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } else {
                            Spacer()
                        }
                    }
                    .padding(.horizontal, 4)

                    if filteredStations.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "magnifyingglass")
                                .font(.title2)
                                .foregroundStyle(.secondary)
                            Text("No matching stations")
                                .font(.headline)
                            Text("Try searching for another Link stop.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 36)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(filteredStations.enumerated()), id: \.element.id) { index, station in
                                let isSelected = station.id == selectedStationID
                                let accentColor = stationAccentColor(for: station)
                                Button {
                                    HapticFeedback.playImpact(style: .light)
                                    onSelect(station)
                                    dismiss()
                                } label: {
                                    HStack(spacing: 14) {
                                        ZStack {
                                            Circle()
                                                .fill((isSelected ? accentColor : Color.secondary).opacity(0.14))
                                                .frame(width: 32, height: 32)
                                            Image(systemName: "tram.fill")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(isSelected ? accentColor : .secondary)
                                        }

                                        VStack(alignment: .leading, spacing: 3) {
                                            HStack(spacing: 6) {
                                                Text(station.name)
                                                    .font(.body.weight(isSelected ? .semibold : .medium))
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(1)

                                                if station.isOnLine1 && station.isOnLine2 {
                                                    SharedLinesBadge()
                                                } else if filterMethod == .allRail {
                                                    Text(station.isOnLine2 ? "2 Line" : "1 Line")
                                                        .font(.system(size: 10, weight: .bold, design: .rounded))
                                                        .foregroundStyle(accentColor)
                                                        .padding(.horizontal, 6.5)
                                                        .padding(.vertical, 2)
                                                        .background(accentColor.opacity(0.14), in: Capsule())
                                                }
                                            }

                                            Text(stationSubtitle(for: station))
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }

                                        Spacer(minLength: 8)

                                        if isSelected {
                                            Image(systemName: "checkmark.circle.fill")
                                                .font(.title3)
                                                .foregroundStyle(accentColor)
                                        }
                                    }
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 12)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if index < filteredStations.count - 1 {
                                    Divider().padding(.leading, 62)
                                }
                            }
                        }
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    }
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: searchPrompt)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

private struct SavedRouteSymbolOption: View {
    let symbol: SavedRouteSymbol
    let isSelected: Bool
    var isLocked: Bool = false

    var body: some View {
        ZStack(alignment: .topTrailing) {
            VStack(spacing: 6) {
                SavedRouteSymbolView(symbol: symbol)
                    .frame(width: 28, height: 28)
                    .opacity(isLocked ? 0.55 : 1.0)

                Text(symbol.label)
                    .font(.caption2.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isLocked ? .secondary : .primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 62)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.15) : Color(.tertiarySystemGroupedBackground))
            )
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.06), lineWidth: isSelected ? 1.5 : 1)
            }

            if isLocked {
                Image(systemName: "lock.fill")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .padding(6)
            }
        }
        .accessibilityLabel(isLocked ? "\(symbol.label) (Soundly Pro)" : symbol.label)
    }
}

struct SavedRouteSymbolView: View {
    let symbol: SavedRouteSymbol

    var body: some View {
        Group {
            switch symbol.kind {
            case .systemImage:
                Image(systemName: symbol.value)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.tint)
            case .emoji:
                Text(symbol.value)
                    .font(.title3)
            }
        }
    }
}

import SwiftUI

/// Pure, testable solver that matches a user's Plan Ahead schedule (`Leave At` / `Arrive By`)
/// to the best-fitting Link train and surfaces up to 3 trains prior to the requested schedule time.
enum SavedRouteSchedulePlanner {
    enum PlanMode: String, CaseIterable, Identifiable {
        case leaveAt = "Leave At"
        case arriveBy = "Arrive By"

        var id: String { rawValue }
    }

    struct Resolution: Equatable {
        enum Status: Equatable {
            case matched(
                bestTrain: Arrival,
                activeTrain: Arrival,
                priorTrains: [Arrival],
                arrivesAfterTarget: Bool
            )
            case beyondLiveHorizon(latestPostedTime: Date, priorTrains: [Arrival])
            case none
        }

        let status: Status
    }

    /// Normalizes `.hourAndMinute` `DatePicker` selections onto the user's upcoming 24-hour window
    /// so choosing e.g. `12:15 AM` at `11:45 PM` rolls forward to tomorrow rather than 23.5 hours in the past.
    static func normalizedPlannerTargetDate(
        selected: Date,
        relativeTo now: Date = .now,
        calendar: Calendar = .current
    ) -> Date {
        let hour = calendar.component(.hour, from: selected)
        let minute = calendar.component(.minute, from: selected)
        guard let sameDay = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: now) else {
            return selected
        }
        if sameDay.timeIntervalSince(now) < -2 * 3_600,
           let nextDay = calendar.date(byAdding: .day, value: 1, to: sameDay) {
            return nextDay
        }
        return sameDay
    }

    /// Deduplicates and sorts candidate arrivals chronologically.
    static func mergedChronologicalArrivals(
        primary: [Arrival],
        extended: [Arrival] = []
    ) -> [Arrival] {
        var seenKeys: Set<String> = []
        return (primary + extended)
            .sorted { $0.effectiveArrivalDate < $1.effectiveArrivalDate }
            .filter { seenKeys.insert($0.stableWatchKey).inserted }
    }

    /// Resolves:
    /// 1. `bestTrain`: The single train that best meets the user's `Leave At` or `Arrive By` schedule.
    /// 2. `priorTrains`: Up to 3 trains prior to the requested schedule time (chronological).
    /// 3. `activeTrain`: `selectedPriorTrainKey` if it matches one of `priorTrains`, otherwise `bestTrain`.
    static func resolve(
        arrivals: [Arrival],
        planMode: PlanMode,
        targetTime: Date,
        rideMinutes: Int,
        selectedPriorTrainKey: String? = nil
    ) -> Resolution {
        let sorted = mergedChronologicalArrivals(primary: arrivals)
        guard let latestPosted = sorted.last?.effectiveArrivalDate else {
            return Resolution(status: .none)
        }

        let requestedBoardTime = planMode == .leaveAt
            ? targetTime
            : targetTime.addingTimeInterval(-Double(rideMinutes * 60))

        // +45s tolerance accounts for DatePicker zeroing out seconds while OBA timestamps carry exact seconds.
        let cutoffWithTolerance = requestedBoardTime.addingTimeInterval(45)

        if requestedBoardTime.timeIntervalSince(latestPosted) > 15 * 60 {
            let trailingPrior = Array(sorted.suffix(3))
            return Resolution(
                status: .beyondLiveHorizon(
                    latestPostedTime: latestPosted,
                    priorTrains: trailingPrior
                )
            )
        }

        switch planMode {
        case .arriveBy:
            // Every train in `onOrBeforeTarget` reaches the destination at or before `targetTime`.
            let onOrBeforeTarget = sorted.filter { $0.effectiveArrivalDate <= cutoffWithTolerance }
            if let bestTrain = onOrBeforeTarget.last {
                let priorTrains = Array(onOrBeforeTarget.suffix(3))
                let activeTrain = priorTrains.first(where: { $0.stableWatchKey == selectedPriorTrainKey }) ?? bestTrain
                return Resolution(
                    status: .matched(
                        bestTrain: bestTrain,
                        activeTrain: activeTrain,
                        priorTrains: priorTrains,
                        arrivesAfterTarget: false
                    )
                )
            } else {
                // Even the earliest posted train arrives after `targetTime`; surface it with a clear warning.
                let earliest = sorted[0]
                return Resolution(
                    status: .matched(
                        bestTrain: earliest,
                        activeTrain: earliest,
                        priorTrains: [],
                        arrivesAfterTarget: true
                    )
                )
            }

        case .leaveAt:
            // Best train for `Leave At` is the first train departing at or after `targetTime` (within 45s grace),
            // falling back to the latest posted train if `targetTime` is slightly past the final run in the window.
            let bestTrain = sorted.first(where: { $0.effectiveArrivalDate >= targetTime.addingTimeInterval(-45) })
                ?? sorted[sorted.count - 1]

            // Up to 3 trains departing strictly prior to the requested `Leave At` time (and not equal to `bestTrain`).
            let strictlyPrior = sorted.filter {
                $0.effectiveArrivalDate < targetTime.addingTimeInterval(-45) &&
                $0.stableWatchKey != bestTrain.stableWatchKey
            }
            let priorTrains = Array(strictlyPrior.suffix(3))
            let activeTrain = priorTrains.first(where: { $0.stableWatchKey == selectedPriorTrainKey }) ?? bestTrain

            return Resolution(
                status: .matched(
                    bestTrain: bestTrain,
                    activeTrain: activeTrain,
                    priorTrains: priorTrains,
                    arrivesAfterTarget: false
                )
            )
        }
    }

    /// Computes the 3 chips shown in the collapsed `Watch:` row, ensuring a watched future Plan Ahead train
    /// (e.g. 4th or 6th train out) always appears in green so the user can see and cancel it in 1 tap.
    static func collapsedWatchRowTrains(
        upcomingArrivals: [Arrival],
        watchedTrain: Arrival?
    ) -> [Arrival] {
        var topThree = Array(upcomingArrivals.prefix(3))
        guard let watchedTrain else { return topThree }

        if topThree.contains(where: { $0.stableWatchKey == watchedTrain.stableWatchKey }) {
            return topThree
        }

        if topThree.count < 3 {
            topThree.append(watchedTrain)
        } else {
            topThree[2] = watchedTrain
        }
        return topThree
    }
}

/// Compact line roundel for Saved Route headers: shows a single `1` or `2` badge on single-line routes,
/// and an overlapping `1` + `2` dual-line roundel when both endpoints lie on the shared corridor.
struct SavedRouteLineRoundel: View {
    let route: SavedRoute

    private var singleLineNumber: String {
        route.transitMethod == .line2 ? "2" : "1"
    }

    var body: some View {
        if route.isSharedCorridor {
            HStack(spacing: -4.5) {
                circleBadge(
                    number: "1",
                    color: SeattleTransitMapCanvas.lineColor(for: .line1),
                    size: 18.5
                )
                circleBadge(
                    number: "2",
                    color: SeattleTransitMapCanvas.lineColor(for: .line2),
                    size: 18.5
                )
                .overlay {
                    Circle()
                        .strokeBorder(Color(.secondarySystemBackground), lineWidth: 1.4)
                }
            }
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("1 and 2 Line")
        } else {
            circleBadge(
                number: singleLineNumber,
                color: SeattleTransitMapCanvas.lineColor(for: route.transitMethod),
                size: 20
            )
            .accessibilityLabel(route.transitMethod.rawValue)
        }
    }

    private func circleBadge(number: String, color: Color, size: CGFloat) -> some View {
        Text(number)
            .font(.system(size: size <= 19 ? 10.5 : 11, weight: .heavy, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color, in: Circle())
    }
}

/// Micro `1` / `2` line badge shown inside individual train chips and Plan Ahead recommendations
/// on shared-corridor routes so riders can distinguish upcoming 1 Line vs. 2 Line trains at a glance.
struct ArrivalMiniLineBadge: View {
    let arrival: Arrival
    var fallbackMethod: TransitMethod = .line1
    var isHighlightedOnDarkFill: Bool = false

    private var resolvedMethod: TransitMethod {
        if let method = arrival.transitMethod {
            return method
        }
        return fallbackMethod == .line2 ? .line2 : .line1
    }

    private var lineNumber: String {
        resolvedMethod == .line2 ? "2" : "1"
    }

    private var lineColor: Color {
        SeattleTransitMapCanvas.lineColor(for: resolvedMethod)
    }

    var body: some View {
        Text(lineNumber)
            .font(.system(size: 8.5, weight: .heavy, design: .rounded))
            .foregroundStyle(isHighlightedOnDarkFill ? lineColor : .white)
            .frame(width: 13.5, height: 13.5)
            .background(
                isHighlightedOnDarkFill ? Color.white.opacity(0.94) : lineColor,
                in: Circle()
            )
            .accessibilityHidden(true)
    }
}

/// Shared expandable `Leave At | Arrive By` Plan Ahead drawer used on both Saved Routes List cards
/// and Map Carousel cards.
struct SavedRoutePlanAheadDrawer: View {
    @Environment(SubscriptionManager.self) private var subscriptionManager
    private var watchStore = TripWatchStore.shared

    let route: SavedRoute
    let baseArrivals: [Arrival]
    let rideMinutes: Int
    let lineColor: Color
    let isEstimateFreshForRoute: Bool

    @Binding var planMode: SavedRouteSchedulePlanner.PlanMode
    @Binding var targetTime: Date
    @Binding var selectedPriorTrainKey: String?

    @State private var extendedArrivals: [Arrival] = []
    @State private var fetchedMinutesAfter: Int = 60
    @State private var isLoadingExtendedSchedule = false

    private var planPickerItems: [SlidingLiquidGlassPicker<SavedRouteSchedulePlanner.PlanMode>.Item] {
        [
            .init(title: "Leave At", value: .leaveAt, tint: lineColor.opacity(0.26)),
            .init(title: "Arrive By", value: .arriveBy, tint: lineColor.opacity(0.26)),
        ]
    }

    private var combinedArrivals: [Arrival] {
        guard isEstimateFreshForRoute else { return [] }
        return SavedRouteSchedulePlanner.mergedChronologicalArrivals(
            primary: baseArrivals,
            extended: extendedArrivals
        )
    }

    private var resolution: SavedRouteSchedulePlanner.Resolution {
        guard isEstimateFreshForRoute else {
            return SavedRouteSchedulePlanner.Resolution(status: .none)
        }
        return SavedRouteSchedulePlanner.resolve(
            arrivals: combinedArrivals,
            planMode: planMode,
            targetTime: targetTime,
            rideMinutes: rideMinutes,
            selectedPriorTrainKey: selectedPriorTrainKey
        )
    }

    private var neededHorizonMinutes: Int {
        let requestedBoard = planMode == .leaveAt
            ? targetTime
            : targetTime.addingTimeInterval(-Double(rideMinutes * 60))
        let minsFromNow = Int(ceil(requestedBoard.timeIntervalSinceNow / 60))
        return min(240, max(60, minsFromNow + 30))
    }

    private var extendedFetchKey: String {
        let bucketedMinutes = ((neededHorizonMinutes + 29) / 30) * 30
        return "\(route.stateSignature)|\(bucketedMinutes)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Divider()
                .opacity(0.45)

            HStack(spacing: 10) {
                SlidingLiquidGlassPicker(
                    items: planPickerItems,
                    selection: Binding(
                        get: { planMode },
                        set: { newMode in
                            selectedPriorTrainKey = nil
                            planMode = newMode
                            if newMode == .arriveBy {
                                let minReasonableArrival = Date.now.addingTimeInterval(Double((rideMinutes + 10) * 60))
                                if targetTime < minReasonableArrival {
                                    targetTime = Date.now.addingTimeInterval(Double((rideMinutes + 25) * 60))
                                }
                            }
                        }
                    ),
                    height: 34
                )

                DatePicker(
                    "",
                    selection: Binding(
                        get: { targetTime },
                        set: { newDate in
                            selectedPriorTrainKey = nil
                            targetTime = SavedRouteSchedulePlanner.normalizedPlannerTargetDate(selected: newDate)
                        }
                    ),
                    displayedComponents: .hourAndMinute
                )
                .labelsHidden()
                .datePickerStyle(.compact)
                .fixedSize()
            }

            switch resolution.status {
            case .matched(let bestTrain, let activeTrain, let priorTrains, let arrivesAfterTarget):
                priorTrainsRow(
                    priorTrains: priorTrains,
                    activeTrain: activeTrain,
                    bestTrain: bestTrain
                )

                plannedRecommendationCard(
                    activeTrain: activeTrain,
                    bestTrain: bestTrain,
                    arrivesAfterTarget: arrivesAfterTarget
                )

            case .beyondLiveHorizon(let latestPostedTime, let priorTrains):
                if !priorTrains.isEmpty {
                    let selectedOverride = priorTrains.first(where: { $0.stableWatchKey == selectedPriorTrainKey })
                    priorTrainsRow(
                        priorTrains: priorTrains,
                        activeTrain: selectedOverride,
                        bestTrain: nil
                    )
                    if let selectedOverride {
                        plannedRecommendationCard(
                            activeTrain: selectedOverride,
                            bestTrain: selectedOverride,
                            arrivesAfterTarget: false
                        )
                    }
                }

                HStack(spacing: 8) {
                    if isLoadingExtendedSchedule {
                        ProgressView()
                            .controlSize(.small)
                        Text("Loading later scheduled trains...")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        Image(systemName: "clock.badge.questionmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text("Schedule feed currently posts through \(latestPostedTime.formatted(date: .omitted, time: .shortened)). Pick an earlier train above or check back closer to departure.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8.5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            case .none:
                if isLoadingExtendedSchedule {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Loading scheduled trains...")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let permissionWarning = watchStore.notificationPermissionWarning {
                Label(permissionWarning, systemImage: "bell.slash.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: route.stateSignature) {
            extendedArrivals = []
            fetchedMinutesAfter = 60
            selectedPriorTrainKey = nil
        }
        .task(id: extendedFetchKey) {
            await loadExtendedScheduleIfNeeded()
        }
    }

    @ViewBuilder
    private func priorTrainsRow(
        priorTrains: [Arrival],
        activeTrain: Arrival?,
        bestTrain: Arrival?
    ) -> some View {
        if !priorTrains.isEmpty {
            HStack(spacing: 5) {
                Text("Prior:")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                ForEach(priorTrains, id: \.stableWatchKey) { train in
                    let isWatched = isEstimateFreshForRoute && watchStore.isWatchingSavedRouteArrival(train, route: route)
                    let isSelected = activeTrain?.stableWatchKey == train.stableWatchKey

                    Button {
                        HapticFeedback.playImpact(style: .light)
                        if selectedPriorTrainKey == train.stableWatchKey,
                           bestTrain?.stableWatchKey != train.stableWatchKey {
                            selectedPriorTrainKey = nil
                        } else {
                            selectedPriorTrainKey = train.stableWatchKey
                        }
                    } label: {
                        HStack(spacing: 3) {
                            if isWatched {
                                Image(systemName: "bell.badge.fill")
                                    .font(.system(size: 8.5, weight: .bold))
                            }
                            if route.isSharedCorridor {
                                ArrivalMiniLineBadge(
                                    arrival: train,
                                    fallbackMethod: route.transitMethod,
                                    isHighlightedOnDarkFill: isWatched || isSelected
                                )
                            }
                            Text(train.clockTimeText)
                                .font(.caption2.weight(isSelected || isWatched ? .bold : .semibold))
                                .monospacedDigit()
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .foregroundStyle(chipForegroundColor(isWatched: isWatched, isSelected: isSelected))
                        .padding(.horizontal, route.isSharedCorridor ? 6.5 : 8)
                        .padding(.vertical, 4.5)
                        .background(
                            chipBackgroundStyle(
                                for: train,
                                isWatched: isWatched,
                                isSelected: isSelected
                            ),
                            in: Capsule()
                        )
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Select prior \((train.transitMethod ?? route.transitMethod).rawValue) train at \(train.clockTimeText)")
                }

                Spacer(minLength: 0)
            }
        } else {
            Text("No earlier trains before \(targetTime.formatted(date: .omitted, time: .shortened))")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private func plannedRecommendationCard(
        activeTrain: Arrival,
        bestTrain: Arrival,
        arrivesAfterTarget: Bool
    ) -> some View {
        let destTime = activeTrain.effectiveArrivalDate.addingTimeInterval(Double(rideMinutes * 60))
        let isPlannedWatched = watchStore.isWatchingSavedRouteArrival(activeTrain, route: route)
        let isBestMatch = activeTrain.stableWatchKey == bestTrain.stableWatchKey
        let activeTrainColor = route.isSharedCorridor
            ? SeattleTransitMapCanvas.lineColor(for: activeTrain.transitMethod ?? route.transitMethod)
            : lineColor

        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    if route.isSharedCorridor {
                        ArrivalMiniLineBadge(
                            arrival: activeTrain,
                            fallbackMethod: route.transitMethod
                        )
                    }
                    Text("Catch \(activeTrain.clockTimeText) · Arrives ~\(destTime.formatted(date: .omitted, time: .shortened))")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }

                if arrivesAfterTarget {
                    Text("Earliest posted train · arrives after \(targetTime.formatted(date: .omitted, time: .shortened))")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                } else {
                    let prefixTag = isBestMatch ? "Best match" : "Earlier option"
                    Text("\(prefixTag) · in \(max(0, activeTrain.minutesUntilArrival))m · \(rideMinutes)m ride")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            Button {
                guard isEstimateFreshForRoute else { return }
                watchStore.toggleSavedRouteWatch(
                    arrival: activeTrain,
                    route: route,
                    rideMinutes: rideMinutes,
                    isPro: subscriptionManager.isPro
                )
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: isPlannedWatched ? "bell.badge.fill" : "bell.fill")
                        .font(.system(size: 10, weight: .bold))
                    Text(isPlannedWatched ? "Watching" : "Notify")
                        .font(.caption2.weight(.bold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 11)
                .padding(.vertical, 6.5)
                .liquidGlassCapsule(
                    tint: isPlannedWatched ? .green : activeTrainColor,
                    interactive: true
                )
                .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(.plain)
            .disabled(!isEstimateFreshForRoute)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8.5)
        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func chipForegroundColor(isWatched: Bool, isSelected: Bool) -> Color {
        if isWatched || isSelected {
            return .white
        }
        return .secondary
    }

    private func chipBackgroundStyle(
        for train: Arrival,
        isWatched: Bool,
        isSelected: Bool
    ) -> AnyShapeStyle {
        if isWatched {
            return AnyShapeStyle(Color.green)
        }
        if isSelected {
            let selectedColor = route.isSharedCorridor
                ? SeattleTransitMapCanvas.lineColor(for: train.transitMethod ?? route.transitMethod)
                : lineColor
            return AnyShapeStyle(selectedColor)
        }
        return AnyShapeStyle(Color.primary.opacity(0.075))
    }

    @MainActor
    private func loadExtendedScheduleIfNeeded() async {
        let targetMinutes = neededHorizonMinutes
        guard targetMinutes > 60,
              targetMinutes > fetchedMinutesAfter,
              let plan = route.plan else {
            return
        }

        let expectedSignature = route.stateSignature
        isLoadingExtendedSchedule = true
        defer { isLoadingExtendedSchedule = false }

        do {
            let api = TransitAPI()
            let fetched = try await api.fetchArrivals(
                stopID: plan.originStopID,
                method: route.effectiveArrivalMethod,
                minutesBefore: 0,
                minutesAfter: targetMinutes
            )
            guard !Task.isCancelled, route.stateSignature == expectedSignature else { return }
            let directional = plan.matchingArrivals(from: fetched)
            extendedArrivals = directional
            fetchedMinutesAfter = targetMinutes
        } catch {
            // Fall back gracefully to already-loaded 60m arrivals
        }
    }
}

/// Option A ("Clean Commuter") Saved Route carousel card with Pattern 1 (1-Tap Interactive Countdown Chips)
/// and unified `SavedRoutePlanAheadDrawer`.
struct SavedRouteTripPlannerContent: View {
    typealias PlanMode = SavedRouteSchedulePlanner.PlanMode

    @Environment(SubscriptionManager.self) private var subscriptionManager
    private var watchStore = TripWatchStore.shared

    let route: SavedRoute
    let displaySymbol: SavedRouteSymbol
    let estimate: SavedRouteEstimate?
    let errorMessage: String?
    let isLoading: Bool
    let onEdit: () -> Void
    let onSwapDirection: () -> Void

    @State private var isPlanAheadExpanded = false
    @State private var hasInitializedTargetTime = false
    @State private var planMode: PlanMode = .leaveAt
    @State private var targetTime: Date = Date.now.addingTimeInterval(30 * 60)
    @State private var selectedPriorTrainKey: String?
    @State private var swapIconRotation: Double = 0

    static func normalizedPlannerTargetDate(
        selected: Date,
        relativeTo now: Date = .now,
        calendar: Calendar = .current
    ) -> Date {
        SavedRouteSchedulePlanner.normalizedPlannerTargetDate(
            selected: selected,
            relativeTo: now,
            calendar: calendar
        )
    }

    private var lineColor: Color {
        SeattleTransitMapCanvas.lineColor(for: route.transitMethod)
    }

    private var rideMinutes: Int {
        estimate?.rideMinutes ?? route.plan?.rideMinutes ?? 0
    }

    /// Strict Rule #2: True only when `estimate` matches this route's exact current line, origin, and destination.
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
            unifiedHeaderRow

            Divider()
                .opacity(0.45)

            bottomTrainChipsAndPlanBar

            if isPlanAheadExpanded {
                SavedRoutePlanAheadDrawer(
                    route: route,
                    baseArrivals: estimate?.upcomingArrivals ?? [],
                    rideMinutes: rideMinutes,
                    lineColor: lineColor,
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
    }

    // MARK: - Row 1: Unified Header + Hero Countdown

    private var unifiedHeaderRow: some View {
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
                    .accessibilityLabel("Swap route direction")

                    SavedRouteLineRoundel(route: route)

                    if displaySymbol != .default {
                        compactRouteSymbol
                    }

                    Text(route.title)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .contentTransition(.interpolate)
                        .animation(.smooth(duration: 0.28), value: route.title)
                }

                let endpointSummary = "\(SeattleTransitMapCanvas.compactStationName(route.originStationID)) → \(SeattleTransitMapCanvas.compactStationName(route.destinationStationID)) · \(rideMinutes)m ride"
                Text(endpointSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.leading, 2)
                    .contentTransition(.interpolate)
                    .animation(.smooth(duration: 0.28), value: endpointSummary)
            }

            Spacer(minLength: 6)

            heroCountdownReadout
        }
    }

    @ViewBuilder
    private var compactRouteSymbol: some View {
        switch displaySymbol.kind {
        case .systemImage:
            Image(systemName: displaySymbol.value)
                .font(.caption.weight(.semibold))
                .foregroundStyle(lineColor)
        case .emoji:
            Text(displaySymbol.value)
                .font(.caption)
        }
    }

    @ViewBuilder
    private var heroCountdownReadout: some View {
        if let heroTrain = watchedRouteTrain ?? estimate?.arrival {
            let waitStr = heroWaitText(for: heroTrain)
            let destTime = heroTrain.effectiveArrivalDate.addingTimeInterval(Double(rideMinutes * 60))
            let etaStr = "ETA \(destTime.formatted(date: .omitted, time: .shortened))"
            let isWatched = isEstimateFreshForRoute && watchStore.isWatchingSavedRouteArrival(heroTrain, route: route)
            let heroMethod = heroTrain.transitMethod ?? route.transitMethod
            let heroColor = route.isSharedCorridor
                ? SeattleTransitMapCanvas.lineColor(for: heroMethod)
                : lineColor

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
                            .font(.subheadline.weight(.heavy))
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
                .fixedSize(horizontal: true, vertical: false)
                .opacity(isEstimateFreshForRoute ? 1.0 : 0.45)
            }
            .buttonStyle(.plain)
            .disabled(!isEstimateFreshForRoute)
            .accessibilityLabel("\(heroMethod.rawValue) in \(waitStr), \(etaStr). Tap to toggle departure alert.")
        } else if isLoading {
            ProgressView()
                .controlSize(.small)
                .padding(.top, 4)
        } else {
            Image(systemName: "clock.badge.exclamationmark")
                .font(.subheadline)
                .foregroundStyle(.orange)
                .padding(.top, 4)
        }
    }

    // MARK: - Row 2: 1-Tap Watchable Upcoming Train Chips + Compact Plan Pill

    private var bottomTrainChipsAndPlanBar: some View {
        HStack(spacing: 6) {
            if let estimate {
                let displayedTrains = SavedRouteSchedulePlanner.collapsedWatchRowTrains(
                    upcomingArrivals: estimate.upcomingArrivals,
                    watchedTrain: watchedRouteTrain
                )
                HStack(spacing: 5) {
                    Text("Watch:")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)

                    ForEach(displayedTrains, id: \.stableWatchKey) { train in
                        let chipLabel = chipMinutesText(for: train)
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
            } else if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .lineLimit(1)
            } else if isLoading {
                Text("Updating upcoming trains...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Text("No upcoming trains posted")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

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

    private func heroWaitText(for arrival: Arrival) -> String {
        let mins = arrival.minutesUntilArrival
        if mins <= 0 { return "Now" }
        return "\(mins) min"
    }

    private func chipMinutesText(for arrival: Arrival) -> String {
        let mins = arrival.minutesUntilArrival
        if mins <= 0 { return "Now" }
        return "\(mins)m"
    }
}

import SwiftUI
import UserNotifications

/// Carousel route card content focused primarily on the nearest upcoming trains for a saved route,
/// with top-left `[Edit]` and `[Swap]` controls and a collapsible `"Leave At / Arrive By"` dropdown
/// that smoothly extends the card when clicked.
struct SavedRouteTripPlannerContent: View {
    enum PlanMode: String, CaseIterable, Identifiable {
        case leaveAt = "Leave At"
        case arriveBy = "Arrive By"

        var id: String { rawValue }
    }

    let route: SavedRoute
    let displaySymbol: SavedRouteSymbol
    let estimate: SavedRouteEstimate?
    let errorMessage: String?
    let isLoading: Bool
    let onEdit: () -> Void
    let onSwapDirection: () -> Void

    @State private var isPlanAheadExpanded = false
    @State private var planMode: PlanMode = .leaveAt
    @State private var targetTime: Date = .now
    @State private var isUsingNowPreset = false
    @State private var scheduledArrivalNotificationID: String?
    @State private var swapIconRotation: Double = 0

    private var lineColor: Color {
        SeattleTransitMapCanvas.lineColor(for: route.transitMethod)
    }

    private var rideMinutes: Int {
        estimate?.rideMinutes ?? route.plan?.rideMinutes ?? 0
    }

    private var stopCount: Int {
        let stations = TransitStation.stationPairs(for: route.transitMethod)
        guard let i = stations.firstIndex(where: { $0.id == route.originStationID }),
              let j = stations.firstIndex(where: { $0.id == route.destinationStationID }) else {
            return 0
        }
        return abs(j - i)
    }

    private var planPickerItems: [SlidingLiquidGlassPicker<PlanMode>.Item] {
        [
            .init(title: "Leave At", value: .leaveAt, tint: lineColor.opacity(0.26)),
            .init(title: "Arrive By", value: .arriveBy, tint: lineColor.opacity(0.26)),
        ]
    }

    private func arrivalDate(for arrival: Arrival) -> Date {
        Date.now.addingTimeInterval(Double(arrival.minutesUntilArrival * 60))
    }

    private var plannedArrival: Arrival? {
        guard let arrivals = estimate?.upcomingArrivals, !arrivals.isEmpty else { return nil }
        let effectiveTime = isUsingNowPreset && planMode == .leaveAt ? Date.now : targetTime

        switch planMode {
        case .leaveAt:
            return arrivals.first(where: { arrivalDate(for: $0) >= effectiveTime.addingTimeInterval(-45) })
                ?? arrivals.last
        case .arriveBy:
            let latestBoardTime = targetTime.addingTimeInterval(-Double(rideMinutes * 60))
            return arrivals.last(where: { arrivalDate(for: $0) <= latestBoardTime.addingTimeInterval(45) })
                ?? arrivals.first
        }
    }

    private var plannedDestinationTime: Date? {
        guard let plannedArrival else { return nil }
        return arrivalDate(for: plannedArrival).addingTimeInterval(Double(rideMinutes * 60))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            topActionAndBadgeRow

            routeSummaryRow

            nearestUpcomingTrainsSection

            planAheadDropdownSection
        }
        .onChange(of: route.id) {
            isPlanAheadExpanded = false
        }
    }

    // MARK: - 1. Top Micro-Bar: [Edit] + [Swap] + Line & Direction

    private var topActionAndBadgeRow: some View {
        HStack(spacing: 6) {
            Button {
                HapticFeedback.playImpact(style: .light)
                onEdit()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "pencil")
                        .font(.system(size: 10, weight: .bold))
                    Text("Edit")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .liquidGlassCapsule(interactive: true)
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
                HStack(spacing: 4) {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 10, weight: .bold))
                        .rotationEffect(.degrees(swapIconRotation))
                    Text("Swap")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .liquidGlassCapsule(interactive: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Swap route direction")

            Spacer(minLength: 4)

            Text(route.transitMethod.rawValue)
                .font(.system(size: 10, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(lineColor, in: Capsule())
        }
    }

    // MARK: - 2. Route Identity & Total Estimate

    private var routeSummaryRow: some View {
        HStack(alignment: .center, spacing: 11) {
            ZStack {
                Circle()
                    .fill(lineColor.opacity(0.16))
                    .frame(width: 40, height: 40)
                SavedRouteSymbolView(symbol: displaySymbol)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(route.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .contentTransition(.interpolate)
                    .animation(.smooth(duration: 0.28), value: route.title)

                HStack(spacing: 4) {
                    Text("\(SeattleTransitMapCanvas.compactStationName(route.originStationID)) → \(SeattleTransitMapCanvas.compactStationName(route.destinationStationID))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .contentTransition(.interpolate)
                        .animation(.smooth(duration: 0.28), value: route.defaultTitle)

                    if stopCount > 0 {
                        Text("· \(stopCount) \(stopCount == 1 ? "stop" : "stops")")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 6)

            if let estimate {
                VStack(alignment: .trailing, spacing: 0) {
                    Text(estimate.totalMinutesText)
                        .font(.headline.bold())
                        .foregroundStyle(.primary)
                        .contentTransition(.numericText())
                        .animation(.smooth(duration: 0.28), value: estimate.totalMinutesText)
                    Text("TOTAL")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .liquidGlassCapsule(interactive: false)
            }
        }
    }

    // MARK: - 3. Primary Focus: Nearest Upcoming Train Options

    @ViewBuilder
    private var nearestUpcomingTrainsSection: some View {
        if let estimate {
            let nextTrain = estimate.arrival
            let nextDestTime = arrivalDate(for: nextTrain).addingTimeInterval(Double(rideMinutes * 60))
            let followingTrains = Array(estimate.upcomingArrivals.dropFirst().prefix(3))
            let isNextWatched = scheduledArrivalNotificationID == notificationIdentifier(for: nextTrain)

            VStack(alignment: .leading, spacing: 8) {
                // Immediate Next Train Row
                HStack(spacing: 8) {
                    Image(systemName: "tram.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(lineColor)

                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(waitHeadlineText(for: nextTrain))
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.primary)
                                .contentTransition(.numericText())
                                .animation(.smooth(duration: 0.28), value: waitHeadlineText(for: nextTrain))

                            Text("· \(nextTrain.clockTimeText)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .contentTransition(.numericText())
                                .animation(.smooth(duration: 0.28), value: nextTrain.clockTimeText)
                        }

                        let etaString = nextDestTime.formatted(date: .omitted, time: .shortened)
                        Text("Arrives ~\(etaString) (\(rideMinutes)m ride)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .contentTransition(.numericText())
                            .animation(.smooth(duration: 0.28), value: etaString)
                    }

                    Spacer(minLength: 4)

                    Button {
                        toggleNotification(for: nextTrain)
                    } label: {
                        Image(systemName: isNextWatched ? "bell.badge.fill" : "bell")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(isNextWatched ? .white : .primary)
                            .frame(width: 30, height: 30)
                            .background(
                                isNextWatched ? AnyShapeStyle(Color.green) : AnyShapeStyle(Color.primary.opacity(0.08)),
                                in: Circle()
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isNextWatched ? "Cancel train alert" : "Notify me for next train")
                }

                // Following Upcoming Trains Pills
                if !followingTrains.isEmpty {
                    HStack(spacing: 6) {
                        Text("Following:")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)

                        ForEach(Array(followingTrains.enumerated()), id: \.offset) { _, train in
                            let pillText = "\(max(0, train.minutesUntilArrival))m · \(train.clockTimeText)"
                            Text(pillText)
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                                .foregroundStyle(.primary)
                                .contentTransition(.numericText())
                                .animation(.smooth(duration: 0.28), value: pillText)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.primary.opacity(0.07), in: Capsule())
                                .lineLimit(1)
                        }

                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                Color.primary.opacity(0.055),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
            }
        } else if let errorMessage {
            Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        } else if isLoading {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Updating upcoming trains...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        } else {
            Text("No upcoming trains posted right now.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
        }
    }

    // MARK: - 4. Collapsible Dropdown: Leave At / Arrive By

    private var planAheadDropdownSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                HapticFeedback.playImpact(style: .light)
                withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                    if !isPlanAheadExpanded {
                        targetTime = Date.now.addingTimeInterval(15 * 60)
                    }
                    isPlanAheadExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "calendar.badge.clock")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(lineColor)

                    Text("Leave At / Arrive By")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)

                    Spacer()

                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isPlanAheadExpanded ? 180 : 0))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .contentShape(Capsule())
                .liquidGlassCapsule(interactive: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isPlanAheadExpanded ? "Collapse Leave At and Arrive By planner" : "Expand Leave At and Arrive By planner")

            if isPlanAheadExpanded {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        SlidingLiquidGlassPicker(
                            items: planPickerItems,
                            selection: $planMode,
                            height: 34
                        )

                        DatePicker(
                            "",
                            selection: Binding(
                                get: { targetTime },
                                set: { newDate in
                                    isUsingNowPreset = false
                                    targetTime = newDate
                                }
                            ),
                            displayedComponents: .hourAndMinute
                        )
                        .labelsHidden()
                        .datePickerStyle(.compact)
                        .fixedSize()
                    }

                    HStack(spacing: 6) {
                        quickOffsetChip(title: "+15m", minutesFromNow: 15)
                        quickOffsetChip(title: "+30m", minutesFromNow: 30)
                        quickOffsetChip(title: "+45m", minutesFromNow: 45)
                        Spacer()
                    }

                    if let plannedArrival, let destTime = plannedDestinationTime {
                        let isPlannedWatched = scheduledArrivalNotificationID == notificationIdentifier(for: plannedArrival)

                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Catch \(plannedArrival.clockTimeText) train")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.primary)
                                Text("Arrives ~\(destTime.formatted(date: .omitted, time: .shortened)) · \(max(0, plannedArrival.minutesUntilArrival))m wait")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer(minLength: 4)

                            Button {
                                toggleNotification(for: plannedArrival)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: isPlannedWatched ? "bell.badge.fill" : "bell.fill")
                                        .font(.system(size: 10, weight: .bold))
                                    Text(isPlannedWatched ? "Watching" : "Notify")
                                        .font(.caption2.weight(.bold))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 7)
                                .liquidGlassCapsule(
                                    tint: isPlannedWatched ? .green : lineColor,
                                    interactive: true
                                )
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }
                .padding(.top, 2)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func quickOffsetChip(title: String, minutesFromNow: Int) -> some View {
        let diff = abs(targetTime.timeIntervalSinceNow - Double(minutesFromNow * 60))
        let isSelected = !isUsingNowPreset && diff < 60

        return Button {
            HapticFeedback.playImpact(style: .light)
            isUsingNowPreset = false
            targetTime = Date.now.addingTimeInterval(Double(minutesFromNow * 60))
        } label: {
            Text(title)
                .font(.caption2.weight(isSelected ? .bold : .semibold))
                .foregroundStyle(isSelected ? .white : .secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4.5)
                .background(
                    isSelected ? AnyShapeStyle(lineColor) : AnyShapeStyle(Color.primary.opacity(0.07)),
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
    }

    private func waitHeadlineText(for arrival: Arrival) -> String {
        let mins = arrival.minutesUntilArrival
        if mins <= 0 { return "Boarding now" }
        if mins == 1 { return "In 1 min" }
        return "In \(mins) min"
    }

    private func notificationIdentifier(for arrival: Arrival) -> String {
        "soundly-watch-\(route.id)-\(arrival.clockTimeText)"
    }

    private func toggleNotification(for arrival: Arrival) {
        let center = UNUserNotificationCenter.current()
        let requestID = notificationIdentifier(for: arrival)

        if scheduledArrivalNotificationID == requestID {
            center.removePendingNotificationRequests(withIdentifiers: [requestID])
            HapticFeedback.playImpact(style: .light)
            scheduledArrivalNotificationID = nil
            return
        }

        center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            guard granted else { return }

            let leadSeconds: TimeInterval = 5 * 60
            let boardDate = arrivalDate(for: arrival)
            let fireDate = max(Date.now.addingTimeInterval(5), boardDate.addingTimeInterval(-leadSeconds))
            let interval = max(1, fireDate.timeIntervalSinceNow)

            let content = UNMutableNotificationContent()
            content.title = "\(route.title) · Leave Soon"
            content.body = "Board the \(arrival.clockTimeText) \(route.transitMethod.rawValue) train at \(SeattleTransitMapCanvas.compactStationName(route.originStationID))."
            content.sound = .default

            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
            let request = UNNotificationRequest(identifier: requestID, content: content, trigger: trigger)
            center.add(request)

            DispatchQueue.main.async {
                HapticFeedback.playImpact(style: .medium)
                scheduledArrivalNotificationID = requestID
            }
        }
    }
}

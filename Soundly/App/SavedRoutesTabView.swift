import SwiftUI
import UIKit

struct SavedRoutesTabView: View {
    @Environment(SubscriptionManager.self) private var subscriptionManager

    let savedRoutes: [SavedRoute]
    let savedRouteEstimates: [String: SavedRouteEstimate]
    let savedRouteErrors: [String: String]
    let isLoadingSavedRouteEstimates: Bool

    let onSave: (SavedRoute) -> Void
    let onDeleteRoute: (String) -> Void
    let onRefresh: () async -> Void

    private var partitioned: (active: [SavedRoute], locked: [SavedRoute]) {
        ProAccessRules.partitionedRoutes(savedRoutes, isPro: subscriptionManager.isPro)
    }

    private var canAddAnotherRoute: Bool {
        ProAccessRules.canAddSavedRoute(currentCount: savedRoutes.count, isPro: subscriptionManager.isPro)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if savedRoutes.isEmpty {
                        emptyRoutesHeroCard
                    } else {
                        if !subscriptionManager.isPro {
                            HStack {
                                Text("\(min(savedRoutes.count, ProAccessRules.freeSavedRouteLimit)) of \(ProAccessRules.freeSavedRouteLimit) free routes active")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button {
                                    subscriptionManager.presentPaywall(trigger: .savedRoutesLimit)
                                } label: {
                                    HStack(spacing: 5) {
                                        Text("Unlimited")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.tint)
                                        ProFeatureBadge()
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 4)
                        }

                        VStack(spacing: 14) {
                            ForEach(partitioned.active) { route in
                                NavigationLink {
                                    SavedRouteEditorView(
                                        route: route,
                                        onSave: onSave,
                                        onDelete: {
                                            onDeleteRoute(route.id)
                                        }
                                    )
                                } label: {
                                    SavedRouteCard(
                                        route: route,
                                        displaySymbol: ProAccessRules.effectiveRouteSymbol(route.symbol, isPro: subscriptionManager.isPro),
                                        estimate: savedRouteEstimates[route.id],
                                        errorMessage: savedRouteErrors[route.id],
                                        isLoading: isLoadingSavedRouteEstimates
                                    )
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button(role: .destructive) {
                                        onDeleteRoute(route.id)
                                    } label: {
                                        Label("Delete Route", systemImage: "trash")
                                    }
                                }
                            }
                        }

                        if !partitioned.locked.isEmpty {
                            VStack(alignment: .leading, spacing: 12) {
                                HStack(spacing: 8) {
                                    Text("Saved with Soundly Pro")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                    ProFeatureBadge()
                                    Spacer()
                                }
                                .padding(.horizontal, 4)

                                ForEach(partitioned.locked) { route in
                                    Button {
                                        HapticFeedback.playImpact(style: .light)
                                        subscriptionManager.presentPaywall(trigger: .savedRoutesLimit)
                                    } label: {
                                        LockedSavedRouteCard(route: route)
                                    }
                                    .buttonStyle(.plain)
                                    .contextMenu {
                                        Button(role: .destructive) {
                                            onDeleteRoute(route.id)
                                        } label: {
                                            Label("Delete Route", systemImage: "trash")
                                        }
                                    }
                                }
                            }
                            .padding(.top, 4)
                        }

                        if canAddAnotherRoute {
                            NavigationLink {
                                SavedRouteEditorView(onSave: onSave)
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "plus")
                                        .font(.subheadline.weight(.bold))
                                    Text("Add Route")
                                        .font(.subheadline.weight(.semibold))
                                }
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 46)
                                .liquidGlassCapsule(tint: .accentColor, interactive: true)
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 4)
                        } else {
                            Button {
                                HapticFeedback.playImpact(style: .light)
                                subscriptionManager.presentPaywall(trigger: .savedRoutesLimit)
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "lock.fill")
                                        .font(.subheadline.weight(.bold))
                                    Text("Add Unlimited Routes")
                                        .font(.subheadline.weight(.semibold))
                                    Text("PRO")
                                        .font(.system(size: 10, weight: .heavy, design: .rounded))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(.white.opacity(0.24), in: Capsule())
                                }
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 46)
                                .liquidGlassCapsule(tint: .accentColor, interactive: true)
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 4)
                        }
                    }
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Saved Routes")
            .refreshable {
                await onRefresh()
            }
            .toolbar {
                #if DEBUG
                if subscriptionManager.showDebugTierPill {
                    ToolbarItem(placement: .topBarLeading) {
                        DebugTierQuickTogglePill()
                    }
                }
                #endif
                if !savedRoutes.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            Task {
                                await onRefresh()
                            }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .accessibilityLabel("Refresh route estimates")
                    }
                }
            }
        }
    }

    private var emptyRoutesHeroCard: some View {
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

            NavigationLink {
                SavedRouteEditorView(onSave: onSave)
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
        .padding(24)
        .background(
            LinearGradient(
                colors: [
                    Color(.secondarySystemBackground),
                    Color.accentColor.opacity(0.15),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 28, style: .continuous)
        )
    }
}

private struct SavedRouteCard: View {
    let route: SavedRoute
    let displaySymbol: SavedRouteSymbol
    let estimate: SavedRouteEstimate?
    let errorMessage: String?
    let isLoading: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    Circle()
                        .fill(Color.accentColor.opacity(0.14))
                        .frame(width: 42, height: 42)
                    SavedRouteSymbolView(symbol: displaySymbol)
                }

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(route.transitMethod.rawValue)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(routeLineColor, in: Capsule())

                        if let directionTitle = route.plan?.directionTitle {
                            Text(directionTitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    Text(route.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if SavedRoute.normalizedName(route.name) != nil {
                        Text(route.defaultTitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                estimatePill
            }

            HStack {
                if let estimate {
                    Label(estimate.detailText, systemImage: "tram.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("Next at \(estimate.arrival.clockTimeText)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                } else if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Spacer()
                } else if isLoading {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Updating live estimate...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .liquidGlassCapsule(interactive: false)
        }
        .padding(18)
        .background(
            LinearGradient(
                colors: [
                    Color(.secondarySystemBackground),
                    routeLineColor.opacity(0.10),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
        )
    }

    @ViewBuilder
    private var estimatePill: some View {
        if let estimate {
            VStack(alignment: .trailing, spacing: 1) {
                Text(estimate.totalMinutesText)
                    .font(.title3.bold())
                    .foregroundStyle(.primary)
                    .contentTransition(.numericText())
                    .animation(.smooth(duration: 0.25), value: estimate.totalMinutesText)
                Text("TOTAL")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .liquidGlassCapsule(interactive: false)
        } else {
            Image(systemName: isLoading ? "clock.arrow.circlepath" : "clock.badge.exclamationmark")
                .font(.subheadline)
                .foregroundStyle(isLoading ? Color.secondary : Color.orange)
                .padding(10)
                .liquidGlassCircle(interactive: false)
        }
    }

    private var routeLineColor: Color {
        switch route.transitMethod {
        case .line1:
            return Color(red: 0.18, green: 0.58, blue: 0.16)
        case .line2:
            return Color(red: 0.0, green: 0.52, blue: 0.78)
        case .allRail:
            return Color.accentColor
        }
    }
}

private struct LockedSavedRouteCard: View {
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

    private var stations: [TransitStationPair] {
        TransitStation.stationPairs(for: transitMethod)
    }

    private var destinationStations: [TransitStationPair] {
        stations.filter { $0.id != originStationID }
    }

    private var originStation: TransitStationPair? {
        stations.first { $0.id == originStationID }
    }

    private var destinationStation: TransitStationPair? {
        stations.first { $0.id == destinationStationID }
    }

    private var canSave: Bool {
        originStation != nil && destinationStation != nil && originStationID != destinationStationID
    }

    private var routeLineColor: Color {
        switch transitMethod {
        case .line1:
            return Color(red: 0.18, green: 0.58, blue: 0.16)
        case .line2:
            return Color(red: 0.0, green: 0.52, blue: 0.78)
        case .allRail:
            return Color.accentColor
        }
    }

    private var linePickerItems: [SlidingLiquidGlassPicker<TransitMethod>.Item] {
        [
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

    private var effectiveDisplaySymbol: SavedRouteSymbol {
        ProAccessRules.effectiveRouteSymbol(selectedSymbol, isPro: subscriptionManager.isPro)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                routePreviewHeroCard

                lineSection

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
                transitMethod: transitMethod,
                stations: role == .origin ? stations : destinationStations,
                selectedStationID: role == .origin ? originStationID : destinationStationID,
                excludedStationName: role == .destination ? originStation?.name : nil
            ) { chosenStation in
                switch role {
                case .origin:
                    originStationID = chosenStation.id
                case .destination:
                    destinationStationID = chosenStation.id
                }
            }
        }
        .onChange(of: transitMethod) {
            reconcileStationsAfterLineChange()
        }
        .onChange(of: originStationID) {
            ensureDestinationDiffersFromOrigin()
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
                        Text(transitMethod.rawValue)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(routeLineColor, in: Capsule())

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
                    Text("Shared 1 & 2 Line segment")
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

    private var lineSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            editorSectionHeader("Transit Line")

            VStack(alignment: .leading, spacing: 12) {
                SlidingLiquidGlassPicker(
                    items: linePickerItems,
                    selection: $transitMethod,
                    height: 38
                )

                Text(
                    transitMethod == .line2
                        ? "Includes shared stations from Lynnwood to Int'l District/Chinatown plus Eastside stops to Downtown Redmond."
                        : "Runs between Lynnwood City Center, Downtown Seattle, SeaTac/Airport, and Federal Way."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 2)
            }
            .padding(16)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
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
            transitMethod: transitMethod,
            originStationID: originStationID,
            destinationStationID: destinationStationID
        )
    }

    /// Preserves shared 1 & 2 Line stations when switching lines instead of resetting both stops.
    private func reconcileStationsAfterLineChange() {
        let nextStations = stations
        let validIDs = Set(nextStations.map(\.id))

        if !validIDs.contains(originStationID) {
            originStationID = nextStations.first(where: { $0.id != destinationStationID })?.id
                ?? nextStations.first?.id
                ?? ""
        }

        if !validIDs.contains(destinationStationID) || destinationStationID == originStationID {
            destinationStationID = nextStations.first(where: { $0.id != originStationID })?.id
                ?? originStationID
        }
    }

    private func swapOriginAndDestination() {
        guard canSave else { return }
        HapticFeedback.playImpact(style: .light)
        let previousOrigin = originStationID
        originStationID = destinationStationID
        destinationStationID = previousOrigin
    }

    private func ensureDestinationDiffersFromOrigin() {
        guard originStationID == destinationStationID || !destinationStations.contains(where: { $0.id == destinationStationID }) else {
            return
        }
        destinationStationID = destinationStations.first?.id ?? originStationID
    }

    private func enforceNameLimit() {
        guard routeName.count > SavedRoute.maximumNameLength else { return }
        routeName = String(routeName.prefix(SavedRoute.maximumNameLength))
    }

    private func enforceEmojiLimit() {
        let trimmedEmoji = customEmoji.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEmoji.isEmpty else { return }
        let limitedEmoji = String(trimmedEmoji.prefix(1))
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
    let transitMethod: TransitMethod
    let stations: [TransitStationPair]
    let selectedStationID: String
    let excludedStationName: String?
    let onSelect: (TransitStationPair) -> Void

    @State private var searchText = ""

    private var filteredStations: [TransitStationPair] {
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return stations }
        return stations.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
    }

    private var routeLineColor: Color {
        switch transitMethod {
        case .line1:
            return Color(red: 0.18, green: 0.58, blue: 0.16)
        case .line2:
            return Color(red: 0.0, green: 0.52, blue: 0.78)
        case .allRail:
            return Color.accentColor
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 8) {
                        Text(transitMethod.rawValue)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(routeLineColor, in: Capsule())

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
                            Text("Try searching for another \(transitMethod.rawValue) stop.")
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
                                Button {
                                    HapticFeedback.playImpact(style: .light)
                                    onSelect(station)
                                    dismiss()
                                } label: {
                                    HStack(spacing: 14) {
                                        ZStack {
                                            Circle()
                                                .fill((isSelected ? routeLineColor : Color.secondary).opacity(0.14))
                                                .frame(width: 32, height: 32)
                                            Image(systemName: "tram.fill")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(isSelected ? routeLineColor : .secondary)
                                        }

                                        VStack(alignment: .leading, spacing: 3) {
                                            HStack(spacing: 6) {
                                                Text(station.name)
                                                    .font(.body.weight(isSelected ? .semibold : .medium))
                                                    .foregroundStyle(.primary)
                                                    .lineLimit(1)

                                                if station.isOnLine1 && station.isOnLine2 {
                                                    SharedLinesBadge()
                                                }
                                            }

                                            Text("\(transitMethod.primaryDirectionTitle) · \(transitMethod.secondaryDirectionTitle)")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }

                                        Spacer(minLength: 8)

                                        if isSelected {
                                            Image(systemName: "checkmark.circle.fill")
                                                .font(.title3)
                                                .foregroundStyle(routeLineColor)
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
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search \(transitMethod.rawValue) stations")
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

private struct SavedRouteSymbolView: View {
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

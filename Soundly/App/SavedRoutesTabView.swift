import SwiftUI
import UIKit

struct SavedRoutesTabView: View {
    let savedRoutes: [SavedRoute]
    let savedRouteEstimates: [String: SavedRouteEstimate]
    let savedRouteErrors: [String: String]
    let isLoadingSavedRouteEstimates: Bool

    let onSave: (SavedRoute) -> Void
    let onDeleteRoute: (String) -> Void
    let onRefresh: () async -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if savedRoutes.isEmpty {
                        emptyRoutesHeroCard
                    } else {
                        VStack(spacing: 14) {
                            ForEach(savedRoutes) { route in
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
                    SavedRouteSymbolView(symbol: route.displaySymbol)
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

private struct SavedRouteEditorView: View {
    @Environment(\.dismiss) private var dismiss
    let onSave: (SavedRoute) -> Void
    var onDelete: (() -> Void)? = nil

    private let routeID: String?

    @State private var routeName = ""
    @State private var selectedSymbol: SavedRouteSymbol = .default
    @State private var customEmoji = ""
    @State private var transitMethod: TransitMethod = .line1
    @State private var originStationID = TransitStation.line1StationPairs.first?.id ?? ""
    @State private var destinationStationID = TransitStation.line1StationPairs.dropFirst().first?.id ?? ""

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

    private var canSave: Bool {
        originStationID != destinationStationID
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Line & Stations")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)

                    SlidingLiquidGlassPicker(
                        items: TransitMethod.stationPickerMethods.map { method in
                            SlidingLiquidGlassPicker<TransitMethod>.Item(
                                title: method.rawValue,
                                value: method
                            )
                        },
                        selection: $transitMethod,
                        height: 36
                    )

                    VStack(spacing: 0) {
                        HStack {
                            Label("From", systemImage: "circle.dotted")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Picker("From", selection: $originStationID) {
                                ForEach(stations) { station in
                                    Text(station.name).tag(station.id)
                                }
                            }
                            .labelsHidden()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)

                        Divider().padding(.leading, 14)

                        HStack {
                            Label("To", systemImage: "mappin.circle.fill")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Picker("To", selection: $destinationStationID) {
                                ForEach(destinationStations) { station in
                                    Text(station.name).tag(station.id)
                                }
                            }
                            .labelsHidden()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }
                    .background(Color(.systemBackground).opacity(0.6), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                    if let previewRoute, let plan = previewRoute.plan {
                        HStack {
                            Text(plan.directionTitle)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("~\(plan.rideMinutes) min ride")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tint)
                        }
                        .padding(.horizontal, 4)
                    }
                }
                .padding(18)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 24, style: .continuous))

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Custom Label")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(routeName.count)/\(SavedRoute.maximumNameLength)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    TextField("Optional (e.g. Home to Airport)", text: $routeName)
                        .onChange(of: routeName) {
                            enforceNameLimit()
                        }
                        .padding(.horizontal, 16)
                        .frame(height: 44)
                        .liquidGlassCapsule(interactive: true)
                }

                VStack(alignment: .leading, spacing: 12) {
                    Text("Icon")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)

                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 74), spacing: 10)], spacing: 10) {
                        ForEach(SavedRouteSymbol.presets) { symbol in
                            Button {
                                selectedSymbol = symbol
                                if symbol.kind == .emoji {
                                    customEmoji = symbol.value
                                }
                            } label: {
                                SavedRouteSymbolOption(
                                    symbol: symbol,
                                    isSelected: selectedSymbol == symbol
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    TextField("Or type a custom emoji", text: $customEmoji)
                        .onChange(of: customEmoji) {
                            enforceEmojiLimit()
                        }
                        .padding(.horizontal, 16)
                        .frame(height: 44)
                        .liquidGlassCapsule(interactive: true)
                }

                if routeID != nil, let onDelete {
                    Button(role: .destructive) {
                        onDelete()
                        dismiss()
                    } label: {
                        Label("Delete Route", systemImage: "trash")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .liquidGlassCapsule(tint: .red.opacity(0.28), interactive: true)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 4)
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(routeID == nil ? "Add Route" : "Edit Route")
        .navigationBarTitleDisplayMode(.inline)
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
        .onChange(of: transitMethod) {
            selectDefaultStations()
        }
        .onChange(of: originStationID) {
            ensureDestinationDiffersFromOrigin()
        }
    }

    private var previewRoute: SavedRoute? {
        guard canSave else { return nil }
        return SavedRoute(
            id: routeID ?? UUID().uuidString,
            name: routeName,
            symbol: selectedSymbol,
            transitMethod: transitMethod,
            originStationID: originStationID,
            destinationStationID: destinationStationID
        )
    }

    private func selectDefaultStations() {
        let nextStations = stations
        originStationID = nextStations.first?.id ?? ""
        destinationStationID = nextStations.dropFirst().first?.id ?? originStationID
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

private struct SavedRouteSymbolOption: View {
    let symbol: SavedRouteSymbol
    let isSelected: Bool

    var body: some View {
        VStack(spacing: 6) {
            SavedRouteSymbolView(symbol: symbol)
                .frame(width: 28, height: 28)

            Text(symbol.label)
                .font(.caption2)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, minHeight: 60)
        .padding(.horizontal, 6)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.15) : Color(.secondarySystemBackground))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.5)
        }
        .accessibilityLabel(symbol.label)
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

import SwiftUI

// This file owns everything specific to the Saved Routes tab:
// the list of saved routes, each row, the add/edit form, and the symbol picker.
struct SavedRoutesTabView: View {
    // The tab receives data and callbacks from ContentView so storage and networking stay centralized.
    // `let` means these values are constants from this view's perspective.
    // If a route changes, ContentView sends a new value and SwiftUI redraws this view.
    let savedRoutes: [SavedRoute]

    // A dictionary stores estimates by route ID.
    // Example: savedRouteEstimates["abc123"] returns the estimate for the route whose id is abc123.
    let savedRouteEstimates: [String: SavedRouteEstimate]
    let savedRouteErrors: [String: String]
    let isLoadingSavedRouteEstimates: Bool

    // These are callback functions. The tab does not know how persistence works;
    // it simply says "save this route" or "delete these rows" and ContentView handles it.
    let onSave: (SavedRoute) -> Void
    let onDelete: (IndexSet) -> Void
    let onRefresh: () async -> Void

    var body: some View {
        // NavigationStack lets the list push the add/edit screen when a NavigationLink is tapped.
        NavigationStack {
            List {
                Section {
                    if savedRoutes.isEmpty {
                        // ContentUnavailableView is Apple's standard empty-state view.
                        ContentUnavailableView(
                            "No Saved Routes",
                            systemImage: "point.topleft.down.curvedto.point.bottomright.up",
                            description: Text("Add a route from one station to another to see the current estimated travel time.")
                        )
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    } else {
                        // ForEach repeats the row UI once for each SavedRoute in the array.
                        ForEach(savedRoutes) { route in
                            NavigationLink {
                                // Tapping a saved route opens the same editor, pre-filled with that route.
                                SavedRouteEditorView(route: route) { updatedRoute in
                                    onSave(updatedRoute)
                                }
                            } label: {
                                // The row gets route data plus any estimate/error currently known for that route.
                                SavedRouteRow(
                                    route: route,
                                    estimate: savedRouteEstimates[route.id],
                                    errorMessage: savedRouteErrors[route.id],
                                    isLoading: isLoadingSavedRouteEstimates
                                )
                            }
                            .listRowBackground(
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .fill(.thinMaterial)
                            )
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        }
                        // Swipe-to-delete supplies offsets into the savedRoutes array.
                        .onDelete(perform: onDelete)
                    }
                }

                Section {
                    NavigationLink {
                        // No `route:` argument means the editor starts in "new route" mode.
                        SavedRouteEditorView { route in
                            onSave(route)
                        }
                    } label: {
                        Label("Add Route", systemImage: "plus.circle.fill")
                            .font(.headline)
                            .foregroundStyle(Color.accentColor)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                    }
                }
                .listRowBackground(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(.thinMaterial)
                )
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 6, trailing: 16))
            }
            .navigationTitle("Saved Routes")
            .scrollContentBackground(.hidden)
            .background(Color.clear)
            .toolbar {
                if !savedRoutes.isEmpty {
                    Button {
                        // Button actions cannot be async directly, so create a Task to call async work.
                        Task {
                            await onRefresh()
                        }
                    } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                }
            }
        }
    }
}

// A single row in the Saved Routes list.
// It is private because no other file needs to create this row directly.
private struct SavedRouteRow: View {
    let route: SavedRoute
    let estimate: SavedRouteEstimate?
    let errorMessage: String?
    let isLoading: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                // The route's symbol can be either an SF Symbol or an emoji.
                SavedRouteSymbolView(symbol: route.displaySymbol)
                    .frame(width: 28, height: 28)

                VStack(alignment: .leading, spacing: 4) {
                    // `route.title` uses the custom name when present, otherwise "From to To".
                    Text(route.title)
                        .font(.headline)
                    Text(routeSubtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                // A @ViewBuilder property can return different view shapes from if/else branches.
                estimateBadge
            }

            if let estimate {
                // `if let` unwraps an optional. Inside this block, estimate is a real value.
                Text(estimate.detailText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Next train at \(estimate.arrival.clockTimeText)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let errorMessage {
                // Show row-specific failure without affecting other saved routes.
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if isLoading {
                // While estimates are loading, rows can show a small progress state.
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Updating estimate...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 12)
    }

    private var routeSubtitle: String {
        // If there is no custom name, the main title is already the endpoint description.
        // In that case, the subtitle only needs to show direction.
        if SavedRoute.normalizedName(route.name) == nil {
            return route.plan?.directionTitle ?? route.transitMethod.rawValue
        }

        // If the main title is custom, include endpoints in the subtitle so the route stays clear.
        return "\(route.defaultTitle) • \(route.plan?.directionTitle ?? route.transitMethod.rawValue)"
    }

    @ViewBuilder
    private var estimateBadge: some View {
        if let estimate {
            VStack(alignment: .trailing, spacing: 2) {
                Text(estimate.totalMinutesText)
                    .font(.title3.bold())
                    .contentTransition(.numericText())
                    .animation(.smooth(duration: 0.25), value: estimate.totalMinutesText)
                Text("total")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
        } else {
            Image(systemName: isLoading ? "clock.arrow.circlepath" : "clock.badge.exclamationmark")
                .foregroundStyle(isLoading ? Color.secondary : Color.orange)
        }
    }
}

// The add/edit form for a saved route.
// One view handles both cases because editing and creating routes need the same fields.
private struct SavedRouteEditorView: View {
    // `dismiss` is provided by SwiftUI. Calling dismiss() pops this form off the navigation stack.
    @Environment(\.dismiss) private var dismiss
    let onSave: (SavedRoute) -> Void

    // Existing routes have IDs. New routes get a fresh UUID when previewRoute is built.
    private let routeID: String?

    // These @State properties are the temporary form values.
    // They can change as the user types/picks before anything is saved permanently.
    @State private var routeName = ""
    @State private var selectedSymbol: SavedRouteSymbol = .default
    @State private var customEmoji = ""
    @State private var transitMethod: TransitMethod = .line1
    @State private var originStationID = TransitStation.line1StationPairs.first?.id ?? ""
    @State private var destinationStationID = TransitStation.line1StationPairs.dropFirst().first?.id ?? ""

    init(route: SavedRoute? = nil, onSave: @escaping (SavedRoute) -> Void) {
        self.routeID = route?.id
        self.onSave = onSave

        if let route {
            // Editing mode: copy the saved route into local @State fields.
            // The underscore form (`_routeName`) initializes the State wrapper itself.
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

    /// Returns the station list for the selected line in the editor.
    private var stations: [TransitStationPair] {
        TransitStation.stationPairs(for: transitMethod)
    }

    /// Returns possible destinations after removing the currently selected origin.
    private var destinationStations: [TransitStationPair] {
        // Prevent "From" and "To" from being the same station.
        stations.filter { $0.id != originStationID }
    }

    /// Enables saving only when the route has two different endpoints.
    private var canSave: Bool {
        originStationID != destinationStationID
    }

    var body: some View {
        Form {
            Section("Name") {
                // TextField binds directly to routeName, so typing updates @State immediately.
                TextField("Home to Airport", text: $routeName)
                    .onChange(of: routeName) {
                        enforceNameLimit()
                    }

                HStack {
                    Text("Leave blank to use \(originStationID) to \(destinationStationID).")
                    Spacer()
                    Text("\(routeName.count)/\(SavedRoute.maximumNameLength)")
                }
                .font(.caption)
                .foregroundStyle(routeName.count >= SavedRoute.maximumNameLength ? .orange : .secondary)
            }

            Section("Symbol") {
                // A grid keeps the icon choices scannable without making the form too tall.
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 82), spacing: 10)], spacing: 10) {
                    ForEach(SavedRouteSymbol.presets) { symbol in
                        Button {
                            // Selecting a preset updates the route symbol used by previewRoute.
                            selectedSymbol = symbol
                            if symbol.kind == .emoji {
                                // Keep the custom emoji field in sync when an emoji preset is tapped.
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
                .padding(.vertical, 4)

                TextField("Custom emoji", text: $customEmoji)
                    .onChange(of: customEmoji) {
                        // Typing here turns the route symbol into a custom emoji symbol.
                        enforceEmojiLimit()
                    }
            }

            Section("Line") {
                // The line picker controls which station array appears in the From/To pickers.
                Picker("Line", selection: $transitMethod) {
                    ForEach(TransitMethod.stationPickerMethods) { method in
                        Text(method.rawValue).tag(method)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section("Route") {
                Picker("From", selection: $originStationID) {
                    ForEach(stations) { station in
                        // `.tag(station.id)` is the value written into originStationID when tapped.
                        Text(station.name).tag(station.id)
                    }
                }

                Picker("To", selection: $destinationStationID) {
                    ForEach(destinationStations) { station in
                        // The destination list excludes originStationID.
                        Text(station.name).tag(station.id)
                    }
                }
            }

            if let previewRoute = previewRoute, let plan = previewRoute.plan {
                // This section previews the route logic before the user taps Save.
                Section("Estimate Basis") {
                    LabeledContent("Direction", value: plan.directionTitle)
                    LabeledContent("Ride time", value: "\(plan.rideMinutes) min")
                }
            }
        }
        .navigationTitle(routeID == nil ? "Add Route" : "Edit Route")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    if let route = previewRoute {
                        // Saving sends the route back to ContentView, then closes the form.
                        onSave(route)
                        dismiss()
                    }
                }
                .disabled(!canSave)
            }
        }
        .onChange(of: transitMethod) {
            selectDefaultStations()
        }
        .onChange(of: originStationID) {
            // If the origin changes to the current destination, choose the next valid destination.
            ensureDestinationDiffersFromOrigin()
        }
    }

    /// Builds the route represented by the form without saving it yet.
    private var previewRoute: SavedRoute? {
        // Returning nil disables save and hides route preview when the form is invalid.
        guard canSave else {
            return nil
        }

        return SavedRoute(
            id: routeID ?? UUID().uuidString,
            name: routeName,
            symbol: selectedSymbol,
            transitMethod: transitMethod,
            originStationID: originStationID,
            destinationStationID: destinationStationID
        )
    }

    /// Resets From/To when the user switches lines so IDs never point at the old line.
    private func selectDefaultStations() {
        let nextStations = stations
        originStationID = nextStations.first?.id ?? ""
        destinationStationID = nextStations.dropFirst().first?.id ?? originStationID
    }

    /// Moves the destination away from the origin if a picker change makes them match.
    private func ensureDestinationDiffersFromOrigin() {
        guard originStationID == destinationStationID || !destinationStations.contains(where: { $0.id == destinationStationID }) else {
            return
        }

        destinationStationID = destinationStations.first?.id ?? originStationID
    }

    /// Trims route names to the app-wide list-friendly character limit.
    private func enforceNameLimit() {
        guard routeName.count > SavedRoute.maximumNameLength else {
            return
        }

        routeName = String(routeName.prefix(SavedRoute.maximumNameLength))
    }

    /// Converts the custom emoji field into a one-glyph route symbol.
    private func enforceEmojiLimit() {
        let trimmedEmoji = customEmoji.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEmoji.isEmpty else {
            return
        }

        // Keep custom symbols compact; the row icon is designed for one glyph.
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
                .frame(width: 30, height: 30)

            Text(symbol.label)
                .font(.caption2)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, minHeight: 62)
        .padding(.horizontal, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.14) : Color(.secondarySystemBackground))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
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
                    .font(.title3)
                    .foregroundStyle(.tint)
            case .emoji:
                Text(symbol.value)
                    .font(.title3)
            }
        }
    }
}

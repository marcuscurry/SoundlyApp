import SwiftUI
@preconcurrency import UserNotifications

/// Settings screen for managing recurring commute alerts (delay + "leave now" for a usual train).
struct CommuteAlertsView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @State private var alerts: [CommuteAlert] = []
    @State private var routes: [SavedRoute] = []
    @State private var editingAlert: CommuteAlert?
    @State private var permissionDenied = false

    var body: some View {
        List {
            if routes.isEmpty {
                Section {
                    Label("Save a route first, then choose it here.", systemImage: "info.circle")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            if permissionDenied {
                Section {
                    Button {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        Label("Notifications are off. Tap to enable in Settings.", systemImage: "bell.slash.fill")
                            .font(.subheadline)
                            .foregroundStyle(.orange)
                    }
                }
            }

            Section {
                ForEach(alerts) { alert in
                    alertRow(alert)
                }
                .onDelete(perform: delete)

                Button {
                    guard let first = routes.first else { return }
                    editingAlert = CommuteAlert(
                        routeID: first.id,
                        originStationID: first.originStationID,
                        destinationStationID: first.destinationStationID,
                        transitMethod: first.transitMethod
                    )
                } label: {
                    Label("Add Commute Alert", systemImage: "plus.circle.fill")
                }
                .disabled(routes.isEmpty)
            } footer: {
                Text("“Leave now” reminders arrive on schedule. Delay alerts check live arrivals shortly before your train; iOS decides when background checks run, so open Soundly now and then for best results.")
            }
        }
        .navigationTitle("Commute Alerts")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editingAlert) { alert in
            CommuteAlertEditor(alert: alert, routes: routes) { saved in
                upsert(saved)
            }
        }
        .task { await refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refresh() } }
        }
    }

    private func alertRow(_ alert: CommuteAlert) -> some View {
        let route = routes.first { $0.id == alert.routeID }.map { alert.resolvedRoute(matching: $0) }
        return HStack {
            Button {
                editingAlert = alert
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(alert.clockText) · \(route?.defaultTitle ?? "Route removed")")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(route == nil ? .secondary : .primary)
                    Text(rowSubtitle(alert, route: route))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)

            Spacer()

            Toggle("Enabled", isOn: Binding(
                get: { alert.isEnabled },
                set: { newValue in
                    var updated = alert
                    updated.isEnabled = newValue
                    upsert(updated)
                }
            ))
            .labelsHidden()
        }
    }

    private func rowSubtitle(_ alert: CommuteAlert, route: SavedRoute?) -> String {
        guard let route else { return alert.weekdaySummary }
        let stationID = alert.timeAnchor == .destination ? route.destinationStationID : route.originStationID
        return "Arrives at \(TransitActivityAttributes.compactStationTitle(stationID)) · \(alert.weekdaySummary)"
    }

    private func refresh() async {
        alerts = CommuteAlertService.loadAlerts()
        let decoded = SavedRoute.decodeList(from: SharedStore.defaults.string(forKey: SharedStore.savedRoutesKey) ?? "[]")
        routes = ProAccessRules.partitionedRoutes(decoded, isPro: subscriptionManager.isPro).active
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        permissionDenied = status == .denied
    }

    private func upsert(_ alert: CommuteAlert) {
        if let index = alerts.firstIndex(where: { $0.id == alert.id }) {
            alerts[index] = alert
        } else {
            alerts.append(alert)
        }
        persist()
    }

    private func delete(at offsets: IndexSet) {
        alerts.remove(atOffsets: offsets)
        persist()
    }

    private func persist() {
        CommuteAlertService.saveAlerts(alerts)
        let hasActiveEnabledAlert = alerts.contains {
            $0.isEnabled && ($0.notifyLeaveNow || $0.notifyDelays)
        }
        Task {
            if hasActiveEnabledAlert {
                let granted = await CommuteAlertService.ensureNotificationPermission()
                permissionDenied = !granted
            } else {
                let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
                permissionDenied = status == .denied
            }
            await CommuteAlertService.rescheduleAll()
        }
    }
}

private struct CommuteAlertEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var alert: CommuteAlert
    let routes: [SavedRoute]
    let onSave: (CommuteAlert) -> Void

    private var timeBinding: Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(
                    bySettingHour: alert.hour, minute: alert.minute, second: 0, of: .now
                ) ?? .now
            },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                alert.minutesAfterMidnight = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            }
        )
    }

    private var selectedBaseRoute: SavedRoute? {
        routes.first { $0.id == alert.routeID }
    }

    private var selectedRoute: SavedRoute? {
        selectedBaseRoute.map { alert.resolvedRoute(matching: $0) }
    }

    private func stationName(_ anchor: CommuteTimeAnchor) -> String {
        guard let route = selectedRoute else {
            return anchor == .destination ? "destination" : "origin"
        }
        let stationID = anchor == .destination ? route.destinationStationID : route.originStationID
        return TransitActivityAttributes.compactStationTitle(stationID)
    }

    private var boardingHint: String? {
        guard alert.timeAnchor == .destination,
              let ride = selectedRoute?.plan?.rideMinutes, ride > 0 else { return nil }
        return "Board at \(stationName(.origin)) around \(alert.boardingClockText(rideMinutes: ride)) (\(ride) min ride)."
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Route", selection: $alert.routeID) {
                        ForEach(routes) { route in
                            Text(route.title).tag(route.id)
                        }
                    }
                    .onChange(of: alert.routeID) { _, newRouteID in
                        if let picked = routes.first(where: { $0.id == newRouteID }) {
                            alert.originStationID = picked.originStationID
                            alert.destinationStationID = picked.destinationStationID
                            alert.transitMethod = picked.transitMethod
                        }
                    }
                    if let currentRoute = selectedRoute {
                        HStack {
                            Text("\(TransitActivityAttributes.compactStationTitle(currentRoute.originStationID)) → \(TransitActivityAttributes.compactStationTitle(currentRoute.destinationStationID))")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                alert.originStationID = currentRoute.destinationStationID
                                alert.destinationStationID = currentRoute.originStationID
                                alert.transitMethod = currentRoute.transitMethod
                            } label: {
                                Label("Swap", systemImage: "arrow.left.arrow.right")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    Picker("Time is when train", selection: $alert.timeAnchor) {
                        Text("Arrives at \(stationName(.destination))").tag(CommuteTimeAnchor.destination)
                        Text("Arrives at \(stationName(.origin))").tag(CommuteTimeAnchor.origin)
                    }
                    DatePicker(
                        "Arrives at \(stationName(alert.timeAnchor))",
                        selection: timeBinding,
                        displayedComponents: .hourAndMinute
                    )
                } header: {
                    Text("Usual Train")
                } footer: {
                    if let boardingHint {
                        Text(boardingHint)
                    }
                }

                Section("Days") {
                    HStack(spacing: 6) {
                        ForEach(1...7, id: \.self) { day in
                            dayButton(day)
                        }
                    }
                }

                Section {
                    Toggle("“Leave now” reminders", isOn: $alert.notifyLeaveNow)
                    if alert.notifyLeaveNow {
                        ForEach(CommuteAlert.reminderOptions, id: \.self) { minutes in
                            reminderRow(minutes)
                        }
                    }
                } header: {
                    Text("Reminders")
                } footer: {
                    if alert.notifyLeaveNow {
                        Text(reminderFooter)
                    }
                }

                Section {
                    Toggle("Delay alerts", isOn: $alert.notifyDelays)
                } footer: {
                    Text("Get notified if your usual train is running late.")
                }
            }
            .navigationTitle("Commute Alert")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let currentRoute = selectedRoute,
                           alert.originStationID == nil || alert.destinationStationID == nil {
                            alert.originStationID = currentRoute.originStationID
                            alert.destinationStationID = currentRoute.destinationStationID
                            alert.transitMethod = currentRoute.transitMethod
                        }
                        onSave(alert)
                        dismiss()
                    }
                    .disabled(
                        alert.weekdays.isEmpty ||
                        (!alert.notifyLeaveNow && !alert.notifyDelays) ||
                        (alert.notifyLeaveNow && alert.reminderMinutesBefore.isEmpty)
                    )
                }
            }
        }
    }

    private var rideMinutes: Int {
        selectedRoute?.plan?.rideMinutes ?? 0
    }

    private var reminderFooter: String {
        guard let longest = alert.reminderMinutesBefore.first else {
            return "Pick at least one reminder."
        }
        let preview = CommuteAlertPlanner.leaveNowContent(
            for: alert,
            minutesBefore: longest,
            originName: stationName(.origin),
            destinationName: stationName(.destination),
            routeTitle: selectedRoute?.title ?? "",
            rideMinutes: rideMinutes
        )
        return "Choose up to \(CommuteAlert.maximumReminderCount). Example: “\(preview.title). \(preview.body)”"
    }

    private func reminderRow(_ minutes: Int) -> some View {
        let isOn = alert.reminderMinutesBefore.contains(minutes)
        let atLimit = alert.reminderMinutesBefore.count >= CommuteAlert.maximumReminderCount
        return Button {
            var updated = alert.reminderMinutesBefore
            if isOn {
                updated.removeAll { $0 == minutes }
            } else {
                updated.append(minutes)
            }
            alert.reminderMinutesBefore = CommuteAlert.normalizedReminders(updated)
        } label: {
            HStack {
                Text(CommuteAlert.reminderLabel(minutes: minutes))
                    .foregroundStyle(!isOn && atLimit ? Color.secondary : Color.primary)
                Spacer()
                if isOn {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.accentColor)
                        .fontWeight(.semibold)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isOn && atLimit)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func dayButton(_ day: Int) -> some View {
        let symbols = Calendar.current.veryShortWeekdaySymbols
        let isOn = alert.weekdays.contains(day)
        return Button {
            if isOn { alert.weekdays.remove(day) } else { alert.weekdays.insert(day) }
        } label: {
            Text(symbols[day - 1])
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 34)
                .background(isOn ? Color.accentColor : Color.secondary.opacity(0.15), in: Circle())
                .foregroundStyle(isOn ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Calendar.current.weekdaySymbols[day - 1])
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

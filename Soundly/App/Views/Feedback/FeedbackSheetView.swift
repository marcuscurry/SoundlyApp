import SwiftUI

struct FeedbackSheetView: View {
    let draft: FeedbackDraftContext
    private let feedbackService: FeedbackService

    @Environment(AuthManager.self) private var authManager
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var selectedCategory: FeedbackCategory
    @State private var selectedTopic: String
    @State private var selectedAccuracyRating: ArrivalAccuracyRating?
    @State private var messageText: String
    @State private var includeDiagnostics = true
    @State private var errorMessage: String?
    @FocusState private var isMessageFocused: Bool

    init(draft: FeedbackDraftContext, feedbackService: FeedbackService? = nil) {
        self.draft = draft
        self.feedbackService = feedbackService ?? .shared
        let cat = draft.initialCategory
        let resolvedTopic = draft.initialTopic ?? cat.quickTopics.first ?? "General"
        _selectedCategory = State(initialValue: cat)
        _selectedTopic = State(initialValue: resolvedTopic)
        _selectedAccuracyRating = State(initialValue: draft.accuracyRating)
        _messageText = State(initialValue: draft.initialMessage)
    }

    private var diagnosticsPreview: FeedbackDiagnosticsSnapshot {
        FeedbackDiagnosticsSnapshot.capture(
            isPro: subscriptionManager.isPro,
            lastApiStatus: feedbackService.lastApiStatus
        )
    }

    private var canSubmit: Bool {
        guard authManager.currentUser != nil else { return false }
        guard !feedbackService.isSubmitting else { return false }
        if selectedCategory == .arrivalAccuracy {
            return selectedAccuracyRating != nil
        }
        return !messageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var pickerItems: [SlidingLiquidGlassPicker<FeedbackCategory>.Item] {
        FeedbackCategory.manualPickerCategories.map { category in
            .init(title: category.pickerTitle, value: category)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    if authManager.currentUser == nil {
                        guestFeedbackSignInCard
                    }

                    if let watchedTrain = draft.watchedTrain {
                        watchedTrainContextCard(watchedTrain)
                    }

                    if selectedCategory == .arrivalAccuracy {
                        accuracyRatingSection
                    } else {
                        categoryPickerSection
                        quickTopicsSection
                    }

                    detailsInputSection

                    diagnosticsSection

                    if draft.entryPoint == .shakeBanner || draft.entryPoint == .screenshotBanner {
                        shakeToggleFootnoteCard
                    }

                    if let errorMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(.primary)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color(.systemGroupedBackground))
            .navigationTitle(selectedCategory.sheetNavigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task {
                            await handleSend()
                        }
                    } label: {
                        if feedbackService.isSubmitting {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text("Send")
                                .fontWeight(.bold)
                        }
                    }
                    .disabled(!canSubmit)
                }
            }
            .onChange(of: selectedCategory) { _, newCategory in
                if !newCategory.quickTopics.contains(selectedTopic) {
                    selectedTopic = newCategory.quickTopics.first ?? "General"
                }
                errorMessage = nil
            }
        }
    }

    // MARK: - Subviews

    private func watchedTrainContextCard(_ watched: WatchedTrainFeedbackContext) -> some View {
        let isLine2 = watched.lineLabel.contains("2")
        let badgeColor = isLine2
            ? Color(red: 0.0, green: 0.49, blue: 0.68)
            : Color(red: 0.18, green: 0.61, blue: 0.22)

        return HStack(spacing: 12) {
            Text(watched.lineLabel)
                .font(.caption.weight(.heavy))
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(badgeColor, in: RoundedRectangle(cornerRadius: 9, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(watched.headsign.isEmpty ? watched.displayStationName : "To \(watched.headsign)")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.primary)
                Text(watched.summaryLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
        .padding(14)
        .liquidGlassCard(cornerRadius: 20, tint: badgeColor)
    }

    private var categoryPickerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Category")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if let badge = AppDistributionEnvironment.current.displayBadge {
                    Text("\(badge) · \(draft.entryPoint.badgeLabel)")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                }
            }
            .padding(.horizontal, 4)

            SlidingLiquidGlassPicker(
                items: pickerItems,
                selection: $selectedCategory,
                height: 38
            )
        }
    }

    private var accuracyRatingSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Arrival Accuracy")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(ArrivalAccuracyRating.allCases) { rating in
                    let isSelected = selectedAccuracyRating == rating
                    Button {
                        HapticFeedback.playImpact(style: .light)
                        selectedAccuracyRating = rating
                        selectedTopic = rating.displayTitle
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: rating.systemImage)
                                .font(.caption.weight(.bold))
                            Text(rating.displayTitle)
                                .font(.caption.weight(.bold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                        .background(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .fill(isSelected ? Color.accentColor : Color(.secondarySystemGroupedBackground))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(
                                    isSelected ? Color.accentColor : Color.primary.opacity(0.10),
                                    lineWidth: 1
                                )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var quickTopicsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Quick Topic")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

            FeedbackFlowLayout(spacing: 8) {
                ForEach(selectedCategory.quickTopics, id: \.self) { topic in
                    let isSelected = selectedTopic == topic
                    Button {
                        HapticFeedback.playImpact(style: .light)
                        selectedTopic = topic
                    } label: {
                        Text(topic)
                            .font(.caption.weight(isSelected ? .bold : .medium))
                            .foregroundStyle(isSelected ? Color.white : Color.primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(
                                Capsule()
                                    .fill(
                                        isSelected
                                            ? Color.accentColor
                                            : Color(.secondarySystemGroupedBackground)
                                    )
                            )
                            .overlay(
                                Capsule()
                                    .strokeBorder(
                                        isSelected
                                            ? Color.accentColor
                                            : Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08),
                                        lineWidth: 1
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var detailsInputSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(selectedCategory == .arrivalAccuracy ? "Notes (Optional)" : "Details")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if messageText.count > 1_600 {
                    Text("\(messageText.count)/\(FeedbackSubmissionPayload.maximumMessageLength)")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(messageText.count >= FeedbackSubmissionPayload.maximumMessageLength ? .orange : .secondary)
                }
            }
            .padding(.horizontal, 4)

            TextField(
                selectedCategory.placeholderText,
                text: $messageText,
                axis: .vertical
            )
            .lineLimit(4...9)
            .font(.subheadline)
            .focused($isMessageFocused)
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color(.secondarySystemGroupedBackground))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(
                        isMessageFocused ? Color.accentColor.opacity(0.75) : Color.primary.opacity(0.08),
                        lineWidth: isMessageFocused ? 1.5 : 1
                    )
            )
            .onChange(of: messageText) { _, newValue in
                if newValue.count > FeedbackSubmissionPayload.maximumMessageLength {
                    messageText = String(newValue.prefix(FeedbackSubmissionPayload.maximumMessageLength))
                }
            }
        }
    }

    private var diagnosticsSection: some View {
        let diag = diagnosticsPreview
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.accentColor.opacity(0.14))
                        .frame(width: 32, height: 32)
                    Image(systemName: "shield.lefthalf.filled")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tint)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("Include App Diagnostics")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("No GPS coordinates, email, or personal Ride Stats")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Toggle("", isOn: $includeDiagnostics)
                    .labelsHidden()
            }

            if includeDiagnostics {
                Divider()

                FeedbackFlowLayout(spacing: 6) {
                    diagnosticBadge("v\(diag.appVersion) (\(diag.buildNumber))", tint: .blue)
                    diagnosticBadge("iOS \(diag.iosVersion)", tint: .secondary)
                    if !diag.selectedStationName.isEmpty {
                        diagnosticBadge(diag.selectedStationName, tint: Color(red: 0.18, green: 0.61, blue: 0.22))
                    }
                    if !diag.transitFilter.isEmpty {
                        diagnosticBadge(diag.transitFilter, tint: .indigo)
                    }
                    diagnosticBadge(diag.isPro ? "Soundly Pro" : "Free Tier", tint: .teal)
                    diagnosticBadge(
                        diag.lastApiStatus.hasPrefix("ok") ? "API: Healthy" : "API: \(diag.lastApiStatus)",
                        tint: diag.lastApiStatus.hasPrefix("ok") ? .green : .orange
                    )
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var shakeToggleFootnoteCard: some View {
        @Bindable var bindableFeedback = feedbackService
        return HStack(spacing: 12) {
            Image(systemName: "iphone.radiowaves.left.and.right")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("Shake & Screenshot Prompt")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                Text("Show quick bug report banner when shaking or taking a screenshot")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("", isOn: $bindableFeedback.isShakeAndScreenshotPromptEnabled)
                .labelsHidden()
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
    }

    private func diagnosticBadge(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(tint)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private var guestFeedbackSignInCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "person.crop.circle.badge.checkmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.tint)
                Text("Sign in to send in-app reports, or email support directly.")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.primary)
            }

            HStack(spacing: 10) {
                Button {
                    HapticFeedback.playImpact(style: .light)
                    feedbackService.deferDraftForSignIn(
                        FeedbackDraftContext(
                            initialCategory: selectedCategory,
                            initialTopic: selectedTopic,
                            initialMessage: messageText,
                            entryPoint: draft.entryPoint,
                            accuracyRating: selectedAccuracyRating,
                            watchedTrain: draft.watchedTrain
                        )
                    )
                    dismiss()
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(360))
                        authManager.presentSignInSheet()
                    }
                } label: {
                    Label("Sign In", systemImage: "person.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .liquidGlassCapsule(tint: .accentColor, interactive: true)
                }
                .buttonStyle(.plain)

                Button {
                    HapticFeedback.playImpact(style: .light)
                    let mailURL = composeSupportMailURL()
                    UIApplication.shared.open(mailURL, options: [:]) { opened in
                        if !opened {
                            UIPasteboard.general.string = "support@rozar.net"
                            errorMessage = "No Mail app configured — copied support@rozar.net to your clipboard."
                        }
                    }
                } label: {
                    Label("Email Support", systemImage: "envelope.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .liquidGlassCapsule(interactive: true)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.24), lineWidth: 1)
        )
    }

    private func composeSupportMailURL() -> URL {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = "support@rozar.net"
        let subject = "Soundly \(selectedCategory.pickerTitle): \(selectedTopic)"
        var bodyLines: [String] = []
        let trimmed = messageText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            bodyLines.append(trimmed)
        }
        if let rating = selectedAccuracyRating {
            bodyLines.append("Accuracy rating: \(rating.displayTitle)")
        }
        if let watched = draft.watchedTrain {
            bodyLines.append("Watched train: \(watched.lineLabel) · \(watched.summaryLine)")
        }
        if includeDiagnostics {
            let diag = diagnosticsPreview
            bodyLines.append("")
            bodyLines.append("--- Diagnostics ---")
            bodyLines.append("Soundly v\(diag.appVersion) (\(diag.buildNumber)) · iOS \(diag.iosVersion)")
            if !diag.selectedStationName.isEmpty {
                bodyLines.append("Station: \(diag.selectedStationName) (\(diag.transitFilter))")
            }
            bodyLines.append("Feed: \(diag.lastApiStatus)")
        }
        components.queryItems = [
            URLQueryItem(name: "subject", value: subject),
            URLQueryItem(name: "body", value: bodyLines.joined(separator: "\n")),
        ]
        return components.url ?? ReleaseInfo.supportEmailURL
    }

    private func handleSend() async {
        guard let uid = authManager.currentUser?.uid else {
            errorMessage = FeedbackSubmissionError.unauthenticated.localizedDescription
            return
        }

        errorMessage = nil
        do {
            try await feedbackService.submit(
                uid: uid,
                category: selectedCategory,
                topic: selectedTopic,
                message: messageText,
                entryPoint: draft.entryPoint,
                includeDiagnostics: includeDiagnostics,
                isPro: subscriptionManager.isPro,
                accuracyRating: selectedCategory == .arrivalAccuracy ? selectedAccuracyRating : nil,
                watchedTrain: draft.watchedTrain
            )
            HapticFeedback.playNotification(type: .success)
            feedbackService.showConfirmationToast("Feedback sent — thank you!")
            dismiss()
        } catch {
            HapticFeedback.playNotification(type: .error)
            errorMessage = error.localizedDescription
        }
    }
}

/// Simple wrapping horizontal flow layout for quick-topic pills and diagnostic chips.
struct FeedbackFlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + size.width > maxWidth {
                currentX = 0
                currentY += rowHeight + spacing
                rowHeight = 0
            }
            usedWidth = max(usedWidth, currentX + size.width)
            currentX += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }

        return CGSize(width: min(usedWidth, maxWidth), height: currentY + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > bounds.minX && currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                proposal: ProposedViewSize(size)
            )
            currentX += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

import PhotosUI
import SwiftUI
import UIKit

struct AccountView: View {
    @Environment(AuthManager.self) private var authManager
    @Environment(UserProfileSyncService.self) private var profileSync
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @AppStorage(SharedStore.distanceUnitKey, store: SharedStore.defaults) private var distanceUnitRaw = "miles"

    private var statsStore = RideStatsStore.shared

    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var isProcessingPhoto = false
    @State private var isShowingEditProfile = false
    @State private var isShowingChangePassword = false
    @State private var isShowingDeleteAccount = false
    @State private var isShowingClearGuestDataConfirm = false

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            if let user = authManager.currentUser {
                VStack(alignment: .leading, spacing: 20) {
                    profileHeroCard(user: user)

                    if let statusMessage = authManager.statusMessage {
                        feedbackBanner(message: statusMessage, systemImage: "checkmark.circle.fill", tint: .green)
                    } else if let errorMessage = authManager.errorMessage {
                        feedbackBanner(message: errorMessage, systemImage: "exclamationmark.triangle.fill", tint: .red)
                    } else if case .error(let syncErrorMessage) = profileSync.syncState {
                        HStack(spacing: 10) {
                            Image(systemName: "exclamationmark.icloud.fill")
                                .foregroundStyle(.orange)
                            Text(syncErrorMessage)
                                .font(.footnote)
                                .foregroundStyle(.primary)
                            Spacer(minLength: 4)
                            Button("Retry") {
                                Task {
                                    await profileSync.pushCurrentPreferences(for: user, force: true)
                                    if !profileSync.currentAvatarBase64.isEmpty {
                                        _ = await profileSync.updateAvatar(base64: profileSync.currentAvatarBase64, for: user)
                                    }
                                }
                            }
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.orange)
                        }
                        .padding(14)
                        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }

                    rideStatsSection

                    VStack(alignment: .leading, spacing: 10) {
                        sectionHeader("Profile & Security")

                        VStack(spacing: 0) {
                            accountActionRow(
                                title: "Edit Display Name",
                                subtitle: user.displayName.isEmpty ? "Add a name" : user.displayName,
                                systemImage: "person.text.rectangle"
                            ) {
                                authManager.clearMessages()
                                isShowingEditProfile = true
                            }

                            if user.usesPasswordAuth {
                                Divider().padding(.leading, 52)

                                accountActionRow(
                                    title: "Change Password",
                                    subtitle: "Update your account password",
                                    systemImage: "key.fill"
                                ) {
                                    authManager.clearMessages()
                                    isShowingChangePassword = true
                                }

                                if !user.isEmailVerified {
                                    Divider().padding(.leading, 52)

                                    accountActionRow(
                                        title: "Verify Email",
                                        subtitle: "Send verification link",
                                        systemImage: "envelope.badge"
                                    ) {
                                        Task {
                                            _ = await authManager.sendEmailVerification()
                                        }
                                    }
                                }
                            }
                        }
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        sectionHeader("Session")

                        VStack(spacing: 0) {
                            accountActionRow(
                                title: "Sign Out",
                                subtitle: nil,
                                systemImage: "rectangle.portrait.and.arrow.right",
                                tint: .red,
                                showsChevron: false
                            ) {
                                profileSync.stopSync()
                                _ = authManager.signOut()
                            }

                            Divider().padding(.leading, 52)

                            accountActionRow(
                                title: "Delete Account",
                                subtitle: "Permanently remove account and cloud data",
                                systemImage: "trash",
                                tint: .red
                            ) {
                                authManager.clearMessages()
                                isShowingDeleteAccount = true
                            }
                        }
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    }
                }
                .padding()
                .sheet(isPresented: $isShowingEditProfile) {
                    EditDisplayNameSheet(currentName: user.displayName)
                }
                .sheet(isPresented: $isShowingChangePassword) {
                    ChangePasswordSheet()
                }
                .sheet(isPresented: $isShowingDeleteAccount) {
                    DeleteAccountSheet(user: user)
                }
                .onChange(of: selectedPhotoItem) { _, newItem in
                    guard let newItem else { return }
                    selectedPhotoItem = nil
                    let syncService = profileSync
                    let auth = authManager
                    auth.clearMessages()
                    isProcessingPhoto = true
                    Task { @MainActor in
                        defer { isProcessingPhoto = false }
                        let result = await syncService.importAndSaveAvatar(from: newItem, for: user)
                        switch result {
                        case .success(let syncedRemotely):
                            HapticFeedback.playNotification(type: .success)
                            if syncedRemotely {
                                auth.statusMessage = "Profile photo updated."
                            }
                        case .failure(let importError):
                            auth.errorMessage = importError.localizedDescription
                        }
                    }
                }
            } else {
                guestAccountContent
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Account")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .task {
            if authManager.currentUser?.isEmailVerified == false {
                await authManager.reloadCurrentUser()
            }
        }
    }

    private var guestAccountContent: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(spacing: 16) {
                ProfileAvatarView(size: 82)
                    .overlay(
                        Circle()
                            .strokeBorder(Color.accentColor.opacity(0.32), lineWidth: 2)
                    )

                VStack(spacing: 6) {
                    Text("Guest Rider")
                        .font(.title2.bold())
                    Text("Your stations, saved routes, and Ride Stats are stored locally on this iPhone.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 8)
                }

                if ProAccessRules.isPaywallEnabled {
                    Button {
                        HapticFeedback.playImpact(style: .light)
                        subscriptionManager.presentPaywall(trigger: .accountBadge)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: subscriptionManager.isPro ? "checkmark.seal.fill" : "umbrella.fill")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.tint)
                            Text(subscriptionManager.isPro ? subscriptionManager.activePlanDisplayName : "Umbrella (Free) · Upgrade to Pro")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .liquidGlassCapsule(tint: subscriptionManager.isPro ? .accentColor.opacity(0.20) : nil, interactive: true)
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    HapticFeedback.playImpact(style: .light)
                    authManager.presentSignInSheet()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "icloud.and.arrow.up.fill")
                            .font(.subheadline.weight(.semibold))
                        Text("Sign In or Create Account")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .liquidGlassCapsule(tint: .accentColor, interactive: true)
                }
                .buttonStyle(.plain)

                Text("Sync across devices with Apple, Google, or Email. Your current stations and routes carry over automatically.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 6)
            }
            .padding(22)
            .frame(maxWidth: .infinity)
            .background(
                LinearGradient(
                    colors: [
                        Color(.secondarySystemBackground),
                        Color.accentColor.opacity(0.16),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: RoundedRectangle(cornerRadius: 28, style: .continuous)
            )

            rideStatsSection

            VStack(alignment: .leading, spacing: 10) {
                sectionHeader("Session")

                VStack(spacing: 0) {
                    accountActionRow(
                        title: "Return to Sign-In Screen",
                        subtitle: "Keep your on-device stations & routes",
                        systemImage: "person.badge.key.fill"
                    ) {
                        authManager.exitGuestSession(clearGuestData: false)
                    }

                    Divider().padding(.leading, 52)

                    accountActionRow(
                        title: "Clear Guest Data",
                        subtitle: "Reset on-device guest stations, routes & Ride Stats",
                        systemImage: "trash",
                        tint: .red,
                        showsChevron: false
                    ) {
                        isShowingClearGuestDataConfirm = true
                    }
                }
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
        }
        .padding()
        .confirmationDialog(
            "Clear Guest Data?",
            isPresented: $isShowingClearGuestDataConfirm,
            titleVisibility: .visible
        ) {
            Button("Clear Guest Data & Exit", role: .destructive) {
                authManager.exitGuestSession(clearGuestData: true)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the stations, saved routes, preferences, and Ride Stats saved under Guest Mode on this iPhone.")
        }
    }

    private func profileHeroCard(user: AuthUser) -> some View {
        let isAvatarBusy = isProcessingPhoto ? true : profileSync.isUpdatingAvatar
        return VStack(spacing: 18) {
            VStack(spacing: 12) {
                PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                    ZStack(alignment: .bottomTrailing) {
                        ProfileAvatarView(size: 88)
                            .overlay {
                                if isAvatarBusy {
                                    Circle()
                                        .fill(.ultraThinMaterial)
                                    ProgressView()
                                }
                            }

                        ZStack {
                            Circle()
                                .fill(Color.accentColor)
                                .frame(width: 28, height: 28)
                            Image(systemName: "camera.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                        .overlay(
                            Circle()
                                .strokeBorder(Color(.secondarySystemBackground), lineWidth: 2)
                        )
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Change profile photo")

                if !profileSync.currentAvatarBase64.isEmpty {
                    Button {
                        HapticFeedback.playImpact(style: .light)
                        authManager.clearMessages()
                        Task {
                            _ = await profileSync.removeAvatar(for: user)
                        }
                    } label: {
                        Text("Remove Photo")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .liquidGlassCapsule(interactive: true)
                    }
                    .buttonStyle(.plain)
                }

                VStack(spacing: 4) {
                    Text(user.displayName.isEmpty ? "Soundly Rider" : user.displayName)
                        .font(.title2.bold())
                    if !user.email.isEmpty {
                        Text(user.email)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                if ProAccessRules.isPaywallEnabled {
                    Button {
                        HapticFeedback.playImpact(style: .light)
                        subscriptionManager.presentPaywall(trigger: .accountBadge)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: subscriptionManager.isPro ? "checkmark.seal.fill" : "umbrella.fill")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.tint)
                            Text(subscriptionManager.isPro ? subscriptionManager.activePlanDisplayName : "Umbrella (Free) · Upgrade to Pro")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .liquidGlassCapsule(tint: subscriptionManager.isPro ? .accentColor.opacity(0.20) : nil, interactive: true)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity)
        .background(
            LinearGradient(
                colors: [
                    Color(.secondarySystemBackground),
                    Color.accentColor.opacity(0.16),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 28, style: .continuous)
        )
    }

    private var rideStatsSubtitle: String {
        if statsStore.totalTrips > 0 {
            let unit = RideDistanceUnit.from(rawValue: distanceUnitRaw)
            let formattedDistance = RideDistanceFormatter.formattedWithUnit(
                meters: statsStore.totalDistanceMeters,
                unit: unit
            )
            let tripsWord = statsStore.totalTrips == 1 ? "trip" : "trips"
            let stationsWord = statsStore.uniqueVisitedStationsCount == 1 ? "station" : "stations"
            return "\(statsStore.totalTrips) \(tripsWord) · \(formattedDistance) · \(statsStore.uniqueVisitedStationsCount) \(stationsWord)"
        }
        return RideLocationTracker.shared.trackingModeSummaryText
    }

    private var rideStatsSection: some View {
        let isEnabled = statsStore.isTrackingEnabled
        let badgeLabel = isEnabled ? "Tracking On" : "Off"
        let badgeTint: Color = isEnabled ? .green : .secondary

        return VStack(alignment: .leading, spacing: 10) {
            sectionHeader("Ridership")

            NavigationLink {
                RideStatsView()
            } label: {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.purple.opacity(0.14))
                            .frame(width: 32, height: 32)
                        Image(systemName: "chart.bar.xaxis")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.purple)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Stats")
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                        Text(rideStatsSubtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    Text(badgeLabel)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(badgeTint)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(badgeTint.opacity(0.14), in: Capsule())

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
    }

    private func accountActionRow(
        title: String,
        subtitle: String?,
        systemImage: String,
        tint: Color = .accentColor,
        showsChevron: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(tint.opacity(0.14))
                        .frame(width: 32, height: 32)
                    Image(systemName: systemImage)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(tint)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(tint == .red ? .red : .primary)
                    if let subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                if showsChevron {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func feedbackBanner(message: String, systemImage: String, tint: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

private struct EditDisplayNameSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AuthManager.self) private var authManager
    @Environment(UserProfileSyncService.self) private var profileSync

    @State private var displayName: String

    init(currentName: String) {
        _displayName = State(initialValue: currentName)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Display Name") {
                    TextField("Your name", text: $displayName)
                        .textContentType(.name)
                }

                if let errorMessage = authManager.errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Edit Profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            let updated = await authManager.updateDisplayName(displayName)
                            if updated, let user = authManager.currentUser {
                                await profileSync.pushCurrentPreferences(for: user, force: true)
                                dismiss()
                            }
                        }
                    }
                    .disabled(authManager.isSubmitting)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

private struct ChangePasswordSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AuthManager.self) private var authManager

    @State private var currentPassword = ""
    @State private var newPassword = ""
    @State private var confirmPassword = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Current Password") {
                    SecureField("Current password", text: $currentPassword)
                        .textContentType(.password)
                }

                Section {
                    SecureField("New password (8+ characters)", text: $newPassword)
                        .textContentType(.newPassword)
                    SecureField("Confirm new password", text: $confirmPassword)
                        .textContentType(.newPassword)
                } header: {
                    Text("New Password")
                }

                if let errorMessage = authManager.errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Change Password")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        authManager.clearMessages()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Update") {
                        Task {
                            let updated = await authManager.updatePassword(
                                currentPassword: currentPassword,
                                newPassword: newPassword,
                                confirmPassword: confirmPassword
                            )
                            if updated {
                                dismiss()
                            }
                        }
                    }
                    .disabled(authManager.isSubmitting)
                }
            }
        }
        .presentationDetents([.medium])
    }
}

private struct DeleteAccountSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AuthManager.self) private var authManager
    @Environment(UserProfileSyncService.self) private var profileSync

    let user: AuthUser
    @State private var currentPassword = ""

    private var canSubmitDeletion: Bool {
        if user.usesPasswordAuth {
            return !currentPassword.isEmpty && !authManager.isSubmitting
        }
        return !authManager.isSubmitting
    }

    private var confirmationButtonTitle: String {
        if user.usesPasswordAuth {
            return "Permanently Delete Account"
        }
        if user.usesAppleAuth {
            return "Confirm with Apple & Delete Account"
        }
        if user.usesGoogleAuth {
            return "Confirm with Google & Delete Account"
        }
        return "Permanently Delete Account"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Deleting your account permanently removes your Soundly login, deletes your synced station, routes, and profile photo from Google Cloud, and clears this account's on-device Ride Stats.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                if user.usesPasswordAuth {
                    Section("Confirm Password") {
                        SecureField("Enter your password to confirm", text: $currentPassword)
                            .textContentType(.password)
                    }
                } else {
                    Section("Security Confirmation") {
                        Text("You'll be asked to confirm with \(user.providerSummary) before your account is permanently deleted.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                if let errorMessage = authManager.errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                    }
                }

                Section {
                    Button(role: .destructive) {
                        Task {
                            let deletedUID = user.uid
                            let deleted = await authManager.deleteAccount(currentPassword: currentPassword) {
                                try await profileSync.deleteUserDocument(uid: deletedUID)
                            }
                            if deleted {
                                RideLocationTracker.shared.stopMonitoringAndDeactivate()
                                RideStatsStore.shared.purgeStats(forUID: deletedUID)
                                dismiss()
                            }
                        }
                    } label: {
                        HStack {
                            Spacer()
                            if authManager.isSubmitting {
                                ProgressView()
                            } else {
                                Text(confirmationButtonTitle)
                                    .fontWeight(.semibold)
                            }
                            Spacer()
                        }
                    }
                    .disabled(!canSubmitDeletion)
                }
            }
            .navigationTitle("Delete Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        authManager.clearMessages()
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

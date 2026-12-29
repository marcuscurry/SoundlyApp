import StoreKit
import SwiftUI

struct ProFeatureBadge: View {
    var title: String = "PRO"

    var body: some View {
        Text(title)
            .font(.system(size: 10, weight: .heavy, design: .rounded))
            .tracking(0.5)
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                LinearGradient(
                    colors: [
                        Color.accentColor,
                        Color(red: 0.14, green: 0.62, blue: 0.42),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: Capsule()
            )
            .accessibilityLabel("Soundly Pro feature")
    }
}

#if DEBUG
struct DebugTierQuickTogglePill: View {
    @Environment(SubscriptionManager.self) private var subscriptionManager

    var body: some View {
        Button {
            subscriptionManager.toggleDebugProTier()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "hammer.fill")
                    .font(.system(size: 9, weight: .bold))
                Text(subscriptionManager.isPro ? "DBG: PRO" : "DBG: FREE")
                    .font(.system(size: 11, weight: .heavy, design: .rounded))
            }
            .foregroundStyle(subscriptionManager.isPro ? Color.green : Color.orange)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .liquidGlassCapsule(
                tint: (subscriptionManager.isPro ? Color.green : Color.orange).opacity(0.22),
                interactive: true
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Debug toggle Soundly Pro tier. Currently \(subscriptionManager.isPro ? "Pro" : "Free")")
    }
}
#endif

struct SoundlyProPaywallView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @Environment(AuthManager.self) private var authManager

    let trigger: PaywallEntryTrigger

    @State private var selectedProductID: SoundlyProProductID = .annual
    @State private var isShowingManageSubscriptions = false

    private struct FeatureRowItem: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let systemImage: String
        let tint: Color
    }

    private let proFeatures: [FeatureRowItem] = [
        FeatureRowItem(
            id: "widgets",
            title: "Home Screen Meridian Widgets",
            subtitle: "Small, Medium & interactive 3-station widgets with custom train styles.",
            systemImage: "square.grid.2x2.fill",
            tint: .blue
        ),
        FeatureRowItem(
            id: "routes",
            title: "Up to 10 Routes & Custom Icons",
            subtitle: "Save up to 10 door-to-door Link trips with preset badges and emojis.",
            systemImage: "point.topleft.down.curvedto.point.bottomright.up",
            tint: .green
        ),
        FeatureRowItem(
            id: "turbo",
            title: "5s Turbo Refresh",
            subtitle: "Automatic high-frequency arrival updates while viewing trains.",
            systemImage: "bolt.fill",
            tint: .orange
        ),
        FeatureRowItem(
            id: "stats",
            title: "Station Leaderboard & Trip Log",
            subtitle: "Per-station visits, boards, deboards, and chronological on-device ride history.",
            systemImage: "chart.bar.xaxis",
            tint: .purple
        ),
    ]

    var body: some View {
        @Bindable var bindableSub = subscriptionManager

        NavigationStack {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 20) {
                    heroHeaderCard

                    if subscriptionManager.isInBillingRetry || subscriptionManager.gracePeriodExpirationDate != nil {
                        billingWarningCard
                    }

                    featureListCard

                    if subscriptionManager.isPublicBetaProGrantActive {
                        publicBetaUnlockedCard
                    } else if subscriptionManager.storeKitPlan == .lifetime {
                        lifetimeOwnedCard
                        inlineFeedbackBannerIfPresent
                    } else {
                        planSelectorSection
                        inlineFeedbackBannerIfPresent
                        primaryPurchaseSection
                    }

                    if !subscriptionManager.isPublicBetaProGrantActive {
                        secondaryActionsSection
                        legalDisclosureFooter
                    }
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Soundly Pro")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                #if DEBUG
                ToolbarItem(placement: .topBarLeading) {
                    DebugTierQuickTogglePill()
                }
                #endif
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .manageSubscriptionsSheet(isPresented: $isShowingManageSubscriptions)
            .alert(
                "Turn Off Recurring Billing?",
                isPresented: $bindableSub.shouldPromptCancelRecurringAfterLifetime
            ) {
                Button("Manage Subscriptions") {
                    isShowingManageSubscriptions = true
                }
                Button("Later", role: .cancel) {}
            } message: {
                Text("Soundly Pro: Emerald gives you Soundly Pro forever. Since Apple doesn't automatically cancel active Explorer or Commuter plans when buying a lifetime unlock, tap Manage Subscriptions to turn off auto-renew.")
            }
            .task {
                await subscriptionManager.loadProductsIfNeeded()
                await subscriptionManager.refreshEntitlements()
            }
        }
    }

    private var heroHeaderCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(Color.accentColor.opacity(0.18))
                        .frame(width: 48, height: 48)
                    Image(systemName: trigger.systemImage)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.tint)
                }

                ProFeatureBadge(title: subscriptionManager.isPro ? subscriptionManager.activePlanShortBadgeTitle : "SOUNDLY PRO")

                Spacer()
            }

            Text(trigger.heroTitle)
                .font(.title2.bold())
                .foregroundStyle(.primary)

            Text(trigger.heroSubtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ProPassMeridianWidgetVisual(isCompact: true)
                .padding(.top, 2)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(
                colors: [
                    Color(.secondarySystemBackground),
                    Color.accentColor.opacity(0.18),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 28, style: .continuous)
        )
    }

    private var billingWarningCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "creditcard.trianglebadge.exclamationmark")
                    .foregroundStyle(.orange)
                Text("Apple ID Payment Issue")
                    .font(.subheadline.bold())
            }

            if let graceEnd = subscriptionManager.gracePeriodExpirationDate {
                Text("Your Soundly Pro access remains active while Apple retries your card. Update your payment method before \(graceEnd.formatted(date: .abbreviated, time: .omitted)) to avoid interruption.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Apple couldn't renew your Soundly Pro subscription. Update your payment method in App Store Settings to restore automatic renewal.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Button {
                isShowingManageSubscriptions = true
            } label: {
                Text("Manage Billing in App Store")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .liquidGlassCapsule(tint: .orange.opacity(0.28), interactive: true)
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var featureListCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Everything in Soundly Pro")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

            VStack(spacing: 14) {
                ForEach(proFeatures) { item in
                    HStack(alignment: .top, spacing: 14) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(item.tint.opacity(0.15))
                                .frame(width: 34, height: 34)
                            Image(systemName: item.systemImage)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(item.tint)
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text(item.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(18)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
    }

    private var planSelectorSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Choose Your Plan")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

            ForEach(SoundlyProProductID.allCases) { productID in
                planOptionCard(for: productID)
            }

            if selectedProductID == .lifetime && subscriptionManager.hasActiveAutoRenewingSubscription {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(.orange)
                    Text("You currently have an active recurring subscription. After purchasing Emerald, tap Manage Subscriptions to turn off auto-renew so Apple doesn't bill you again.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
    }

    private func planOptionCard(for productID: SoundlyProProductID) -> some View {
        let isSelected = selectedProductID == productID
        let storeProduct = subscriptionManager.product(for: productID)
        let priceText = storeProduct?.displayPrice ?? productID.fallbackPriceText
        let isCurrentPlan = subscriptionManager.storeKitPlan == productID.planKind

        return Button {
            HapticFeedback.playImpact(style: .light)
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                selectedProductID = productID
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)

                    Text(productID.displayTitle)
                        .font(.headline)
                        .foregroundStyle(.primary)

                    if isCurrentPlan {
                        ProFeatureBadge(title: "CURRENT")
                    } else if let badge = productID.badgeText {
                        Text(badge)
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                            .foregroundStyle(productID == .annual ? .white : .accentColor)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                productID == .annual ? Color.accentColor : Color.accentColor.opacity(0.15),
                                in: Capsule()
                            )
                    }

                    Spacer()

                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        Text(priceText)
                            .font(.title3.bold())
                            .foregroundStyle(.primary)
                        Text(productID.periodSuffix)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(alignment: .center, spacing: 6) {
                    Text(
                        subscriptionManager.eligibleFreeTrialDuration(for: productID).map {
                            "\(ProAccessRules.proseTrialPhrase(value: $0.value, unit: $0.unit)) free · \(productID.subtitleText)"
                        } ?? productID.subtitleText
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .padding(.leading, 30)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.12) : Color(.secondarySystemBackground))
            )
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: isSelected ? 2 : 1)
            }
        }
        .buttonStyle(.plain)
    }

    private var primaryPurchaseSection: some View {
        let storeProduct = subscriptionManager.product(for: selectedProductID)
        let priceText = storeProduct?.displayPrice ?? selectedProductID.fallbackPriceText
        let isAlreadyOnSelected = subscriptionManager.storeKitPlan == selectedProductID.planKind
        let eligibleTrial = subscriptionManager.eligibleFreeTrialDuration(for: selectedProductID)
        let ctaTitle = ProAccessRules.primaryPurchaseButtonTitle(
            productID: selectedProductID,
            priceText: priceText,
            isCurrentPlan: isAlreadyOnSelected,
            eligibleTrialTitle: eligibleTrial.map { ProAccessRules.hyphenatedTrialTitle(value: $0.value, unit: $0.unit) }
        )
        let trialCaption = ProAccessRules.trialDisclosureText(
            productID: selectedProductID,
            priceText: priceText,
            isCurrentPlan: isAlreadyOnSelected,
            eligibleTrialProse: eligibleTrial.map { ProAccessRules.proseTrialPhrase(value: $0.value, unit: $0.unit) }
        )

        return VStack(spacing: 8) {
            Button {
                Task {
                    let outcome = await subscriptionManager.purchase(
                        productID: selectedProductID,
                        firebaseUID: authManager.currentUser?.uid
                    )
                    if case .purchased = outcome, !subscriptionManager.shouldPromptCancelRecurringAfterLifetime {
                        try? await Task.sleep(nanoseconds: 550_000_000)
                        dismiss()
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    if subscriptionManager.isPurchasing {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Text(ctaTitle)
                            .font(.headline.weight(.semibold))
                    }
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 52)
                .liquidGlassCapsule(tint: .accentColor, interactive: !isAlreadyOnSelected)
            }
            .buttonStyle(.plain)
            .disabled(subscriptionManager.isPurchasing || isAlreadyOnSelected)

            if let trialCaption {
                Text(trialCaption)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
    }

    @ViewBuilder
    private var inlineFeedbackBannerIfPresent: some View {
        if let statusMessage = subscriptionManager.statusMessage {
            feedbackBanner(
                message: statusMessage,
                systemImage: "checkmark.circle.fill",
                tint: .green
            )
        } else if let errorMessage = subscriptionManager.errorMessage {
            feedbackBanner(
                message: errorMessage,
                systemImage: "exclamationmark.triangle.fill",
                tint: .orange
            )
        }
    }

    private var publicBetaUnlockedCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.title3)
                    .foregroundStyle(.green)
                Text("Soundly Pro Unlocked for Public Beta")
                    .font(.headline)
            }

            Text("Thanks for testing Soundly! Every Pro feature—including Home Screen Meridian widgets, up to 10 custom-emoji saved routes, 5s Turbo Refresh, custom themes, and full Ride Stats—is unlocked free for all beta testers. No purchase or Apple ID sign-in is required.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var lifetimeOwnedCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.title3)
                    .foregroundStyle(.green)
                Text("Soundly Pro: Emerald Active")
                    .font(.headline)
            }

            Text("You permanently own Soundly Pro on this Apple Account—including all Home Screen Meridian widgets, up to 10 custom-emoji saved routes, 5s Turbo Refresh, Station Leaderboard, and future Pro commuter perks.")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            if subscriptionManager.hasActiveAutoRenewingSubscription {
                Button {
                    isShowingManageSubscriptions = true
                } label: {
                    Text("Cancel Old Recurring Subscription")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .liquidGlassCapsule(tint: .orange.opacity(0.22), interactive: true)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var secondaryActionsSection: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Button {
                    HapticFeedback.playImpact(style: .light)
                    if subscriptionManager.presentedPaywallTrigger != nil {
                        subscriptionManager.requestOfferCodeRedemption()
                    } else {
                        dismiss()
                        subscriptionManager.requestOfferCodeRedemption()
                    }
                } label: {
                    Label("Redeem Code", systemImage: "ticket.fill")
                        .font(.footnote.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .liquidGlassCapsule(interactive: true)
                }
                .buttonStyle(.plain)

                Button {
                    Task {
                        await subscriptionManager.restorePurchases()
                    }
                } label: {
                    Label("Restore Purchases", systemImage: "arrow.clockwise")
                        .font(.footnote.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .liquidGlassCapsule(interactive: true)
                }
                .buttonStyle(.plain)
                .disabled(subscriptionManager.isPurchasing)
            }

            if subscriptionManager.storeKitPlan.isAutoRenewingSubscription || subscriptionManager.hasActiveAutoRenewingSubscription {
                Button {
                    isShowingManageSubscriptions = true
                } label: {
                    Label("Manage Subscription", systemImage: "creditcard")
                        .font(.footnote.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .liquidGlassCapsule(interactive: true)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var legalDisclosureFooter: some View {
        VStack(alignment: .center, spacing: 8) {
            Text("Explorer (monthly) and Commuter (annual) plans automatically renew unless canceled at least 24 hours before the end of the current billing period. Manage or cancel anytime in App Store Account Settings. Emerald is a one-time lifetime purchase.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            HStack(spacing: 16) {
                Link("Terms of Use (EULA)", destination: ReleaseInfo.termsOfUseURL)
                    .font(.caption2.weight(.semibold))
                Link("Privacy Policy", destination: ReleaseInfo.privacyPolicyURL)
                    .font(.caption2.weight(.semibold))
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 4)
        .padding(.bottom, 8)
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


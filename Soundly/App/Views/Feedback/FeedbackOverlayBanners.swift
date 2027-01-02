import SwiftUI

/// Non-intrusive floating top banner displayed briefly on device shake or screenshot in TestFlight / Debug builds.
struct ShakeOrScreenshotFeedbackBanner: View {
    let entryPoint: FeedbackEntryPoint
    let onTapReport: () -> Void
    let onDismiss: () -> Void

    private var titleText: String {
        switch entryPoint {
        case .screenshotBanner:
            return "Screenshot captured · Spotted a bug?"
        default:
            return "Spotted something off?"
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(0.18))
                    .frame(width: 36, height: 36)
                Image(systemName: entryPoint == .screenshotBanner ? "camera.viewfinder" : "ladybug.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.tint)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(titleText)
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if let badge = AppDistributionEnvironment.current.displayBadge {
                        Text(badge)
                            .font(.system(size: 10, weight: .heavy))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.16), in: Capsule())
                    }
                }

                Text("Tap to send bug report with station diagnostics")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button {
                HapticFeedback.playImpact(style: .light)
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .background(Color.primary.opacity(0.07), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss bug report prompt")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .liquidGlassCard(cornerRadius: 22, tint: .accentColor)
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .onTapGesture {
            HapticFeedback.playImpact(style: .medium)
            onTapReport()
        }
    }
}

/// Floating Liquid Glass card shown once a watched/notified train arrives at its station,
/// letting the rider rate arrival-time accuracy in one tap (with optional detail note).
struct WatchedTrainArrivalAccuracyCard: View {
    let context: WatchedTrainFeedbackContext
    let submittedRating: ArrivalAccuracyRating?
    let isSubmitting: Bool
    let onSelectRating: (ArrivalAccuracyRating) -> Void
    let onAddNote: (ArrivalAccuracyRating) -> Void
    let onDismiss: () -> Void

    private var lineBadgeTint: Color {
        context.lineLabel.contains("2")
            ? Color(red: 0.0, green: 0.49, blue: 0.68)
            : Color(red: 0.18, green: 0.61, blue: 0.22)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let submittedRating {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.green)

                    VStack(alignment: .leading, spacing: 1) {
                        Text("Logged as \(submittedRating.displayTitle) — thank you!")
                            .font(.footnote.weight(.bold))
                            .foregroundStyle(.primary)
                        Text(context.displayStationName)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 6)

                    Button {
                        HapticFeedback.playImpact(style: .light)
                        onAddNote(submittedRating)
                    } label: {
                        Text("Add Note")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.accentColor.opacity(0.15), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        onDismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                }
            } else {
                HStack(alignment: .top, spacing: 10) {
                    Text(context.lineLabel)
                        .font(.caption2.weight(.heavy))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(lineBadgeTint, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Did your \(context.lineLabel) train arrive on time?")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)

                        Text(context.summaryLine)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    Button {
                        HapticFeedback.playImpact(style: .light)
                        onDismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 26, height: 26)
                            .background(Color.primary.opacity(0.07), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss arrival accuracy check")
                }

                HStack(spacing: 7) {
                    ForEach(ArrivalAccuracyRating.allCases) { rating in
                        Button {
                            guard !isSubmitting else { return }
                            HapticFeedback.playImpact(style: .light)
                            onSelectRating(rating)
                        } label: {
                            VStack(spacing: 4) {
                                Image(systemName: rating.systemImage)
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(tint(for: rating))
                                Text(rating.displayTitle)
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .padding(.horizontal, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 13, style: .continuous)
                                    .fill(tint(for: rating).opacity(0.12))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 13, style: .continuous)
                                    .strokeBorder(tint(for: rating).opacity(0.28), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(isSubmitting)
                    }
                }
            }
        }
        .padding(14)
        .liquidGlassCard(cornerRadius: 24, tint: lineBadgeTint)
    }

    private func tint(for rating: ArrivalAccuracyRating) -> Color {
        switch rating {
        case .onTime:
            return .green
        case .early:
            return .blue
        case .late:
            return .orange
        case .noShow:
            return .red
        }
    }
}

/// Compact confirmation pill shown briefly after sending feedback.
struct FeedbackConfirmationToast: View {
    let message: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.green)
            Text(message)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .liquidGlassCapsule(tint: .green, interactive: false)
    }
}

/// Style B bottom half-sheet displaying a personal developer reply to a rider's feedback.
struct DeveloperReplySheetView: View {
    let message: DeveloperReplyMessage
    let onDismiss: () -> Void
    let onFollowUp: () -> Void

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 8) {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 11, weight: .bold))
                        Text((message.badge ?? "UPDATE FROM SOUNDLY").uppercased())
                            .font(.system(size: 10.5, weight: .heavy, design: .rounded))
                            .tracking(0.4)
                    }
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.accentColor.opacity(0.16), in: Capsule())

                    Spacer(minLength: 8)

                    Text(message.senderLabel)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Text(message.title)
                    .font(.title3.bold())
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                if let quote = message.quotedFeedback {
                    HStack(alignment: .top, spacing: 10) {
                        Capsule()
                            .fill(Color.accentColor.opacity(0.8))
                            .frame(width: 3)

                        Text("“\(quote)”")
                            .font(.footnote)
                            .italic()
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }

                Text(message.body)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 10) {
                    Button {
                        HapticFeedback.playNotification(type: .success)
                        onDismiss()
                    } label: {
                        Text("Awesome, thanks!")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .liquidGlassCapsule(tint: .accentColor, interactive: true)
                    }
                    .buttonStyle(.plain)

                    Button {
                        HapticFeedback.playImpact(style: .light)
                        onFollowUp()
                    } label: {
                        Text("Follow Up")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 18)
                            .frame(height: 46)
                            .liquidGlassCapsule(interactive: true)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 20)
            .padding(.top, 22)
            .padding(.bottom, 18)
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(28)
    }
}

import SwiftUI
import UIKit

struct ProfileAvatarView: View {
    @Environment(AuthManager.self) private var authManager
    @Environment(UserProfileSyncService.self) private var profileSync

    let size: CGFloat

    var body: some View {
        ZStack {
            if let customImage = AvatarImageHelper.decodeImage(from: profileSync.currentAvatarBase64) {
                Image(uiImage: customImage)
                    .resizable()
                    .scaledToFill()
                    .id(profileSync.currentAvatarBase64.hashValue)
            } else if let remoteURL = authManager.currentUser?.photoURL {
                AsyncImage(url: remoteURL) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .scaledToFill()
                    default:
                        initialsFallback
                    }
                }
            } else {
                initialsFallback
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }

    private var initialsFallback: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color.accentColor.opacity(0.32),
                    Color.accentColor.opacity(0.14),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            if let user = authManager.currentUser {
                Text(user.initials)
                    .font(.system(size: size * 0.38, weight: .bold, design: .rounded))
                    .foregroundStyle(.tint)
            } else {
                Image(systemName: "person.fill")
                    .font(.system(size: size * 0.42, weight: .bold))
                    .foregroundStyle(.tint)
            }
        }
    }
}

enum HomeHeaderDestination: Hashable {
    case account
    case settings
    case customization
    case rideStats
    case alertsAndPermissions
    case commuteAlerts
}

struct ExpandingProfilePillMenu: View {
    @Binding var isExpanded: Bool
    let onSelect: (HomeHeaderDestination) -> Void
    @Namespace private var glassNamespace

    var body: some View {
        LiquidGlassGroup(spacing: 8) {
            HStack(spacing: 6) {
                if isExpanded {
                    HStack(spacing: 2) {
                        pillMenuButton(title: "Account", systemImage: "person.fill", destination: .account)

                        Rectangle()
                            .fill(Color.primary.opacity(0.14))
                            .frame(width: 1, height: 15)

                        pillMenuButton(title: "Settings", systemImage: "slider.horizontal.3", destination: .settings)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 40)
                    .liquidGlassCapsule(interactive: true)
                    .modifier(GlassIDModifier(id: "menuOptions", namespace: glassNamespace))
                    .transition(.scale(scale: 0.85, anchor: .trailing).combined(with: .opacity))
                }

                Button {
                    HapticFeedback.playImpact(style: .light)
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.78)) {
                        isExpanded.toggle()
                    }
                } label: {
                    ProfileAvatarView(size: 34)
                        .padding(3)
                        .liquidGlassCircle(interactive: true)
                }
                .buttonStyle(.plain)
                .modifier(GlassIDModifier(id: "avatarCircle", namespace: glassNamespace))
                .accessibilityLabel(isExpanded ? "Close profile menu" : "Open Account and Settings menu")
            }
        }
    }

    private func pillMenuButton(
        title: String,
        systemImage: String,
        destination: HomeHeaderDestination
    ) -> some View {
        Button {
            HapticFeedback.playImpact(style: .light)
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                isExpanded = false
            }
            onSelect(destination)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.caption.weight(.semibold))
                Text(title)
                    .font(.footnote.weight(.semibold))
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct GlassIDModifier: ViewModifier {
    let id: String
    let namespace: Namespace.ID

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffectID(id, in: namespace)
        } else {
            content
        }
    }
}

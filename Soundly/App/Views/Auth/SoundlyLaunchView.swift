import SwiftUI

/// Full-screen branded loading view: a Soundly green → blue gradient wordmark on black.
struct SoundlyLaunchView: View {
    static let line1Green = Color(red: 0.16, green: 0.66, blue: 0.22)
    static let line2Blue = Color(red: 0.0, green: 0.56, blue: 0.88)

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 22) {
                Text("SOUNDLY")
                    .font(.system(size: 42, weight: .heavy))
                    .tracking(8)
                    .foregroundStyle(
                        LinearGradient(
                            colors: [Self.line1Green, Self.line2Blue],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )

                Text("SEATTLE LINK, LIVE")
                    .font(.caption2.weight(.semibold))
                    .tracking(4)
                    .foregroundStyle(.white.opacity(0.45))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Soundly, loading")
    }
}

#Preview {
    SoundlyLaunchView()
}

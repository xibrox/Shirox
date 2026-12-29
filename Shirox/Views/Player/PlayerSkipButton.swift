import SwiftUI

struct PlayerSkipButton: View {
    let segmentType: SkipSegmentType
    let onSkip: () -> Void
    /// The show's colours, in the full-screen design.
    var tint: ArtworkTint?
    @AppStorage("playerLiquidGlass") private var playerLiquidGlass = true

    private var isPad: Bool {
        #if os(iOS)
        return UIDevice.current.userInterfaceIdiom == .pad
        #else
        return false
        #endif
    }

    var body: some View {
        if let tint {
            Button(action: onSkip) {
                HStack(spacing: 7) {
                    Text(segmentType.label)
                        .font(.system(size: 16, weight: .bold))
                    IconView("forward.end.fill")
                        .font(.system(size: 13, weight: .bold))
                }
                .foregroundStyle(tint.onAccent)
                .padding(.horizontal, 18)
                .frame(height: 44)
                .background(tint.accent, in: Capsule())
            }
            .buttonStyle(PressStyle(scale: 0.94))
        } else {
            glassButton
        }
    }

    private var glassButton: some View {
        Button(action: onSkip) {
            HStack(spacing: isPad ? 8 : 5) {
                IconView("forward.end.fill")
                    .font(.system(size: isPad ? 18 : 15, weight: .medium))
                Text(segmentType.label)
                    .font(isPad ? .body.weight(.semibold) : .subheadline.weight(.semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, isPad ? 20 : 14)
            .frame(height: isPad ? 48 : 36)
            .mediaGlassChrome(Capsule(), enabled: playerLiquidGlass, off: Color.white.opacity(0.2))
        }
        .buttonStyle(.plain)
    }
}

struct PlayerSkipButton_Previews: PreviewProvider {
    static var previews: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PlayerSkipButton(segmentType: .intro, onSkip: {})
        }
    }
}

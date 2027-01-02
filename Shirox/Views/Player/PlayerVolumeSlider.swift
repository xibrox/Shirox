import SwiftUI
#if os(iOS)
import MediaPlayer
#endif

#if !os(tvOS)
/// The volume beside the mute button. On a Mac it's the player's own; on an iPhone and iPad it's the
/// device's, the one the side buttons change, which only the system's slider can set.
struct PlayerVolumeSlider: View {
    @Binding var volume: Float
    @Binding var isMuted: Bool

    var body: some View {
        #if os(iOS)
        SystemVolumeSlider { if isMuted { isMuted = false } }
            .frame(width: 96, height: 32)
            .accessibilityLabel("player.volume")
        #else
        Slider(value: Binding(get: { isMuted ? 0 : volume },
                              set: { volume = $0; if isMuted { isMuted = false } }), in: 0...1)
            .controlSize(.mini)
            .tint(.white)
            .frame(width: 80)
            .help("player.volume")
            .accessibilityLabel("player.volume")
        #endif
    }
}

#if os(iOS)
private struct SystemVolumeSlider: UIViewRepresentable {
    /// Moved by hand: a muted player is heard again.
    let onMove: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onMove: onMove) }

    func makeUIView(context: Context) -> MPVolumeView {
        let view = CenteredVolumeView(frame: CGRect(x: 0, y: 0, width: 96, height: 32))
        view.tintColor = .white
        view.setVolumeThumbImage(Self.thumb, for: .normal)
        for case let slider as UISlider in view.subviews {
            slider.addTarget(context.coordinator, action: #selector(Coordinator.moved), for: .valueChanged)
        }
        return view
    }

    func updateUIView(_ view: MPVolumeView, context: Context) { context.coordinator.onMove = onMove }

    private static let thumb = UIGraphicsImageRenderer(size: CGSize(width: 14, height: 14)).image { context in
        UIColor.white.setFill()
        context.cgContext.fillEllipse(in: CGRect(x: 0, y: 0, width: 14, height: 14))
    }

    final class Coordinator: NSObject {
        var onMove: () -> Void
        init(onMove: @escaping () -> Void) { self.onMove = onMove }

        /// The side buttons move the slider too, without a finger on it.
        @objc func moved(_ slider: UISlider) { if slider.isTracking { onMove() } }
    }

    /// The system's slider sits at the top of its view; the buttons beside it are centred.
    private final class CenteredVolumeView: MPVolumeView {
        override func volumeSliderRect(forBounds bounds: CGRect) -> CGRect { bounds }
    }
}
#endif
#endif

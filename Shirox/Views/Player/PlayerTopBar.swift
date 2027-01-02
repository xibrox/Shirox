import SwiftUI
#if os(macOS)
import AVKit
#endif

struct PlayerTopBar: View {
    let title: String
    var onDismiss: () -> Void
    @Binding var isLocked: Bool
    /// The player's own mute, apart from the device's volume.
    @Binding var isMuted: Bool
    /// The volume slider's value, where there's room for one; nil hides it.
    var volume: Binding<Float>?
    var onPiP: (() -> Void)?
    /// Opens or closes the Video Details panel, by pressing the title; nil when there's none.
    var onInfo: (() -> Void)?
    var topPadding: CGFloat = 24
    var isLandscape: Bool = true
    var showDismiss: Bool = true
    /// The full-screen design: a back button and one row of buttons. The title is in the bottom bar.
    var isFullScreenDesign = false
    #if os(macOS)
    /// The native engine's player, which AirPlay can take to another screen. Nil on mpv.
    var airPlayPlayer: AVPlayer?
    /// Whether the window is the small floating one.
    var isPictureInPicture = false
    #endif
    @AppStorage("playerLiquidGlass") private var playerLiquidGlass = true
    /// The title is shown whole, over as many lines as it takes, after a tap on it.
    @State private var showsFullTitle = false
    @State private var collapseTitle: Task<Void, Never>?
    #if os(macOS)
    @ObservedObject private var cover = MacPlayerWindowManager.shared
    #endif

    /// A Mac's row is as tall as a window's title bar, level with the window's buttons in it.
    private static var compact: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    private var rowHeight: CGFloat { isPad ? 56 : Self.compact ? 32 : 44 }

    private var isPad: Bool {
        #if os(iOS)
        return UIDevice.current.userInterfaceIdiom == .pad
        #else
        return false
        #endif
    }

    var body: some View {
        #if os(tvOS)
        titledBar
        #else
        if isFullScreenDesign { fullScreenBar } else { titledBar }
        #endif
    }

    #if !os(tvOS)
    /// How far in from the player's own margins the full-screen design's rows sit.
    static var fullScreenInset: CGFloat {
        #if os(iOS)
        return UIDevice.current.userInterfaceIdiom == .phone ? 0 : 16
        #else
        return 28
        #endif
    }

    private static let barHeight: CGFloat = compact ? 32 : 44
    private static let barButtonWidth: CGFloat = compact ? 32 : 38
    private static let barIconSize: CGFloat = compact ? 14 : 17

    private var fullScreenBar: some View {
        HStack {
            #if os(macOS)
            // Room for the window's own buttons.
            if !cover.isFullScreen { Color.clear.frame(width: 60, height: 1) }
            #endif
            Button(action: onDismiss) {
                IconView("chevron.left")
                    .font(.system(size: Self.barIconSize + 1, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: Self.barHeight, height: Self.barHeight)
                    .mediaGlassChrome(Circle(), enabled: playerLiquidGlass, off: Color.white.opacity(0.25))
                    .contentShape(Circle())
            }
            .accessibilityLabel("profile.close")
            #if os(macOS)
            .help("player.close_esc")
            #endif
            Spacer()
            HStack(spacing: 4) {
                #if os(iOS)
                #if !targetEnvironment(macCatalyst)
                CastButton().frame(width: Self.barButtonWidth, height: Self.barHeight)
                #endif
                AirPlayButton().frame(width: Self.barButtonWidth, height: Self.barHeight)
                #else
                if let airPlayPlayer {
                    MacAirPlayButton(player: airPlayPlayer)
                        .frame(width: Self.barButtonWidth, height: Self.barHeight)
                        .help("AirPlay")
                }
                #endif
                if let onPiP {
                    barButton("pip.enter", action: onPiP)
                        .accessibilityLabel("app.picture_in_picture")
                        #if os(macOS)
                        .help("player.picture_in_picture_p")
                        #endif
                }
                muteButton(iconSize: Self.barIconSize, frameSize: Self.barButtonWidth, weight: .semibold)
                    .frame(height: Self.barHeight)
                    #if os(macOS)
                    .help(isMuted ? String(localized: "player.unmute_m") : String(localized: "player.mute_m"))
                    #endif
                volumeSlider
                #if os(iOS)
                barButton("lock.open.fill") {
                    withAnimation(.easeInOut(duration: 0.2)) { isLocked = true }
                }
                .accessibilityLabel("player.lock_controls")
                #endif
            }
            .padding(.horizontal, 8)
            .mediaGlassChrome(Capsule(), enabled: playerLiquidGlass, off: Color.white.opacity(0.2))
        }
        #if os(macOS)
        .padding(.horizontal, 20)
        #else
        .padding(.horizontal, Self.fullScreenInset)
        #endif
        .padding(.top, topPadding)
    }

    private func barButton(_ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            IconView(icon)
                .font(.system(size: Self.barIconSize, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: Self.barButtonWidth, height: Self.barHeight)
                .contentShape(Rectangle())
        }
    }
    #endif

    private var titledBar: some View {
        // The title takes the room between the dismiss button and the right capsule and is
        // centred in it. Centred on the screen instead, it had to clear the wider side on both
        // sides, and the landscape capsule (Cast, AirPlay, PiP, mute, lock) left it little.
        HStack(alignment: .top, spacing: isPad ? 16 : 10) {
            // Dismiss button (left). On a Mac it follows the window's own buttons, which
            // close the window rather than the player covering it.
            #if os(macOS)
            HStack(spacing: 0) {
                // Room for the window's buttons, which the small Picture in Picture window hides.
                if !cover.isFullScreen && !isPictureInPicture {
                    Color.clear.frame(width: 70)
                }
                if showDismiss {
                    Button(action: onDismiss) {
                        IconView("xmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 26, height: 26)
                            .mediaGlassChrome(Circle(), enabled: playerLiquidGlass, off: Color.white.opacity(0.25))
                            .shadow(color: .black.opacity(0.3), radius: 6)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("player.close_esc")
                }
            }
            .frame(height: rowHeight)
            #else
            if showDismiss {
                Button(action: onDismiss) {
                    IconView("xmark")
                        .font(.system(size: isPad ? 24 : 18, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: isPad ? 56 : 44, height: isPad ? 56 : 44)
                        .mediaGlassChrome(Circle(), enabled: playerLiquidGlass, off: Color.white.opacity(0.25))
                        .shadow(color: .black.opacity(0.3), radius: 6)
                }
                .buttonStyle(.plain)
            } else {
                Color.clear.frame(width: isPad ? 56 : 44, height: isPad ? 56 : 44)
            }
            #endif

            titleView

            // Right capsule group: AirPlay | PiP | Mute | Lock
            Group {
                if isLandscape {
                    HStack(spacing: isPad ? 14 : 8) { rightButtons }
                        .padding(.horizontal, isPad ? 12 : Self.compact ? 6 : 8)
                        .padding(.vertical, isPad ? 6 : Self.compact ? 3 : 4)
                } else {
                    VStack(spacing: isPad ? 14 : 8) { rightButtons }
                        .padding(.horizontal, isPad ? 6 : 4)
                        .padding(.vertical, isPad ? 12 : 8)
                }
            }
            .mediaGlassChrome(Capsule(), enabled: playerLiquidGlass, off: Color.white.opacity(0.2))
        }
        #if os(macOS)
        // Level with the window's buttons in a window, a little way down in full screen, and
        // clear of the small Picture in Picture window's edges, where they sat against the top.
        .padding(.horizontal, isPictureInPicture ? 10 : 20)
        .padding(.top, isPictureInPicture ? 10 : topPadding)
        #else
        .padding(.horizontal, isPad ? 30 : 20)
        .padding(.top, isPad ? topPadding + 10 : topPadding)
        #endif
        .padding(.bottom, 16)
        .onDisappear { collapseTitle?.cancel() }
    }

    /// One line, cut short with an ellipsis; a tap opens Video Details, which has the whole name.
    /// With no details to open (casting), it shows the whole name for a few seconds.
    private var titleView: some View {
        Button {
            if let onInfo { return onInfo() }
            withAnimation(.easeInOut(duration: 0.2)) { showsFullTitle.toggle() }
            collapseTitle?.cancel()
            guard showsFullTitle else { return }
            collapseTitle = Task {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard !Task.isCancelled else { return }
                withAnimation(.easeInOut(duration: 0.2)) { showsFullTitle = false }
            }
        } label: {
            Text(title)
                .font(isPad ? .title3.weight(.semibold) : .subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(showsFullTitle ? nil : 1)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: showsFullTitle)
                .shadow(color: .black.opacity(0.5), radius: 4)
                .frame(maxWidth: .infinity, minHeight: rowHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityHint(onInfo != nil ? String(localized: "player.video_details")
                           : showsFullTitle ? "" : String(localized: "player.shows_the_whole_title"))
        #if os(macOS)
        .help("player.video_details_i")
        #endif
    }

    @ViewBuilder
    private var rightButtons: some View {
        let iconSize: CGFloat = isPad ? 20 : Self.compact ? 13 : 15
        let frameSize: CGFloat = isPad ? 44 : Self.compact ? 26 : 32

        #if os(iOS)
        #if !targetEnvironment(macCatalyst)
        CastButton()
            .frame(width: frameSize, height: frameSize)
        #endif
        AirPlayButton()
            .frame(width: frameSize, height: frameSize)
        if onPiP != nil {
            Button { onPiP?() } label: {
                IconView("pip.enter")
                    .font(.system(size: iconSize, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: frameSize, height: frameSize)
            }
            .buttonStyle(.plain)
        }
        #endif
        #if os(macOS)
        if let airPlayPlayer {
            MacAirPlayButton(player: airPlayPlayer)
                .frame(width: frameSize, height: frameSize)
                .help("AirPlay")
        }
        Button { onPiP?() } label: {
            IconView(isPictureInPicture ? "pip.exit" : "pip.enter")
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: frameSize, height: frameSize)
        }
        .buttonStyle(.plain)
        .help(isPictureInPicture ? String(localized: "player.back_to_the_full_window") : String(localized: "player.picture_in_picture_p"))
        muteButton(iconSize: iconSize, frameSize: frameSize)
            .help(isMuted ? String(localized: "player.unmute_m") : String(localized: "player.mute_m"))
        volumeSlider
        #else
        muteButton(iconSize: iconSize, frameSize: frameSize)
        volumeSlider
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { isLocked.toggle() }
        } label: {
            IconView(isLocked ? "lock.fill" : "lock.open.fill")
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: frameSize, height: frameSize)
        }
        .buttonStyle(.plain)
        #endif
    }

    @ViewBuilder private var volumeSlider: some View {
        #if !os(tvOS)
        if isLandscape, let volume { PlayerVolumeSlider(volume: volume, isMuted: $isMuted).padding(.trailing, 6) }
        #endif
    }

    private func muteButton(iconSize: CGFloat, frameSize: CGFloat, weight: Font.Weight = .medium) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { isMuted.toggle() }
        } label: {
            IconView(isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: iconSize, weight: weight))
                .foregroundStyle(.white)
                .frame(width: frameSize, height: frameSize)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isMuted ? String(localized: "player.unmute") : String(localized: "player.mute"))
    }

    /// The Mac's own top-bar buttons: AirPlay for the native engine's player, and Picture in
    /// Picture. Nothing elsewhere.
    #if os(macOS)
    func macPlayerControls(airPlay: AVPlayer?, isPictureInPicture: Bool) -> PlayerTopBar {
        var bar = self
        bar.airPlayPlayer = airPlay
        bar.isPictureInPicture = isPictureInPicture
        return bar
    }
    #else
    func macPlayerControls(airPlay: Never?, isPictureInPicture: Bool) -> PlayerTopBar { self }
    #endif
}

#if os(macOS)
/// The system's AirPlay menu, sending the native engine's player to the chosen screen.
private struct MacAirPlayButton: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.isRoutePickerButtonBordered = false
        view.setRoutePickerButtonColor(.white, for: .normal)
        view.player = player
        return view
    }

    func updateNSView(_ view: AVRoutePickerView, context: Context) {
        view.player = player
    }
}
#endif

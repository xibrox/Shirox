import SwiftUI

/// What the full-screen design's bottom bar shows beyond the usual one: the play buttons, in the
/// show's colours, and its settings as words.
struct PlayerFullScreenControls {
    let tint: ArtworkTint
    let isPlaying: Bool
    let skipAmount: Int
    var onBackward: () -> Void
    var onPlayPause: () -> Void
    var onForward: () -> Void
    /// The play buttons are in the middle of the picture instead.
    var buttonsInMiddle = false
    /// The quality picked by hand; nil on Auto.
    var qualityLabel: String?
    /// Pressing the title opens Video Details; nil when there are none.
    var onTitle: (() -> Void)?
}

/// On a phone held upright, moves the picture up from the middle.
struct UprightLift: ViewModifier {
    let isOn: Bool

    func body(content: Content) -> some View {
        GeometryReader { geo in
            content.offset(y: isOn && geo.size.height > geo.size.width ? -geo.size.height * 0.1 : 0)
        }
    }
}

#if !os(tvOS)
/// The full-screen player controls: everything at the bottom, the picture left free.
extension PlayerBottomBar {
    func fullScreenBar(_ controls: PlayerFullScreenControls) -> some View {
        Group {
            if isPortrait { upright(controls) } else { sideways(controls) }
        }
        // The first is the skip button's and the subtitles' floor: they sit above the bar.
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: Skip85ButtonFramePreferenceKey.self, value: proxy.frame(in: .global))
            }
        )
        .padding(.horizontal, PlayerTopBar.fullScreenInset)
        .padding(.bottom, bottomPadding)
    }

    private func upright(_ controls: PlayerFullScreenControls) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            pressableTitle(controls, size: 40)
            slider(controls, timesBesideLine: false)
            HStack {
                jumpButton
                Spacer(minLength: 0)
                if !controls.buttonsInMiddle {
                    transport(controls, playSize: 76, iconSize: 30, spacing: 34)
                    Spacer(minLength: 0)
                }
                nextButton(showsText: false)
            }
            ScrollView(.horizontal, showsIndicators: false) { words(controls, spacing: 22) }
        }
        .padding(.horizontal, 8)
    }

    private func sideways(_ controls: PlayerFullScreenControls) -> some View {
        VStack(spacing: 4) {
            HStack(alignment: .bottom, spacing: 24) {
                pressableTitle(controls, size: 34)
                Spacer(minLength: 0)
                if !controls.buttonsInMiddle {
                    transport(controls, playSize: 64, iconSize: 27, spacing: 24)
                }
            }
            slider(controls, timesBesideLine: true)
            HStack(spacing: 24) {
                ScrollView(.horizontal, showsIndicators: false) { words(controls, spacing: 24) }
                jumpButton
                nextButton(showsText: true)
            }
        }
    }

    @ViewBuilder
    private func pressableTitle(_ controls: PlayerFullScreenControls, size: CGFloat) -> some View {
        if let onTitle = controls.onTitle {
            Button(action: onTitle) { title(size: size, tint: controls.tint).contentShape(Rectangle()) }
                .accessibilityHint("player.video_details")
                #if os(macOS)
                .help("player.video_details_i")
                #endif
        } else {
            title(size: size, tint: controls.tint)
        }
    }

    private func title(size: CGFloat, tint: ArtworkTint) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            if let episodeNumber {
                Text(tvdbEpisodeTitle.flatMap { $0.isEmpty ? nil : String(localized: "player.ep \(episodeNumber) \($0)") }
                    ?? String(localized: "common.episode \(episodeNumber)"))
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(tint.accent)
                    .lineLimit(1)
            }
            if let mediaTitle, !mediaTitle.isEmpty {
                Text(mediaTitle)
                    .font(.system(size: size, weight: .heavy))
                    .tracking(-size * 0.03)
                    .foregroundStyle(.white)
                    .lineLimit(isPortrait ? 2 : 1)
                    .minimumScaleFactor(0.6)
                    .multilineTextAlignment(.leading)
            }
        }
        .shadow(color: .black.opacity(0.35), radius: 8)
        .accessibilityElement(children: .combine)
    }

    private func slider(_ controls: PlayerFullScreenControls, timesBesideLine: Bool) -> some View {
        PlayerProgressSlider(
            currentTime: $currentTime,
            duration: duration,
            bufferProgress: bufferProgress,
            skipSegments: skipSegments,
            onSeek: onSeek,
            onDragStart: onSliderDragStart,
            onDragChange: onSliderDragChange,
            onDragEnd: onSliderDragEnd,
            accent: controls.tint.accent,
            timesBesideLine: timesBesideLine
        )
    }

    private func transport(_ controls: PlayerFullScreenControls, playSize: CGFloat, iconSize: CGFloat, spacing: CGFloat) -> some View {
        HStack(spacing: spacing - 8) {
            iconButton(PlayerCenterControls.backwardSymbol(Double(controls.skipAmount)), size: iconSize, action: controls.onBackward)
            Button(action: controls.onPlayPause) {
                IconView(controls.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: playSize * 0.4, weight: .bold))
                    .animation(nil, value: controls.isPlaying)
                    .foregroundStyle(controls.tint.onAccent)
                    .frame(width: playSize, height: playSize)
                    .background(controls.tint.accent, in: Circle())
            }
            .accessibilityLabel(controls.isPlaying ? String(localized: "downloads.pause") : String(localized: "shared.play"))
            iconButton(PlayerCenterControls.forwardSymbol(Double(controls.skipAmount)), size: iconSize, action: controls.onForward)
        }
    }

    private func iconButton(_ icon: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            IconView(icon)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: size + 16, height: size + 22)
                .contentShape(Rectangle())
        }
    }

    /// Past an opening or an ending in one go.
    private var jumpButton: some View {
        Button(action: onSkip85) {
            Text(verbatim: "+\(skipLongAmount)s")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.white)
                .fixedSize()
                .frame(minWidth: 44, minHeight: 44, alignment: isPortrait ? .leading : .center)
                .contentShape(Rectangle())
        }
    }

    @ViewBuilder
    private func nextButton(showsText: Bool) -> some View {
        if let onNextEpisodeTap {
            Button(action: onNextEpisodeTap) {
                HStack(spacing: 7) {
                    if showsText {
                        Text("home.next_episode").font(.system(size: 16, weight: .bold)).fixedSize()
                    }
                    IconView("forward.end.fill").font(.system(size: showsText ? 14 : 22, weight: .semibold))
                }
                .foregroundStyle(.white)
                .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("home.next_episode")
        } else if !showsText {
            // Keeps the play button in the middle.
            Color.clear.frame(width: 44, height: 44)
        }
    }

    private func words(_ controls: PlayerFullScreenControls, spacing: CGFloat) -> some View {
        let shown = shownButtons
        return HStack(spacing: spacing) {
            if shown.contains(.subtitles), let subtitleMenu {
                let title = String(localized: "settings.subtitles")
                word(PlayerMenuButton(menuTitle: title, label: Self.word(title), elements: subtitleMenu, onOpen: onMenuOpen))
            }
            if shown.contains(.audio), let audioMenuItems {
                let title = String(localized: "shared.audio")
                word(PlayerMenuButton(menuTitle: title, label: Self.word(title), items: audioMenuItems, onOpen: onMenuOpen))
            }
            if shown.contains(.quality), let qualityMenuItems {
                let title = String(localized: "player.quality")
                word(PlayerMenuButton(menuTitle: title, label: Self.word(controls.qualityLabel ?? title),
                                      items: qualityMenuItems, onOpen: onMenuOpen))
            }
            word(PlayerMenuButton(menuTitle: String(localized: "player.playback_speed"), label: Self.word(speedLabel),
                                  items: speedMenuItems, onOpen: onMenuOpen))
            if shown.contains(.source), let sourceMenuItems {
                let title = String(localized: "modules.source")
                word(PlayerMenuButton(menuTitle: title, label: Self.word(title), items: sourceMenuItems, onOpen: onMenuOpen))
            }
            Button(action: onFillTap) {
                Text(nextFit.title)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .fixedSize()
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
        }
    }

    private static func word(_ text: String) -> PlayerMenuLabel { .text(text, size: 16, weight: .bold) }

    private func word(_ button: PlayerMenuButton) -> some View {
        button.fixedSize().frame(minWidth: 28, minHeight: 44)
    }
}
#endif

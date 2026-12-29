import SwiftUI

struct Skip85ButtonFramePreferenceKey: PreferenceKey {
    nonisolated(unsafe) static var defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

struct PlayerBottomBar: View {
    @Binding var currentTime: Double
    let duration: Double
    var bufferProgress: Double = 0
    @Binding var playbackSpeed: Float
    var onSeek: (Double) -> Void
    var onSliderDragStart: (() -> Void)?
    var onSliderDragChange: ((Double) -> Void)?
    var onSliderDragEnd: (() -> Void)?
    var onFillTap: () -> Void = {}
    /// What the picture button changes to.
    var nextFit = PictureFit.fill
    var onSkip85: () -> Void
    var skipLongAmount: Int = 85
    /// Rows for the subtitles menu (native pull-down; its last row opens the full settings sheet).
    var subtitleMenu: (() -> [PlayerMenuElement])?
    var hasSubtitles: Bool = false
    var audioTrackCount: Int = 0
    /// Menu rows for the audio-track chooser (native pull-down, not a sheet). Rebuilt on open.
    var audioMenuItems: (() -> [PlayerMenuItem])?
    var streamCount: Int = 1
    /// Menu rows for the source/stream chooser.
    var sourceMenuItems: (() -> [PlayerMenuItem])?
    var qualityCount: Int = 0
    /// Menu rows for the HLS quality chooser.
    var qualityMenuItems: (() -> [PlayerMenuItem])?
    /// Called when any bottom-bar menu opens, so the player can pin the controls visible.
    var onMenuOpen: () -> Void = {}
    var bottomPadding: CGFloat = 24
    var onNextEpisodeTap: (() -> Void)?
    var hasActiveSkipSegment: Bool = false
    var skipSegments: SkipSegments?
    var episodeNumber: Int?
    var tvdbEpisodeTitle: String?
    var mediaTitle: String?
    /// Portrait on a phone: too narrow for the titles, the skip button and the button group
    /// on one row.
    var isPortrait: Bool = false
    /// How many of the right-hand buttons fit, most useful first; nil for all of them. The
    /// Mac's Picture in Picture window sets it by its size: in a small one the whole group ran
    /// into the middle buttons.
    var buttonLimit: Int?
    /// Off where the Picture in Picture window is too small for it beside the middle buttons.
    var showsSkipButton = true
    /// The full-screen design, which has the play buttons in this bar too.
    var fullScreen: PlayerFullScreenControls?
    @AppStorage("playerLiquidGlass") private var playerLiquidGlass = true

    private var isPad: Bool {
        #if os(iOS)
        return UIDevice.current.userInterfaceIdiom == .pad
        #else
        return false
        #endif
    }

    private var isPortraitPhone: Bool { isPortrait && !isPad }

    var body: some View {
        #if !os(tvOS)
        if let fullScreen { fullScreenBar(fullScreen) } else { classicBar }
        #else
        classicBar
        #endif
    }

    private var classicBar: some View {
        VStack(spacing: isPad ? 12 : 4) {
            // Episode info + action buttons row
            if isPortraitPhone {
                // A phone held upright can't fit the skip button beside the button group: the
                // Skip Intro/Outro button drawn over the 85s slot is wider than it and ran into
                // the stream and quality buttons, and the title was squeezed to a few letters.
                // Portrait has height to spare, so the group takes its own row.
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 6) {
                        titleBlock
                        skip85Button
                    }
                    HStack {
                        Spacer(minLength: 0)
                        rightButtonGroup
                    }
                }
                .padding(.horizontal, 20)
            } else {
                HStack(alignment: .bottom, spacing: isPad ? 16 : 8) {
                    VStack(alignment: .leading, spacing: isPad ? 10 : 6) {
                        titleBlock
                        if showsSkipButton { skip85Button }
                    }
                    // Without this the button group wins the width contest and the title collapses
                    // to a few characters even when most of the bar is empty.
                    .layoutPriority(1)

                    Spacer(minLength: 8)

                    if !shownButtons.isEmpty {
                        rightButtonGroup
                    }
                }
                .padding(.horizontal, isPad ? 30 : 20)
            }

            // Progress slider
            PlayerProgressSlider(
                currentTime: $currentTime,
                duration: duration,
                bufferProgress: bufferProgress,
                skipSegments: skipSegments,
                onSeek: onSeek,
                onDragStart: onSliderDragStart,
                onDragChange: onSliderDragChange,
                onDragEnd: onSliderDragEnd
            )
            .padding(.horizontal, isPad ? 30 : 20)
        }
        .padding(.bottom, isPad ? bottomPadding + 10 : bottomPadding)
    }

    // MARK: - Subviews

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let ep = episodeNumber {
                let epLine = tvdbEpisodeTitle.flatMap { $0.isEmpty ? nil : String(localized: "player.ep \(ep) \($0)") } ?? String(localized: "common.ep \(ep)").uppercased()
                Text(epLine)
                    .font(.system(size: isPad ? 16 : 14, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
            }
            if let title = mediaTitle, !title.isEmpty {
                Text(title)
                    .font(.system(size: isPad ? 24 : 20, weight: .heavy))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
        }
    }

    private var skip85Button: some View {
        Button(action: onSkip85) {
            HStack(spacing: isPad ? 8 : 5) {
                IconView("goforward")
                    .font(.system(size: isPad ? 18 : 15, weight: .medium))
                Text("\(skipLongAmount)s")
                    .font(isPad ? .body.weight(.semibold) : .subheadline.weight(.semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, isPad ? 20 : 14)
            .frame(height: isPad ? 48 : 36)
            .mediaGlassChrome(Capsule(), enabled: playerLiquidGlass, off: Color.white.opacity(0.2))
        }
        .buttonStyle(.plain)
        .opacity(hasActiveSkipSegment ? 0 : 1)
        .background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: Skip85ButtonFramePreferenceKey.self,
                    value: proxy.frame(in: .global)
                )
            }
        )
    }

    enum GroupButton: CaseIterable {
        // Most useful first: what a small window keeps.
        case nextEpisode, subtitles, speed, audio, source, quality, fill
    }

    var shownButtons: Set<GroupButton> {
        let available = GroupButton.allCases.filter { button in
            switch button {
            case .nextEpisode: return onNextEpisodeTap != nil
            case .subtitles: return hasSubtitles && subtitleMenu != nil
            case .speed, .fill: return true
            case .audio: return audioTrackCount > 1 && audioMenuItems != nil
            case .source: return streamCount > 1 && sourceMenuItems != nil
            case .quality: return qualityCount >= 1 && qualityMenuItems != nil
            }
        }
        return Set(available.prefix(max(0, buttonLimit ?? available.count)))
    }

    @ViewBuilder private var rightButtonGroup: some View {
        let shown = shownButtons
        let buttonWidth: CGFloat = isPad ? 50 : 36
        let height: CGFloat = isPad ? 46 : 34
        let iconSize: CGFloat = isPad ? 20 : 15

        HStack(spacing: 0) {
            if shown.contains(.source), let sourceMenuItems {
                PlayerMenuButton(
                    menuTitle: String(localized: "modules.source"),
                    label: .symbol("list.bullet", size: iconSize, weight: .medium),
                    items: sourceMenuItems,
                    onOpen: onMenuOpen
                )
                .frame(width: buttonWidth, height: height)
                .contentShape(Rectangle())
            }
            if shown.contains(.quality), let qualityMenuItems {
                PlayerMenuButton(
                    menuTitle: String(localized: "player.quality"),
                    label: .symbol("4k.tv", size: iconSize, weight: .medium),
                    items: qualityMenuItems,
                    onOpen: onMenuOpen
                )
                .frame(width: buttonWidth, height: height)
                .contentShape(Rectangle())
            }
            if shown.contains(.audio), let audioMenuItems {
                PlayerMenuButton(
                    menuTitle: String(localized: "shared.audio"),
                    label: .symbol("waveform", size: iconSize, weight: .medium),
                    items: audioMenuItems,
                    onOpen: onMenuOpen
                )
                .frame(width: buttonWidth, height: height)
                .contentShape(Rectangle())
            }
            if shown.contains(.subtitles), let subtitleMenu {
                PlayerMenuButton(
                    menuTitle: String(localized: "settings.subtitles"),
                    label: .symbol("captions.bubble.fill", size: iconSize, weight: .medium),
                    elements: subtitleMenu,
                    onOpen: onMenuOpen
                )
                .frame(width: buttonWidth, height: height)
                .contentShape(Rectangle())
            }
            if shown.contains(.fill) {
                Button(action: onFillTap) {
                    IconView(nextFit.icon)
                        .font(.system(size: iconSize - 1, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: buttonWidth, height: height)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(nextFit.title)
                #if os(macOS)
                .help(nextFit.title)
                #endif
            }
            if shown.contains(.speed) {
                PlayerMenuButton(
                    menuTitle: String(localized: "player.playback_speed"),
                    label: .text(speedLabel, size: isPad ? 17 : 15, weight: .semibold),
                    items: speedMenuItems,
                    onOpen: onMenuOpen
                )
                .frame(height: height)
                .padding(.horizontal, isPad ? 14 : 10)
                .contentShape(Rectangle())
            }
            if shown.contains(.nextEpisode), let onNextEpisodeTap {
                Button(action: onNextEpisodeTap) {
                    IconView("forward.end.fill")
                        .font(.system(size: iconSize, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: buttonWidth, height: height)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, isPad ? 6 : 4)
        .padding(.vertical, 1)
        .mediaGlassChrome(Capsule(), enabled: playerLiquidGlass, off: Color.white.opacity(0.2))
    }

    // MARK: - Helpers

    private let speeds: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]

    /// Compact label for the speed button (e.g. "1×", "1.25×").
    var speedLabel: String {
        Self.speedText(playbackSpeed) + "×"
    }

    /// Full label for a speed menu row (e.g. "Normal (1×)", "1.25×").
    private func speedMenuLabel(_ speed: Float) -> String {
        speed == 1.0 ? String(localized: "player.normal_speed") : Self.speedText(speed) + "×"
    }

    /// "1", "0.75", "1.25": every digit the speed has. "%.2g" made 1.25 read "1.2".
    static func speedText(_ speed: Float) -> String {
        String(format: "%g", Double(speed))
    }

    /// Rows for the playback-speed menu (checkmark on the current rate).
    func speedMenuItems() -> [PlayerMenuItem] {
        speeds.map { speed in
            PlayerMenuItem(title: speedMenuLabel(speed), isOn: speed == playbackSpeed) { playbackSpeed = speed }
        }
    }
}

// MARK: - Preview
struct PlayerBottomBar_Previews: PreviewProvider {
    static var previews: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack {
                Spacer()
                PlayerBottomBar(
                    currentTime: .constant(135),
                    duration: 1_440,
                    playbackSpeed: .constant(1.0),
                    onSeek: { _ in },
                    onSkip85: {}
                )
            }
        }
        .previewDisplayName(String(localized: "settings.default"))

        ZStack {
            Color.black.ignoresSafeArea()
            VStack {
                Spacer()
                PlayerBottomBar(
                    currentTime: .constant(720),
                    duration: 1_440,
                    playbackSpeed: .constant(1.5),
                    onSeek: { _ in },
                    onSkip85: {},
                    subtitleMenu: { [] },
                    hasSubtitles: true
                )
            }
        }
        .previewDisplayName(String(localized: "player.with_subtitles_and_speed"))
    }
}

import SwiftUI

#if !os(tvOS)
/// A show's or manga's page over its artwork. In the full-screen design that covers most of the first
/// screen, fading into a ground of its own colour with the buttons and tabs on it; otherwise, on an iPad
/// and a Mac, it fills the window, as on Home.
struct FullScreenDetail<Actions: View, Content: View>: View {
    let title: String
    /// Short facts under the title: "82%", "Finished", "2026".
    var facts: [String] = []
    var synopsis = ""
    /// The image the title came with.
    let imageURL: String
    var tvdbID: (id: Int, provider: ProviderType)?
    /// The title where it's known: its logo and wide artwork stand in for `title` and `imageURL` on
    /// a wide page.
    var media: Media?
    /// A wide picture for a wide page.
    var wideImageURL: String?
    /// The scroll view's name, for the navigation title that fades in past this one.
    let space: String
    /// Opens the whole synopsis.
    var onMore: (() -> Void)?
    @ViewBuilder let actions: () -> Actions
    @ViewBuilder let content: () -> Content

    @State private var tint = ArtworkTint.neutral
    @State private var isScrolled = false
    @State private var leadingInset: CGFloat = 0
    @AppStorage(DetailLayoutSetting.fullScreenWideKey) private var fullScreenWide = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        if DetailLayoutSetting.usesFullScreen(enabled: true, wide: fullScreenWide, horizontalSizeClass: horizontalSizeClass) {
            fullScreenPage
        } else {
            widePage
        }
    }

    /// An iPad or a Mac.
    private var isWide: Bool { DetailLayoutSetting.usesCinematic(enabled: true, horizontalSizeClass: horizontalSizeClass) }

    // MARK: - Like Home

    private var widePage: some View {
        CinematicPage(leadingInset: leadingInset, heroFraction: 0.55) {
            WideArtwork(imageURL: imageURL, wideURL: wideImageURL, media: media)
        } hero: {
            wideHeading
        } rows: {
            VStack(alignment: .leading, spacing: 18) { content() }
        }
        .observeSafeAreaLeading($leadingInset)
    }

    private var wideHeading: some View {
        VStack(alignment: .leading, spacing: 16) {
            Group {
                if let media {
                    TVDBTitleLogoView(media: media, maxHeight: 150, maxWidth: 460, alignment: .leading,
                                      fallbackFont: .largeTitle.weight(.heavy))
                } else {
                    Text(title)
                        .font(.largeTitle.weight(.heavy))
                        .lineLimit(3)
                        .shadow(color: .black.opacity(0.4), radius: 4, y: 1)
                }
            }
            .frame(maxWidth: 460, alignment: .leading)
            // A logo takes no touches of its own; this gives the title's menu something to hold.
            .background(Color.black.opacity(0.001))
            .copyTitleContextMenu(title)
            .heroTitleAnchor(in: "heroScroll")
            if !facts.isEmpty {
                Text(facts.joined(separator: " · "))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.8))
            }
            actions()
                .frame(maxWidth: 460, alignment: .leading)
            if !synopsis.isEmpty {
                Text(SynopsisSection.preview(of: synopsis))
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(3)
                    .lineSpacing(2)
                    .frame(maxWidth: 560, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { onMore?() }
                    .copyDescriptionContextMenu(synopsis)
            }
        }
        .padding(.horizontal, CinematicMetrics.margin)
        // Clear of the toolbar when the window is short.
        .padding(.top, 100)
    }

    // MARK: - Full screen

    private var fullScreenPage: some View {
        GeometryReader { geo in
            let height = (geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom) * (isWide ? 0.7 : 0.64)
            // The artwork runs under a sidebar, the text beside it.
            let leading = geo.safeAreaInsets.leading
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    ZStack(alignment: .bottomLeading) {
                        // Upright, a poster fits the page better.
                        artwork(height: height, isLandscape: isWide && geo.size.width > geo.size.height)
                        heading
                            .frame(maxWidth: isWide ? 760 : .infinity, alignment: .leading)
                            .padding(.horizontal, FullScreenMetrics.margin)
                            .padding(.leading, leading)
                    }
                    VStack(alignment: .leading, spacing: 18) {
                        actions()
                            .frame(maxWidth: isWide ? 460 : .infinity, alignment: .leading)
                            .padding(.horizontal, FullScreenMetrics.margin)
                        content()
                    }
                    .padding(.leading, leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 18)
                    .padding(.bottom, geo.safeAreaInsets.bottom + 32)
                }
                .frame(width: geo.size.width + leading)
                .reportsScrolled(past: 40, to: $isScrolled)
            }
            .coordinateSpace(name: space)
            .hideScrollEdgeEffect()
            .ignoresSafeArea()
        }
        .clockBlur(isShown: isScrolled)
        .background(tint.shade.ignoresSafeArea())
        .preference(key: PageShadeKey.self, value: tint.shade)
        .environment(\.colorScheme, .dark)
        .environment(\.artworkTint, tint)
    }

    private func artwork(height: CGFloat, isLandscape: Bool) -> some View {
        GeometryReader { proxy in
            // Stretches by the whole pull, which moves the page down: any less leaves a gap above.
            let pull = max(proxy.frame(in: .named(space)).minY, 0)
            Group {
                if isLandscape {
                    WideArtwork(imageURL: imageURL, wideURL: wideImageURL, media: media, tint: $tint)
                } else {
                    FullScreenArtwork(imageURL: imageURL, tvdbID: tvdbID, tint: $tint)
                }
            }
                .frame(width: proxy.size.width, height: height + pull)
                .overlay {
                    LinearGradient(stops: [.init(color: tint.shade.opacity(0), location: 0.35),
                                           .init(color: tint.shade.opacity(0.7), location: 0.68),
                                           .init(color: tint.shade, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
                .overlay(alignment: .top) {
                    // Keeps the clock and the buttons readable on a pale poster.
                    LinearGradient(colors: [.black.opacity(0.5), .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 130)
                }
                .expandablePoster { CachedAsyncImage(urlString: imageURL, contentMode: .fit) }
                .offset(y: -pull)
        }
        .frame(height: height)
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: isWide ? 60 : 38, weight: .heavy))
                .tracking(isWide ? -1.9 : -1.1)
                .lineLimit(3)
                .minimumScaleFactor(0.6)
                .foregroundStyle(.white)
                .heroTitleAnchor(in: space)
                .copyTitleContextMenu(title)
            if !facts.isEmpty {
                HStack(spacing: 14) {
                    ForEach(facts, id: \.self) { Text($0) }
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint.accent)
                .lineLimit(1)
            }
            if !synopsis.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(SynopsisSection.preview(of: synopsis))
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                        .lineSpacing(2)
                        .lineLimit(isWide ? 3 : 2)
                        .copyDescriptionContextMenu(synopsis)
                    if let onMore {
                        Button(action: onMore) {
                            Text("detail.view_more")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(minHeight: 32)
                                .contentShape(Rectangle())
                        }
                        .pressable()
                    }
                }
            }
        }
    }
}

enum FullScreenMetrics {
    /// The page's side margin.
    static let margin: CGFloat = 24
    @MainActor static var episodeCardWidth: CGFloat {
        DetailLayoutSetting.isPhone ? 232 : CinematicMetrics.episodeCardWidth
    }
}

/// The page while it loads: what's known of the title, over blocks where the rest will be.
struct FullScreenDetailSkeleton: View {
    var title = ""
    var imageURL = ""

    var body: some View {
        FullScreenDetail(title: title, imageURL: imageURL, space: "fullScreenSkeleton") {
            Capsule().fill(.white.opacity(0.14)).frame(height: 50)
                .shimmer()
        } content: {
            HStack(spacing: 14) {
                ForEach(0..<3, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 14)
                        .fill(.white.opacity(0.1))
                        .frame(width: FullScreenMetrics.episodeCardWidth, height: FullScreenMetrics.episodeCardWidth * 9 / 16)
                }
            }
            .padding(.leading, FullScreenMetrics.margin)
            .frame(width: 0, alignment: .leading)
            .shimmer()
        }
        .allowsHitTesting(false)
        .accessibilityLabel("common.loading")
    }
}

/// A full-screen page's tabs, as words. The first one picked is `tabs[0]`.
struct FullScreenTabs<Trailing: View>: View {
    let tabs: [(id: Int, title: String)]
    @Binding var selection: Int
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 20) {
                    ForEach(tabs, id: \.id) { tab in
                        Button {
                            withAnimation(.easeInOut(duration: 0.22)) { selection = tab.id }
                        } label: {
                            Text(tab.title)
                                .font(.system(size: 17, weight: .bold))
                                .foregroundStyle(.white.opacity(selection == tab.id ? 1 : 0.55))
                                .frame(height: 44)
                                .contentShape(Rectangle())
                        }
                        .pressable()
                        .accessibilityAddTraits(selection == tab.id ? .isSelected : [])
                    }
                }
            }
            trailing()
        }
        .padding(.horizontal, FullScreenMetrics.margin)
    }
}

/// A bare button at the end of the tabs, such as the order of the episodes.
struct FullScreenOptionButton: View {
    let icon: String
    let label: String
    /// Drawn upside down: the arrow of the other order.
    var turned = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            IconView(icon)
                .font(.system(size: 17, weight: .bold))
                .rotationEffect(.degrees(turned ? 180 : 0))
                .animation(.spring(response: 0.35, dampingFraction: 0.7), value: turned)
                .foregroundStyle(.white)
                .frame(width: 36, height: 44)
                .contentShape(Rectangle())
        }
        .pressable()
        .accessibilityLabel(label)
    }
}

/// Genres as plain words that wrap, for the Details tab.
struct FullScreenGenres: View {
    let genres: [String]

    var body: some View {
        if !genres.isEmpty {
            Text(genres.joined(separator: ", "))
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
#endif

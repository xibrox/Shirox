import SwiftUI

#if !os(tvOS)
/// A profile, the notifications or one activity in the full-screen design: a picture
/// over the top of the screen fading into a ground of its own colour, a heading on it, and the rest
/// scrolling with them.
struct FullScreenSocialPage<Heading: View, Content: View>: View {
    /// Fades into the bar once the heading marked with `heroTitleAnchor(in: "socialScroll")` has
    /// scrolled under it.
    let title: String
    let imageURL: String?
    /// Drawn out of focus: a profile picture or a small poster is too small to fill a screen.
    let isBlurred: Bool
    /// How much of the screen the picture takes.
    var share: CGFloat = 0.42
    /// How wide what's under the heading gets on an iPad and a Mac: lines of text stay readable.
    var maxContentWidth: CGFloat = 860
    nonisolated let onRefresh: @Sendable () async -> Void
    @ViewBuilder let heading: () -> Heading
    /// What's under the heading, given an iPhone's width; nil on an iPad and a Mac.
    @ViewBuilder let content: (CGFloat?) -> Content

    #if os(iOS)
    @State private var tint = ArtworkTint.neutral
    @State private var isScrolled = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @State private var leadingInset: CGFloat = 0

    var body: some View {
        #if os(iOS)
        if horizontalSizeClass == .regular { widePage } else { phonePage }
        #else
        widePage
        #endif
    }

    /// Built like Home: the picture stays put behind the page.
    private var widePage: some View {
        CinematicPage(leadingInset: leadingInset, heroFraction: share, minHeroHeight: 260, maxDim: 1, onRefresh: onRefresh) {
            Color(white: 0.08).overlay {
                if let imageURL {
                    CachedAsyncImage(urlString: imageURL)
                        .blur(radius: isBlurred ? 40 : 0, opaque: true)
                }
            }
            .accessibilityHidden(true)
        } hero: {
            heading()
                .frame(maxWidth: maxContentWidth, alignment: .leading)
                .padding(.horizontal, FullScreenMetrics.margin)
                .padding(.top, 100)
        } rows: {
            content(nil)
                .frame(maxWidth: maxContentWidth, alignment: .leading)
        }
        #if !os(macOS) && !targetEnvironment(macCatalyst)
        .observeSafeAreaLeading($leadingInset)
        #endif
        .modifier(DarkBars(isActive: true))
        .scrollAwareNavTitle(title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    #if os(iOS)
    private var phonePage: some View {
        GeometryReader { geo in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    ZStack(alignment: .bottomLeading) {
                        artwork(size: CGSize(width: geo.size.width, height: (geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom) * share))
                        heading().padding(.horizontal, FullScreenMetrics.margin)
                    }
                    content(geo.size.width)
                        .padding(.top, 14)
                }
                .frame(width: geo.size.width)
                .padding(.bottom, geo.safeAreaInsets.bottom + 32)
                .reportsScrolled(past: 40, to: $isScrolled)
            }
            .coordinateSpace(name: "socialScroll")
            .hideScrollEdgeEffect()
            .gooeyRefreshable { await onRefresh() }
            .ignoresSafeArea()
        }
        .clockBlur(isShown: isScrolled)
        .background(tint.shade.ignoresSafeArea())
        .preference(key: PageShadeKey.self, value: tint.shade)
        .environment(\.colorScheme, .dark)
        .environment(\.artworkTint, tint)
        .toolbarBackgroundHidden()
        .modifier(DarkBars(isActive: true))
        .scrollAwareNavTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func artwork(size: CGSize) -> some View {
        FullScreenArtwork(imageURL: imageURL ?? "", tint: $tint)
            .blur(radius: isBlurred ? 30 : 0, opaque: true)
            .frame(width: size.width, height: size.height)
            .clipped()
            .overlay {
                LinearGradient(stops: [.init(color: .black.opacity(0.4), location: 0),
                                       .init(color: tint.shade.opacity(0), location: 0.35),
                                       .init(color: tint.shade.opacity(0.75), location: 0.72),
                                       .init(color: tint.shade, location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .fillsOverscroll(size: size, top: true)
            .accessibilityHidden(true)
    }
    #endif
}

/// The large name on such a page.
struct FullScreenSocialTitle: View {
    let text: String
    @Environment(\.cinematicRows) private var isWide

    var body: some View {
        Text(text)
            .font(.system(size: 38, weight: .heavy))
            .tracking(-1.1)
            .minimumScaleFactor(0.5)
            .foregroundStyle(.white)
            .accessibilityAddTraits(.isHeader)
            .heroTitleAnchor(in: isWide ? "heroScroll" : "socialScroll")
    }
}

/// Words that pick one part of a tab, such as whose activity: smaller than the tabs above them.
struct FullScreenSubTabs<ID: Hashable>: View {
    let options: [(id: ID, title: String)]
    let selection: ID
    let onSelect: (ID) -> Void

    var body: some View {
        HStack(spacing: 18) {
            ForEach(options, id: \.id) { option in
                Button { onSelect(option.id) } label: {
                    Text(option.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white.opacity(selection == option.id ? 1 : 0.55))
                        .frame(height: 44)
                        .contentShape(Rectangle())
                }
                .pressable()
                .accessibilityAddTraits(selection == option.id ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
    }
}
#endif

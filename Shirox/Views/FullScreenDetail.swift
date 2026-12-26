import SwiftUI

#if os(iOS)
/// A show's or manga's page on an iPhone, in the full-screen Home's look: the artwork over most of
/// the first screen, fading into a ground of its own colour with the buttons and tabs on it.
struct FullScreenDetail<Actions: View, Content: View>: View {
    let title: String
    /// Short facts under the title: "82%", "Finished", "2026".
    var facts: [String] = []
    var synopsis = ""
    /// The image the title came with.
    let imageURL: String
    var tvdbID: (id: Int, provider: ProviderType)?
    /// The scroll view's name, for the navigation title that fades in past this one.
    let space: String
    /// Opens the whole synopsis.
    var onMore: (() -> Void)?
    @ViewBuilder let actions: () -> Actions
    @ViewBuilder let content: () -> Content

    @State private var tint = ArtworkTint.neutral
    @State private var isScrolled = false

    var body: some View {
        GeometryReader { geo in
            let height = (geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom) * 0.64
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    ZStack(alignment: .bottomLeading) {
                        artwork(height: height)
                        heading
                            .padding(.horizontal, FullScreenMetrics.margin)
                    }
                    VStack(alignment: .leading, spacing: 18) {
                        actions()
                            .padding(.horizontal, FullScreenMetrics.margin)
                        content()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 18)
                    .padding(.bottom, geo.safeAreaInsets.bottom + 32)
                }
                .frame(width: geo.size.width)
                .reportsScrolled(past: 40, to: $isScrolled)
            }
            .coordinateSpace(name: space)
            .hideScrollEdgeEffect(.top)
            .ignoresSafeArea()
        }
        .clockBlur(isShown: isScrolled)
        .background(tint.shade.ignoresSafeArea())
        .preference(key: PageShadeKey.self, value: tint.shade)
        .environment(\.colorScheme, .dark)
        .environment(\.artworkTint, tint)
    }

    private func artwork(height: CGFloat) -> some View {
        GeometryReader { proxy in
            // Stretches by the whole pull, which moves the page down: any less leaves a gap above.
            let pull = max(proxy.frame(in: .named(space)).minY, 0)
            FullScreenArtwork(imageURL: imageURL, tvdbID: tvdbID, tint: $tint)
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
                .font(.system(size: 38, weight: .heavy))
                .tracking(-1.1)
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
                        .lineLimit(2)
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
    static let episodeCardWidth: CGFloat = 232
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

import SwiftUI

#if os(iOS)
/// Home on an iPhone: one title fills the screen, a swipe up or down brings the next, and the tabs
/// along the top switch between Continue Watching and the source's lists.
struct FullScreenHome: View {
    /// One tab.
    struct Section: Identifiable {
        let id: String
        let title: String
        let pages: [Page]
        /// The whole list as a grid. nil: these pages are all of it.
        var seeAll: AnyView?
    }

    enum Page: Identifiable {
        case media(Media)
        case watching(ContinueWatchingItem)
        case reading(MangaReadingItem)

        var id: String {
            switch self {
            case .media(let media): return media.uniqueId
            case .watching(let item): return item.id.uuidString
            case .reading(let item): return item.id
            }
        }
    }

    let sections: [Section]
    @Binding var watchingTarget: ContinueWatchingNavTarget?
    @Binding var readerContext: ReaderContext?
    @Binding var readingDetail: MangaReadingItem?
    let onRefresh: @Sendable () async -> Void

    /// The tab picked. nil until one is: the source's first list then, after Continue Watching.
    @State private var pickedID: String?
    @State private var pageIndex = 0
    /// The manga whose chapters are being fetched.
    @State private var loadingReading: String?

    private static let space = "fullScreenHome"

    private var current: Section? {
        sections.first { $0.id == pickedID } ?? sections.first { $0.seeAll != nil } ?? sections.first
    }

    var body: some View {
        GeometryReader { geo in
            let insets = geo.safeAreaInsets
            let size = CGSize(width: geo.size.width + insets.leading + insets.trailing,
                              height: geo.size.height + insets.top + insets.bottom)
            ZStack(alignment: .top) {
                Color.black
                if let current {
                    pages(of: current, size: size, bottomInset: insets.bottom)
                        // A list of its own per tab, so each opens on its first title.
                        .id(current.id)
                        .transition(.opacity)
                }
                topShade(height: insets.top + 90)
                tabs
                    .padding(.top, insets.top)
                if let current, current.pages.count > 1 {
                    PageMarks(count: current.pages.count, index: pageIndex)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                        .padding(.trailing, 8)
                }
            }
            .frame(width: size.width, height: size.height)
            .ignoresSafeArea()
        }
        .environment(\.colorScheme, .dark)
    }

    // MARK: Pages

    private func pages(of section: Section, size: CGSize, bottomInset: CGFloat) -> some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(spacing: 0) {
                ForEach(section.pages) { page in
                    link(for: page) { FullScreenHomePage(page: page, isLoading: page.id == loadingReading, bottomInset: bottomInset) }
                        .frame(width: size.width, height: size.height)
                        .clipped()
                }
            }
            .background {
                GeometryReader { geo in
                    Color.clear.preference(
                        key: PageIndexKey.self,
                        value: Self.pageIndex(offset: -geo.frame(in: .named(Self.space)).minY,
                                              pageHeight: size.height, count: section.pages.count))
                }
            }
        }
        .modifier(PagedScroll())
        .coordinateSpace(name: Self.space)
        .onPreferenceChange(PageIndexKey.self) { pageIndex = $0 }
        .hideScrollEdgeEffect()
        .gooeyRefreshable(action: onRefresh)
    }

    /// The page showing at a scroll `offset`: the one covering most of the screen.
    nonisolated static func pageIndex(offset: CGFloat, pageHeight: CGFloat, count: Int) -> Int {
        guard pageHeight > 0, count > 0 else { return 0 }
        return min(max(Int((offset / pageHeight).rounded()), 0), count - 1)
    }

    @ViewBuilder
    private func link<Label: View>(for page: Page, @ViewBuilder label: @escaping () -> Label) -> some View {
        switch page {
        case .media(let media):
            NavigationLink { MediaDestination(media: media) } label: { label() }
                .buttonStyle(FullScreenPageStyle())
        case .watching(let item):
            ContinueWatchingLink(item: item, navTarget: $watchingTarget, label: label)
                .buttonStyle(FullScreenPageStyle())
        case .reading(let item):
            ContinueReadingLink(item: item, readerContext: $readerContext, detailItem: $readingDetail,
                                loadingHref: $loadingReading, label: label)
                .buttonStyle(FullScreenPageStyle())
        }
    }

    // MARK: Top

    private func topShade(height: CGFloat) -> some View {
        LinearGradient(colors: [.black.opacity(0.7), .black.opacity(0.45), .black.opacity(0)], startPoint: .top, endPoint: .bottom)
            .frame(height: height)
            .allowsHitTesting(false)
    }

    private var tabs: some View {
        HStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 22) {
                        ForEach(sections) { section in
                            tab(section)
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .mask {
                    HStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 28)
                    }
                }
                .onChangeOf(current?.id) { id in
                    guard let id else { return }
                    withAnimation { proxy.scrollTo(id, anchor: .center) }
                }
            }
            if let seeAll = current?.seeAll {
                NavigationLink { seeAll } label: {
                    IconView("square.grid.3x2")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 52, height: 44)
                        .contentShape(Rectangle())
                }
                .pressable()
                .accessibilityLabel("home.see_all")
                .padding(.trailing, 4)
            }
        }
        .frame(height: 44)
        .shadow(color: .black.opacity(0.35), radius: 6)
    }

    private func tab(_ section: Section) -> some View {
        let isOn = section.id == current?.id
        return Button {
            pageIndex = 0
            withAnimation(.easeInOut(duration: 0.25)) { pickedID = section.id }
        } label: {
            Text(section.title)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(.white.opacity(isOn ? 1 : 0.72))
                .frame(height: 44)
                .contentShape(Rectangle())
        }
        .pressable()
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .id(section.id)
    }
}

// MARK: - One title

private struct FullScreenHomePage: View {
    let page: FullScreenHome.Page
    let isLoading: Bool
    let bottomInset: CGFloat

    @State private var tint = ArtworkTint.neutral

    var body: some View {
        ZStack(alignment: .bottom) {
            FullScreenArtwork(imageURL: ownImageURL, tvdbID: tvdbID, tint: $tint)
            LinearGradient(stops: [.init(color: tint.shade.opacity(0), location: 0.42),
                                   .init(color: tint.shade.opacity(0.75), location: 0.68),
                                   .init(color: tint.shade, location: 0.9)],
                           startPoint: .top, endPoint: .bottom)
            details
                .padding(.leading, 24)
                .padding(.trailing, 22)
                .padding(.bottom, bottomInset + 20)
        }
        .contentShape(Rectangle())
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.system(size: 44, weight: .heavy))
                .tracking(-1.4)
                .lineLimit(3)
                .minimumScaleFactor(0.55)
                .multilineTextAlignment(.leading)
                .foregroundStyle(.white)
                .padding(.trailing, 20)
            HStack(alignment: .bottom, spacing: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(text)
                        .font(.system(size: 16, weight: .medium))
                        .lineSpacing(2)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .foregroundStyle(.white.opacity(0.88))
                    if let progress {
                        Capsule().fill(.white.opacity(0.28))
                            .overlay(alignment: .leading) {
                                GeometryReader { geo in
                                    Capsule().fill(tint.accent).frame(width: max(geo.size.width * progress, 5))
                                }
                            }
                            .frame(height: 5)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                ZStack {
                    if isLoading {
                        ProgressView().tint(tint.shade)
                    } else {
                        IconView(isReading ? "book.fill" : "play.fill")
                            .font(.system(size: 24, weight: .bold))
                    }
                }
                .foregroundStyle(tint.shade)
                .frame(width: 64, height: 64)
                .background(tint.accent, in: Circle())
                .accessibilityHidden(true)
            }
        }
    }

    // MARK: What it shows

    private var isReading: Bool {
        if case .reading = page { return true }
        return false
    }

    private var title: String {
        switch page {
        case .media(let media): return media.title.displayTitle
        case .watching(let item): return item.mediaTitle
        case .reading(let item): return item.mangaTitle
        }
    }

    private var text: String {
        switch page {
        case .media(let media): return media.plainDescription ?? (media.genres ?? []).prefix(3).joined(separator: ", ")
        case .watching(let item): return String(localized: "common.episode \(item.episodeNumber)")
        case .reading(let item): return item.chapterName
        }
    }

    private var progress: Double? {
        switch page {
        case .media: return nil
        case .watching(let item):
            guard !item.streamUrl.isEmpty, item.totalSeconds > 0 else { return nil }
            return min(item.watchedSeconds / item.totalSeconds, 1)
        case .reading(let item):
            return MangaProgressManager.progressFraction(pageIndex: item.pageIndex, totalPages: item.totalPages)
        }
    }

    /// The image the title came with.
    private var ownImageURL: String {
        switch page {
        case .media(let media):
            let cover = media.coverImage.extraLarge ?? media.coverImage.large ?? ""
            // A Simkl show's poster is too small to fill a screen; its fanart does, cropped.
            return media.simklTitleKind == nil ? cover : media.bannerImage ?? cover
        case .watching(let item): return item.imageUrl
        case .reading(let item): return item.coverImage
        }
    }

    private var tvdbID: (id: Int, provider: ProviderType)? {
        switch page {
        case .media(let media): return media.usesTVDBArtwork ? (media.id, media.provider) : nil
        case .watching(let item): return item.aniListID.map { ($0, .anilist) } ?? item.malID.map { ($0, .mal) }
        case .reading: return nil
        }
    }
}

// MARK: - Pieces

/// A title's poster filling its frame: TheTVDB's without a title printed on it where there is
/// one, the title's own otherwise. Reports the colours it finds in it.
struct FullScreenArtwork: View {
    /// The image the title came with.
    let imageURL: String
    var tvdbID: (id: Int, provider: ProviderType)?
    @Binding var tint: ArtworkTint
    @State private var textlessURL: String?

    private var url: String {
        textlessURL
            ?? tvdbID.flatMap { TVDBMappingService.shared.getCachedArtwork(for: $0.id, provider: $0.provider).textlessPoster }
            ?? imageURL
    }

    var body: some View {
        Color.black
            .overlay {
                if !url.isEmpty {
                    CachedAsyncImage(urlString: url, onLoad: { image in
                        guard let cgImage = image.cgImage, let found = ArtworkTint(cgImage: cgImage) else { return }
                        withAnimation(.easeInOut(duration: 0.3)) { tint = found }
                    })
                }
            }
            .clipped()
            .task(id: tvdbID?.id) {
                guard let tvdbID else { return }
                textlessURL = await TVDBMappingService.shared.getArtwork(for: tvdbID.id, provider: tvdbID.provider).textlessPoster
            }
    }
}

/// The page dims a little under a finger; shrinking a whole screen would show its edges.
struct FullScreenPageStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay(Color.black.opacity(configuration.isPressed ? 0.18 : 0).allowsHitTesting(false))
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// Where in the list this title is. A long list shows the marks around the current one.
private struct PageMarks: View {
    let count: Int
    let index: Int

    var body: some View {
        let shown = 7
        let first = min(max(index - shown / 2, 0), max(count - shown, 0))
        VStack(spacing: 6) {
            ForEach(first..<min(first + shown, count), id: \.self) { mark in
                Capsule()
                    .fill(.white.opacity(mark == index ? 1 : 0.5))
                    .frame(width: 4, height: mark == index ? 22 : 4)
            }
        }
        .shadow(color: .black.opacity(0.4), radius: 3)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: index)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct PageIndexKey: PreferenceKey {
    static let defaultValue = 0
    static func reduce(value: inout Int, nextValue: () -> Int) {
        value = max(value, nextValue())
    }
}

/// White clock, buttons and tab bar over the artwork, whatever the system's theme.
struct DarkBars: ViewModifier {
    let isActive: Bool
    /// Not while a page opened from this one is: the tab bar would stay white over it.
    @State private var isShowing = false

    private var isOn: Bool { isActive && isShowing }

    func body(content: Content) -> some View {
        bars(content)
            .onAppear { isShowing = true }
            .onDisappear { isShowing = false }
    }

    @ViewBuilder
    private func bars(_ content: Content) -> some View {
        if #available(iOS 16, *) {
            content
                .toolbarColorScheme(isOn ? .dark : nil, for: .navigationBar)
                .toolbarColorScheme(isOn ? .dark : nil, for: .tabBar)
        } else {
            content
        }
    }
}

/// Stops on whole pages, from iOS 17.
private struct PagedScroll: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 17, *) {
            content.scrollTargetBehavior(.paging)
        } else {
            // shortcut: scrolls freely before iOS 17, wrap a UIPageViewController if that's missed.
            content
        }
    }
}
#endif

import SwiftUI

#if !os(tvOS)
/// Home in the full-screen design: one title fills the screen, a swipe up or down brings the next, and
/// the tabs along the top, or a swipe sideways, switch between Continue Watching and the source's lists.
struct FullScreenHome: View {
    /// One tab.
    struct Section: Identifiable {
        static let jellyfinID = "jellyfin"

        let id: String
        let title: String
        let pages: [Page]
        /// What's in progress: all of it under one another, to pick from, not a title a screen.
        var isList = false
        /// The whole list as a grid. nil: these pages are all of it.
        var seeAll: AnyView?
    }

    enum Page: Identifiable {
        case media(Media)
        case watching(ContinueWatchingItem)
        case reading(MangaReadingItem)
        case jellyfin(JellyfinItem)

        var id: String {
            switch self {
            case .media(let media): return media.uniqueId
            case .watching(let item): return item.id.uuidString
            case .reading(let item): return item.id
            case .jellyfin(let item): return "jellyfin-\(item.id)"
            }
        }
    }

    let sections: [Section]
    @Binding var watchingTarget: ContinueWatchingNavTarget?
    @Binding var readerContext: ReaderContext?
    @Binding var readingDetail: MangaReadingItem?
    let onRefresh: @Sendable () async -> Void

    /// The tab picked. nil until one is: the source's first list then, after Continue Watching and
    /// Jellyfin.
    @State private var pickedID: String?
    /// The title each tab is at.
    @State private var pageIndexes: [String: Int] = [:]
    /// The manga whose chapters are being fetched.
    @State private var loadingReading: String?

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    /// An iPad or a Mac.
    private var isWide: Bool { DetailLayoutSetting.usesCinematic(enabled: true, horizontalSizeClass: horizontalSizeClass) }

    private var current: Section? {
        sections.first { $0.id == pickedID } ?? sections.first { $0.seeAll != nil && $0.id != Section.jellyfinID } ?? sections.first
    }

    var body: some View {
        GeometryReader { geo in
            let insets = geo.safeAreaInsets
            let size = CGSize(width: geo.size.width + insets.leading + insets.trailing,
                              height: geo.size.height + insets.top + insets.bottom)
            ZStack(alignment: .top) {
                Color.black
                if let current {
                    SidewaysPager(ids: sections.map(\.id), selection: Binding(get: { current.id }, set: { pickedID = $0 }), size: size) { id in
                        if let section = sections.first(where: { $0.id == id }) {
                            content(of: section, size: size, insets: insets)
                        }
                    }
                }
                topShade(height: insets.top + (isWide ? 150 : 90))
                tabs
                    .padding(.top, insets.top)
                    // Clear of the sidebar, which the artwork runs under.
                    .padding(.leading, insets.leading)
                if let current, !current.isList, current.pages.count > 1 {
                    PageMarks(count: current.pages.count, index: min(pageIndexes[current.id] ?? 0, current.pages.count - 1))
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

    @ViewBuilder
    private func content(of section: Section, size: CGSize, insets: EdgeInsets) -> some View {
        if section.isList {
            list(of: section, size: size, insets: insets)
        } else {
            pages(of: section, size: size, insets: insets)
        }
    }

    private func list(of section: Section, size: CGSize, insets: EdgeInsets) -> some View {
        ScrollView(showsIndicators: false) {
            Group {
                if section.id == "reading" {
                    // A cover is cropped to a strip in a large tile that wide.
                    ContinueReadingList(readerContext: $readerContext, detailItem: $readingDetail, leads: !isWide)
                } else {
                    ContinueWatchingList(navTarget: $watchingTarget, leads: true)
                }
            }
            .frame(maxWidth: isWide ? 1_100 : .infinity)
            .padding(.top, insets.top + 56)
            .padding(.bottom, insets.bottom + 20)
            .padding(.leading, insets.leading)
            .frame(width: size.width)
        }
        // Rows fade out before they get under the tabs.
        .mask {
            VStack(spacing: 0) {
                Color.clear.frame(height: insets.top + 36)
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 18)
                Color.black
            }
        }
        .background(ArtworkGround(imageURL: section.pages.first.map(Self.imageURL) ?? ""))
        .hideScrollEdgeEffect()
        .gooeyRefreshable(action: onRefresh)
    }

    private static func imageURL(of page: Page) -> String {
        switch page {
        case .watching(let item): return item.imageUrl
        case .reading(let item): return item.coverImage
        case .media, .jellyfin: return ""
        }
    }

    private func pages(of section: Section, size: CGSize, insets: EdgeInsets) -> some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(spacing: 0) {
                ForEach(section.pages) { page in
                    link(for: page) {
                        FullScreenHomePage(page: page, isLoading: page.id == loadingReading, insets: insets, size: size, isWide: isWide,
                                           isFirst: page.id == section.pages.first?.id, isLast: page.id == section.pages.last?.id)
                    }
                    .frame(width: size.width, height: size.height)
                    .overlay(alignment: .bottomTrailing) { playLink(for: page, insets: insets) }
                }
            }
            .background {
                GeometryReader { geo in
                    Color.clear.preference(
                        key: PageIndexKey.self,
                        value: Self.pageIndex(offset: -geo.frame(in: .named(section.id)).minY,
                                              pageHeight: size.height, count: section.pages.count))
                }
            }
        }
        .modifier(PagedScroll())
        .coordinateSpace(name: section.id)
        .onPreferenceChange(PageIndexKey.self) { pageIndexes[section.id] = $0 }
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
        case .jellyfin(let item):
            // One stopped halfway goes on; a film just added opens its page.
            JellyfinItemLink(item: item, playsFilms: Self.isStarted(item), label: label)
                .buttonStyle(FullScreenPageStyle())
        }
    }

    /// Over the play button a page draws: it opens the title and starts watching, where the rest of
    /// the page only opens it. One to go on with plays wherever it's pressed.
    @ViewBuilder
    private func playLink(for page: Page, insets: EdgeInsets) -> some View {
        switch page {
        case .media(let media):
            playLink(insets: insets) { MediaDestination(media: media, startsWatching: true) }
        case .jellyfin(let item) where JellyfinItemLink<EmptyView>.opensPage(item, playsFilms: Self.isStarted(item)):
            playLink(insets: insets) { JellyfinTitlePage(title: item, startsWatching: true) }
        case .watching, .reading, .jellyfin:
            EmptyView()
        }
    }

    private func playLink(insets: EdgeInsets, @ViewBuilder to destination: () -> some View) -> some View {
        let size = FullScreenHomePage.playSize(isWide: isWide)
        let padding = FullScreenHomePage.playPadding(isWide: isWide)
        return NavigationLink(destination: destination) {
            Color.clear.frame(width: size, height: size).contentShape(Circle())
        }
        .buttonStyle(FullScreenPageStyle())
        .clipShape(Circle())
        .accessibilityLabel("shared.play")
        .padding(.trailing, padding.trailing)
        .padding(.bottom, insets.bottom + padding.bottom)
    }

    private static func isStarted(_ item: JellyfinItem) -> Bool { (item.userData?.playedPercentage ?? 0) > 1 }

    // MARK: Top

    private func topShade(height: CGFloat) -> some View {
        LinearGradient(colors: [.black.opacity(isWide ? 0.8 : 0.7), .black.opacity(isWide ? 0.65 : 0.45), .black.opacity(0)], startPoint: .top, endPoint: .bottom)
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
                // Right under the bar, the row got a blurred strip of its own, with a hard top edge.
                .hideScrollEdgeEffect()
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
            withAnimation(.easeInOut(duration: 0.3)) { pickedID = section.id }
        } label: {
            Text(section.title)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(.white.opacity(isOn ? 1 : isWide ? 0.8 : 0.72))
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
    let insets: EdgeInsets
    let size: CGSize
    let isWide: Bool
    let isFirst: Bool
    let isLast: Bool

    /// Where the play button is, for the link over it.
    static func playSize(isWide: Bool) -> CGFloat { isWide ? 88 : 64 }
    static func playPadding(isWide: Bool) -> (trailing: CGFloat, bottom: CGFloat) {
        isWide ? (CinematicMetrics.margin, 36) : (22, 20)
    }

    @State private var tint = ArtworkTint.neutral
    /// Read so that picking another colour in Settings redraws the page behind it.
    @AppStorage(AppTint.key) private var appTint = AppTint.monochrome.rawValue

    var body: some View {
        _ = appTint
        return ZStack(alignment: .bottom) {
            artwork
                .overlay {
                    LinearGradient(stops: [.init(color: tint.shade.opacity(0), location: 0.42),
                                           .init(color: tint.shade.opacity(0.75), location: 0.68),
                                           .init(color: tint.shade, location: 0.9)],
                                   startPoint: .top, endPoint: .bottom)
                }
                .fillsOverscroll(size: size, top: isFirst, bottom: isLast ? size.height : nil)
            details
                .padding(.leading, (isWide ? CinematicMetrics.margin : 24) + insets.leading)
                .padding(.trailing, Self.playPadding(isWide: isWide).trailing)
                .padding(.bottom, insets.bottom + Self.playPadding(isWide: isWide).bottom)
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private var artwork: some View {
        // Upright, a poster fills the screen better.
        if isWide, size.width > size.height {
            WideArtwork(imageURL: ownImageURL, wideURL: wideURL, media: wideMedia, tint: $tint)
        } else {
            FullScreenArtwork(imageURL: ownImageURL, tvdbID: tvdbID, tint: $tint)
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.system(size: isWide ? 72 : 44, weight: .heavy))
                .tracking(isWide ? -2.4 : -1.4)
                .lineLimit(3)
                .minimumScaleFactor(0.55)
                .multilineTextAlignment(.leading)
                .foregroundStyle(.white)
                .padding(.trailing, 20)
                .frame(maxWidth: isWide ? 900 : .infinity, alignment: .leading)
            HStack(alignment: .bottom, spacing: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(text)
                        .font(.system(size: isWide ? 18 : 16, weight: .medium))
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
                .frame(maxWidth: isWide ? 640 : .infinity, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                ZStack {
                    if isLoading {
                        ProgressView().tint(tint.onAccent)
                    } else {
                        IconView(isReading ? "book.fill" : "play.fill")
                            .font(.system(size: isWide ? 32 : 24, weight: .bold))
                    }
                }
                .foregroundStyle(tint.onAccent)
                .frame(width: Self.playSize(isWide: isWide), height: Self.playSize(isWide: isWide))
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
        case .jellyfin(let item): return item.seriesName ?? item.name
        }
    }

    private var text: String {
        switch page {
        case .media(let media): return media.plainDescription ?? (media.genres ?? []).prefix(3).joined(separator: ", ")
        case .watching(let item): return String(localized: "common.episode \(item.episodeNumber)")
        case .reading(let item): return item.chapterName
        case .jellyfin(let item):
            return item.type == "Episode" ? item.indexNumber.map { String(localized: "common.episode \($0)") } ?? item.name
                : item.overview ?? ""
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
        case .jellyfin(let item):
            return item.userData?.playedPercentage.flatMap { $0 > 1 ? min($0 / 100, 1) : nil }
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
        case .jellyfin(let item): return JellyfinService.shared.posterURL(for: item)?.absoluteString ?? ""
        }
    }

    /// A wide picture known without a search.
    private var wideURL: String? {
        switch page {
        case .media(let media): return media.simklTitleKind == nil ? nil : media.bannerImage
        case .jellyfin(let item): return JellyfinService.shared.backdropURL(for: item)?.absoluteString
        case .watching, .reading: return nil
        }
    }

    private var wideMedia: Media? {
        if case .media(let media) = page { return media }
        return nil
    }

    private var tvdbID: (id: Int, provider: ProviderType)? {
        switch page {
        case .media(let media): return media.usesTVDBArtwork ? (media.id, media.provider) : nil
        case .watching(let item): return item.aniListID.map { ($0, .anilist) } ?? item.malID.map { ($0, .mal) }
        case .reading, .jellyfin: return nil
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
                        guard let found = ArtworkTint(image: image) else { return }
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

/// Behind a full-screen page: a dim blur of its artwork. It's what shows past the last title, under
/// the tab bar and when the page is pulled beyond its end, in place of plain black.
struct ArtworkGround: View {
    let imageURL: String

    var body: some View {
        Color(white: 0.08)
            .overlay {
                if !imageURL.isEmpty {
                    CachedAsyncImage(urlString: imageURL)
                        .id(imageURL)
                        .transition(.opacity)
                }
            }
            .clipped()
            // `opaque` keeps the blur from fading out towards the screen's edges.
            .blur(radius: 50, opaque: true)
            .overlay(Color.black.opacity(0.5))
            .animation(.easeInOut(duration: 0.4), value: imageURL)
            .ignoresSafeArea()
            // The picture is wider than the screen; what's cut off still took presses.
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

extension View {
    /// Artwork at the end of a page grows into the gap when the page is pulled past that end.
    /// `top` for artwork that starts at the top of the screen; `bottom` is the screen's height, for
    /// artwork that ends at its bottom.
    func fillsOverscroll(size: CGSize, top: Bool = false, bottom screenHeight: CGFloat? = nil) -> some View {
        GeometryReader { geo in
            let frame = geo.frame(in: .global)
            let above = top ? max(frame.minY, 0) : 0
            let below = screenHeight.map { max($0 - frame.maxY, 0) } ?? 0
            self.frame(width: size.width, height: size.height)
                .scaleEffect(1 + (above + below) / max(size.height, 1), anchor: below > 0 ? .top : .bottom)
        }
        .frame(width: size.width, height: size.height)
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

#if os(iOS)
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
                .background(DarkWindow(isOn: isActive))
                .toolbarColorScheme(isOn ? .dark : nil, for: .navigationBar)
                .toolbarColorScheme(isOn ? .dark : nil, for: .tabBar)
        } else {
            content
        }
    }
}

/// Dark glass in the bars. `toolbarColorScheme` turns their symbols white, but over bright artwork
/// their glass goes by the window: in light mode it turned pale under the white symbols. So the
/// window is dark while such a page shows, sheets over it included.
private struct DarkWindow: UIViewControllerRepresentable {
    let isOn: Bool

    func makeUIViewController(context: Context) -> Controller { Controller() }

    func updateUIViewController(_ controller: Controller, context: Context) { controller.isOn = isOn }

    final class Controller: UIViewController {
        /// The pages keeping their window dark.
        private static let holders = NSHashTable<Controller>.weakObjects()

        var isOn = false { didSet { if isOn != oldValue { update() } } }
        private var isOnScreen = false
        private weak var window: UIWindow?

        override func loadView() {
            view = UIView()
            view.isUserInteractionEnabled = false
        }

        // As a page starts to leave, not once it has: the next one shouldn't come in dark.
        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            isOnScreen = true
            update()
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            isOnScreen = false
            update()
        }

        private func update() {
            if isOn, isOnScreen { Self.holders.add(self) } else { Self.holders.remove(self) }
            // Once the page taking over has had its say, so two dark ones in a row stay dark.
            DispatchQueue.main.async { [self] in
                guard let window = viewIfLoaded?.window ?? window else { return }
                self.window = window
                let isHeld = Self.holders.allObjects.contains { ($0.viewIfLoaded?.window ?? $0.window) === window }
                let style = isHeld ? .dark : AppColorScheme.current.interfaceStyle
                if window.overrideUserInterfaceStyle != style { window.overrideUserInterfaceStyle = style }
            }
        }
    }
}
#elseif os(macOS)
/// A page over artwork leaves the window's toolbar clear.
struct DarkBars: ViewModifier {
    let isActive: Bool

    func body(content: Content) -> some View {
        content.toolbarBackground(isActive ? .hidden : .automatic, for: .windowToolbar)
    }
}
#endif

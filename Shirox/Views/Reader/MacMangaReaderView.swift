#if os(macOS)
import AppKit
import Combine
import ImageIO
import Kingfisher
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Presenting

/// The manga reader on a Mac covers the app's window, as the player does, rather than opening
/// a window of its own. Opening another chapter or manga replaces it.
@MainActor
final class MacReaderWindowManager {
    static let shared = MacReaderWindowManager()
    /// Keys pressed while the reader covers the window, for the reader to act on.
    let keys = PassthroughSubject<MacReaderKey, Never>()

    private init() {}

    func open(_ context: ReaderContext) {
        let reader = context.isNovel ? AnyView(MacNovelReaderView(context: context)) : AnyView(MacMangaReaderView(context: context))
        MacPlayerWindowManager.shared.present(reader, kind: .reader)
    }

    func close() {
        MacPlayerWindowManager.shared.close()
    }
}

enum MacReaderKey {
    case nextPage, previousPage, nextChapter, previousChapter, wider, narrower

    init?(_ event: NSEvent) {
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods.contains(.command) {
            switch event.charactersIgnoringModifiers {
            case "+", "=": self = .wider
            case "-": self = .narrower
            default: return nil
            }
            return
        }
        switch event.keyCode {
        case 49: self = mods.contains(.shift) ? .previousPage : .nextPage   // space
        case 125, 121: self = .nextPage                                      // ↓, page down
        case 126, 116: self = .previousPage                                  // ↑, page up
        case 124: self = .nextChapter                                        // →
        case 123: self = .previousChapter                                    // ←
        default: return nil
        }
    }
}

// MARK: - Reader

/// The iOS reader's layout on a Mac: the pages fill the window, and over them a top bar with
/// the manga's name, the chapter and the reading settings, and a bottom bar with the chapter
/// buttons, a page slider and auto-scroll. A click on the pages shows or hides both, and the
/// window's buttons with them. Vertical mode is one chapter as a continuous strip, centred at a
/// width ⌘+ and ⌘− change; the paged modes show a page at a time, left to right or right to left.
/// Saves the page being read as it goes, and marks a chapter read on its last page.
struct MacMangaReaderView: View {
    let context: ReaderContext

    @ObservedObject private var cover = MacPlayerWindowManager.shared
    @State private var chapterIndex: Int
    @State private var pages: [String] = []
    @State private var isLoading = true
    @State private var loadError: String?
    /// The page being read: at the top of the window in vertical mode, on screen when paged.
    @State private var topPage = 0
    @State private var pendingResume: Int?
    @State private var saveTask: Task<Void, Never>?
    @State private var markedRead: Set<Int> = []
    @AppStorage("macReaderPageWidth") private var pageWidth: Double = 760
    @AppStorage("mangaReadingMode") private var modeRaw = MangaReadingMode.vertical.rawValue
    @AppStorage("readerLiquidGlass") private var readerLiquidGlass = true
    @AppStorage("mangaAutoScrollSpeed") private var autoScrollSpeed = 120.0
    @AppStorage(ReaderTapZone.enabledKey) private var tapZones = true
    @AppStorage(ReaderTapZone.reversedKey) private var tapZonesReversed = false
    /// Slim bars, the page left uncovered between them, as on iOS.
    @AppStorage(DetailLayoutSetting.newReaderKey) private var newReader = true
    /// The cover's colours, for the new design's controls.
    @State private var artworkTint = ArtworkTint.neutral
    /// The page the pointer is at on the new design's page line; nil while it isn't dragging.
    @State private var draggedPage: Int?
    @State private var chromeVisible = true
    /// A page the keyboard or the slider asked for; the strip scrolls to it.
    @State private var keyTarget: Int?
    /// Where the pages on screen start, kept out of the view's state: it changes every frame
    /// of a scroll, and only the page it settles on needs a redraw.
    @State private var pageTops = PageTops()
    @State private var autoScroller = MacReaderAutoScroller()
    @State private var isAutoScrolling = false

    init(context: ReaderContext) {
        self.context = context
        _chapterIndex = State(initialValue: min(max(context.chapterIndex, 0), max(context.chapters.count - 1, 0)))
        _pendingResume = State(initialValue: context.resumePage)
    }

    private var mode: MangaReadingMode { MangaReadingMode(rawValue: modeRaw) ?? .vertical }
    private var isRTL: Bool { mode == .pagedRTL }
    /// Reversed (vertical only): the click sides, the slider and the chapter buttons all flip.
    private var controlsReversed: Bool {
        ReaderTapZone.reverses(mode: mode, reversed: tapZonesReversed)
    }
    /// The page slider fills from the side a click moves back toward.
    private var sliderRunsRightToLeft: Bool {
        !ReaderTapZone.rightIsForward(mode: mode, reversed: controlsReversed)
    }
    private var chapter: MangaChapter? { context.chapters.indices.contains(chapterIndex) ? context.chapters[chapterIndex] : nil }

    /// The manga and chapter open, as the Discord status.
    private func showOnDiscord() {
        DiscordPresence.shared.updateManga(title: context.mangaTitle, chapter: chapter?.displayName,
                                           volume: nil, coverURL: context.coverImage)
    }
    private var hasPrevious: Bool { chapterIndex > 0 }
    private var hasNext: Bool { chapterIndex + 1 < context.chapters.count }

    /// The site's origin, not the image host's: manga CDNs refuse pages fetched without it.
    private var referer: String {
        guard let url = URL(string: context.mangaHref), let scheme = url.scheme, let host = url.host else { return "" }
        return "\(scheme)://\(host)/"
    }

    var body: some View {
        ZStack {
            Color.black
            if isLoading {
                ProgressView().controlSize(.large)
            } else if let loadError {
                failure(loadError)
            } else if mode == .vertical {
                strip
            } else {
                pager
            }
            chrome
        }
        .ignoresSafeArea()
        .onReceive(MacReaderWindowManager.shared.keys) { handle($0) }
        .environment(\.colorScheme, .dark)
        .task(id: chapterIndex) { await load() }
        .onChangeOf(modeRaw) { _ in
            stopAutoScroll()
            // The page being read stays on screen in the new mode.
            pendingResume = topPage
        }
        .onChangeOf(chromeVisible) { cover.setWindowButtonsVisible($0) }
        .onChangeOf(autoScrollSpeed) { autoScroller.speed = $0 }
        .onAppear { showOnDiscord() }
        .onChangeOf(chapterIndex) { showOnDiscord() }
        .onDisappear {
            DiscordPresence.shared.clear()
            stopAutoScroll()
            cover.setWindowButtonsVisible(true)
            save()
        }
    }

    // MARK: Chrome

    private var chrome: some View {
        VStack(spacing: 0) {
            if chromeVisible {
                Group {
                    if newReader { slimTopBar } else { topBar }
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            Spacer(minLength: 0)
            if chromeVisible, !isLoading, loadError == nil, !pages.isEmpty {
                Group {
                    if newReader { slimBottomBar } else { bottomBar }
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if isAutoScrolling {
                // Hidden chrome still leaves a way to stop.
                HStack {
                    Spacer()
                    autoScrollButton
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
        }
        .animation(.easeOut(duration: 0.2), value: chromeVisible)
    }

    private func toggleChrome() {
        chromeVisible.toggle()
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            // After the window's buttons, out of full screen.
            if !cover.isFullScreen {
                Color.clear.frame(width: 62, height: 1)
            }
            Button { MacReaderWindowManager.shared.close() } label: {
                IconView("xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .readerGlass(Circle(), enabled: readerLiquidGlass)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("player.close_esc")

            VStack(alignment: .leading, spacing: 1) {
                Text(context.mangaTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                // NSMenus, as the player's: a SwiftUI menu on a Mac flattens its label, glass and all.
                PlayerMenuButton(
                    menuTitle: String(localized: "detail.chapters_menu"),
                    label: .text((chapter?.displayName ?? String(localized: "reader.chapter")) + " ▾", size: 11, weight: .medium),
                    items: { chapterMenuItems }
                )
                .fixedSize()
                .opacity(0.8)
                .help("detail.chapters_menu")
            }

            Spacer(minLength: 12)

            settingsMenu
        }
        // In a window, level with the window's buttons, which are moved down to it.
        .frame(minHeight: 32)
        .padding(.horizontal, 14)
        .padding(.top, cover.isFullScreen ? 10 : MacPlayerWindowManager.windowTopRowMidY - 16)
        .padding(.bottom, 22)
        .background(
            LinearGradient(colors: [.black.opacity(0.75), .clear], startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
        )
    }

    private var chapterMenuItems: [PlayerMenuItem] {
        context.chapters.indices.reversed().map { index in
            PlayerMenuItem(title: context.chapters[index].displayName, isOn: index == chapterIndex) { go(to: index) }
        }
    }

    private var settingsMenu: some View {
        settingsButton(icon: .symbol("book", size: 13, weight: .semibold))
            .frame(width: 30, height: 30)
            .readerGlass(Circle(), enabled: readerLiquidGlass)
            .help("reader.reader_settings")
    }

    private func settingsButton(icon: PlayerMenuLabel) -> PlayerMenuButton {
        PlayerMenuButton(
            menuTitle: String(localized: "reader.reader_settings"),
            label: icon,
            elements: {
                var elements: [PlayerMenuElement] = [
                    .section(String(localized: "reader.reading_mode"), MangaReadingMode.allCases.map { option in
                        .item(PlayerMenuItem(title: option.label, isOn: option == mode) { modeRaw = option.rawValue })
                    })
                ]
                var clicks: [PlayerMenuElement] = [
                    .item(PlayerMenuItem(title: mode == .vertical ? String(localized: "reader.click_sides_to_scroll") : String(localized: "reader.click_sides_to_turn"),
                                         isOn: tapZones) { tapZones.toggle() })
                ]
                // Reversed only in vertical mode: paged, a forward turn read as going back.
                if mode == .vertical {
                    clicks.append(.item(PlayerMenuItem(title: String(localized: "reader.reverse_direction"), isOn: tapZonesReversed) {
                        tapZonesReversed.toggle()
                    }))
                }
                elements.append(.section(String(localized: "reader.click_zones"), clicks))
                if mode == .vertical {
                    elements.append(.section(String(localized: "reader.page_width"), [
                        .item(PlayerMenuItem(title: String(localized: "reader.wider_pages")) { pageWidth = min(1_600, pageWidth + 80) }),
                        .item(PlayerMenuItem(title: String(localized: "reader.narrower_pages")) { pageWidth = max(420, pageWidth - 80) })
                    ]))
                }
                return elements
            }
        )
    }

    // MARK: New design

    private var slimTopBar: some View {
        HStack(spacing: 12) {
            // After the window's buttons, out of full screen.
            if !cover.isFullScreen {
                Color.clear.frame(width: 62, height: 1)
            }
            Button { MacReaderWindowManager.shared.close() } label: {
                IconView("chevron.left")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .readerGlass(Circle(), enabled: readerLiquidGlass)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("profile.close")
            .help("player.close_esc")

            VStack(alignment: .leading, spacing: 1) {
                Text(context.mangaTitle)
                    .font(.system(size: 15, weight: .heavy))
                    .foregroundStyle(.white)
                Text(chapter?.displayName ?? "")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(artworkTint.accent)
            }
            .lineLimit(1)
            .shadow(color: .black.opacity(0.5), radius: 4)
            .accessibilityElement(children: .combine)

            Spacer(minLength: 0)

            HStack(spacing: 4) {
                PlayerMenuButton(menuTitle: String(localized: "detail.chapters_menu"),
                                 label: .symbol("list.bullet", size: 14, weight: .semibold), items: { chapterMenuItems })
                    .frame(width: 34, height: 32)
                    .help("detail.chapters_menu")
                settingsButton(icon: .symbol("ellipsis", size: 14, weight: .semibold))
                    .frame(width: 34, height: 32)
                    .help("reader.reader_settings")
            }
            .padding(.horizontal, 6)
            .readerGlass(Capsule(), enabled: readerLiquidGlass)
        }
        .frame(minHeight: 32)
        .padding(.horizontal, 14)
        .padding(.top, cover.isFullScreen ? 10 : MacPlayerWindowManager.windowTopRowMidY - 16)
        .padding(.bottom, 24)
        .background {
            LinearGradient(colors: [.black.opacity(0.8), .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
        }
        .background {
            // The cover, never seen: read for its colours.
            CachedAsyncImage(urlString: context.coverImage, onLoad: { image in
                guard let found = ArtworkTint(image: image) else { return }
                withAnimation(.easeInOut(duration: 0.3)) { artworkTint = found }
            })
            .frame(width: 1, height: 1)
            .opacity(0)
            .accessibilityHidden(true)
        }
    }

    private var slimBottomBar: some View {
        let shownPage = min(topPage, pages.count - 1)
        return VStack(spacing: 0) {
            if let draggedPage {
                ReaderPageStrip(pages: pages, page: draggedPage, runsRightToLeft: sliderRunsRightToLeft,
                                referer: referer, accent: artworkTint.accent)
                    .padding(.bottom, 6)
                    .transition(.opacity)
            }

            if mode == .vertical {
                HStack(spacing: 10) {
                    Spacer(minLength: 0)
                    if isAutoScrolling {
                        IconView("tortoise.fill")
                        Slider(value: $autoScrollSpeed, in: 30...600)
                            .tint(.white)
                            .frame(maxWidth: 420)
                        IconView("hare.fill")
                    }
                    autoScrollButton
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8))
            }

            HStack(spacing: 6) {
                slimChapterButton(previous: !controlsReversed)
                if pages.count > 1 {
                    ReaderPageLine(pages: pages, page: shownPage, runsRightToLeft: sliderRunsRightToLeft,
                                   referer: referer, accent: artworkTint.accent, draggedPage: $draggedPage,
                                   onPick: { scrub(to: $0) })
                } else {
                    Spacer()
                }
                slimChapterButton(previous: controlsReversed)
            }

            Text("reader.page_of \((draggedPage ?? shownPage) + 1) \(pages.count)")
                .font(.system(size: 13, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.9))
                .accessibilityHidden(pages.count > 1)
        }
        .padding(.horizontal, 28)
        .padding(.top, 44)
        .padding(.bottom, 16)
        .background {
            // Dark by the first row: in scroll mode the pages under it are often white.
            LinearGradient(stops: [.init(color: .black.opacity(0), location: 0), .init(color: .black.opacity(0.6), location: 0.28),
                                   .init(color: .black.opacity(0.9), location: 1)], startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
        }
        .animation(.easeOut(duration: 0.2), value: draggedPage == nil)
        .animation(.easeOut(duration: 0.2), value: isAutoScrolling)
    }

    private func slimChapterButton(previous: Bool) -> some View {
        let enabled = previous ? hasPrevious : hasNext
        return Button { go(to: chapterIndex + (previous ? -1 : 1)) } label: {
            IconView(previous ? "backward.end.fill" : "forward.end.fill")
                .font(.system(size: 16, weight: .semibold))
                .scaleEffect(x: controlsReversed ? -1 : 1, y: 1)
                .foregroundStyle(.white.opacity(enabled ? 1 : 0.3))
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(previous ? String(localized: "reader.previous_chapter") : String(localized: "reader.next_chapter"))
    }

    // MARK: Old design

    private var bottomBar: some View {
        VStack(spacing: 8) {
            if isAutoScrolling {
                HStack(spacing: 10) {
                    IconView("tortoise.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.7))
                    Slider(value: $autoScrollSpeed, in: 30...600)
                        .tint(.white)
                    IconView("hare.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .readerGlass(Capsule(), enabled: readerLiquidGlass)
                .frame(maxWidth: 420)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            HStack(spacing: 12) {
                // Reversed, the next chapter's button is on the left, where clicks go on.
                chapterButton(previous: !controlsReversed)

                if pages.count > 1 {
                    Slider(
                        value: Binding(
                            get: { Double(min(topPage, pages.count - 1)) },
                            set: { scrub(to: Int($0.rounded())) }
                        ),
                        // No `step`: on a Mac it draws a tick for every page.
                        in: 0...Double(max(pages.count - 1, 1))
                    )
                    .tint(.white)
                    // Page 1 is on the right when reading right to left; reversed click sides
                    // flip it again, so it fills the way a click moves.
                    .environment(\.layoutDirection, sliderRunsRightToLeft ? .rightToLeft : .leftToRight)
                } else {
                    Spacer()
                }

                chapterButton(previous: controlsReversed)

                if mode == .vertical {
                    autoScrollButton
                }
            }
            .frame(maxWidth: 720)

            Text("\(min(topPage + 1, max(pages.count, 1))) / \(pages.count)")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white.opacity(0.85))
        }
        .padding(.horizontal, 20)
        .padding(.top, 22)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity)
        .background(
            LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
        )
        .animation(.spring(response: 0.38, dampingFraction: 0.78), value: isAutoScrolling)
    }

    private func chapterButton(previous: Bool) -> some View {
        let enabled = previous ? hasPrevious : hasNext
        return Button { go(to: chapterIndex + (previous ? -1 : 1)) } label: {
            IconView(previous ? "backward.end.fill" : "forward.end.fill")
                .font(.system(size: 14, weight: .semibold))
                .scaleEffect(x: controlsReversed ? -1 : 1, y: 1)
                .foregroundStyle(.white.opacity(enabled ? 1 : 0.3))
                .frame(width: 36, height: 36)
                .readerGlass(Circle(), enabled: readerLiquidGlass)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(previous ? String(localized: "reader.previous_chapter") : String(localized: "reader.next_chapter"))
    }

    private var autoScrollButton: some View {
        Button { toggleAutoScroll() } label: {
            IconView(isAutoScrolling ? "pause.fill" : "play.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(newReader ? artworkTint.onAccent : isAutoScrolling ? .black : .white)
                .frame(width: 36, height: 36)
                .readerGlass(Circle(), tint: newReader ? artworkTint.accent : isAutoScrolling ? .white : nil, enabled: readerLiquidGlass)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(isAutoScrolling ? String(localized: "reader.stop_auto_scroll") : String(localized: "reader.auto_scroll"))
    }

    // MARK: Pages

    private func page(_ index: Int) -> some View {
        MacReaderPage(urlString: pages[index], referer: referer, pageNumber: index + 1,
                      fileName: "\(context.mangaTitle) ch\(chapter?.displayNumber ?? "") p\(index + 1)")
    }

    private var strip: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(pages.indices, id: \.self) { index in
                        page(index)
                            .frame(maxWidth: pageWidth)
                            .id(index)
                            // Each page on screen reports where its top is. A lazy stack doesn't
                            // gather its children's preferences reliably, so they write it down.
                            .background {
                                GeometryReader { geo in
                                    let top = geo.frame(in: .named("readerStrip")).minY
                                    Color.clear
                                        .onAppear { pageMoved(index, top: top) }
                                        .onChangeOf(top) { pageMoved(index, top: $0) }
                                        .onDisappear { pageTops.tops[index] = nil }
                                }
                            }
                    }
                    chapterEnd
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .onTapGesture(coordinateSpace: .named("readerStrip")) { location in
                    let width = autoScroller.scrollView?.contentView.bounds.width ?? 0
                    click(atX: width > 0 ? location.x / width : 0.5)
                }
                .background(MacEnclosingScrollView { autoScroller.scrollView = $0 })
            }
            .coordinateSpace(name: "readerStrip")
            .onChangeOf(keyTarget) { target in
                guard let target else { return }
                keyTarget = nil
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(target, anchor: .top) }
            }
            .onAppear {
                if let resume = pendingResume, resume > 0 {
                    pendingResume = nil
                    DispatchQueue.main.async { proxy.scrollTo(min(resume, pages.count - 1), anchor: .top) }
                }
            }
        }
    }

    /// A page at a time, as large as the window lets it be. A click on either side turns the
    /// page (the way the pages run), in the middle shows or hides the bars.
    private var pager: some View {
        GeometryReader { geo in
            let index = min(topPage, pages.count - 1)
            ZStack {
                if index >= 0 {
                    page(index)
                        .frame(maxWidth: geo.size.width, maxHeight: geo.size.height)
                        .id(index)
                }
                // The pages either side, loading out of sight so a turn shows them at once.
                ForEach([index - 1, index + 1].filter { pages.indices.contains($0) }, id: \.self) { near in
                    page(near)
                        .frame(width: 2, height: 2)
                        .opacity(0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .onTapGesture(coordinateSpace: .local) { location in
                click(atX: geo.size.width > 0 ? location.x / geo.size.width : 0.5)
            }
        }
        .onAppear {
            if let resume = pendingResume {
                pendingResume = nil
                topPage = min(max(resume, 0), max(pages.count - 1, 0))
            }
        }
    }

    /// A click, `x` across the window from 0 (left) to 1 (right): the sides scroll the strip or
    /// turn the page, the middle shows or hides the bars.
    private func click(atX x: CGFloat) {
        switch ReaderTapZone.zone(atX: x, mode: mode, enabled: tapZones, reversed: tapZonesReversed) {
        case .middle: toggleChrome()
        case .forward:
            if mode == .vertical { clickScroll(down: true) } else { turn(1) }
        case .back:
            if mode == .vertical { clickScroll(down: false) } else { turn(-1) }
        }
    }

    /// Part of a window up or down the strip.
    private func clickScroll(down: Bool) {
        guard let scrollView = autoScroller.scrollView, let document = scrollView.documentView else { return }
        let clip = scrollView.contentView
        let step = clip.bounds.height * ReaderTapZone.scrollFraction
        let maxY = max(0, document.frame.height - clip.bounds.height)
        // The document is flipped: y grows down the strip.
        let y = min(max(clip.bounds.origin.y + (down ? step : -step), 0), maxY)
        let target = NSPoint(x: clip.bounds.origin.x, y: y)
        if isAutoScrolling {
            // It moves the strip every frame, which would cut an animation short.
            clip.scroll(to: target)
            scrollView.reflectScrolledClipView(clip)
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.25
                clip.animator().setBoundsOrigin(target)
            } completionHandler: {
                scrollView.reflectScrolledClipView(clip)
            }
        }
    }

    /// The page being read: the last whose top has reached the top of the window.
    private func pageMoved(_ index: Int, top: CGFloat) {
        pageTops.tops[index] = top
        let reached = pageTops.tops.filter { $0.value <= 80 }.map(\.key).max()
        guard let page = reached ?? pageTops.tops.keys.min(), page != topPage else { return }
        topPage = page
        scheduleSave()
        if page == pages.count - 1 { markRead(chapterIndex) }
    }

    /// The keyboard: space and ↓ ↑ go a page on or back, ← → a chapter in vertical mode and a
    /// page the way the pages run when paged.
    private func handle(_ key: MacReaderKey) {
        switch key {
        case .nextPage: step(1)
        case .previousPage: step(-1)
        case .nextChapter:
            if mode == .vertical { go(to: chapterIndex + 1) } else { turn(isRTL ? -1 : 1) }
        case .previousChapter:
            if mode == .vertical { go(to: chapterIndex - 1) } else { turn(isRTL ? 1 : -1) }
        case .wider: pageWidth = min(1_600, pageWidth + 80)
        case .narrower: pageWidth = max(420, pageWidth - 80)
        }
    }

    private func step(_ delta: Int) {
        guard !pages.isEmpty else { return }
        if mode == .vertical {
            keyTarget = min(max(topPage + delta, 0), pages.count - 1)
        } else {
            turn(delta)
        }
    }

    /// A page on or back when paged; past the last page is the next chapter.
    private func turn(_ delta: Int) {
        guard !pages.isEmpty else { return }
        let target = topPage + delta
        if target >= pages.count {
            markRead(chapterIndex)
            if hasNext { go(to: chapterIndex + 1) }
            return
        }
        guard target >= 0 else { return }
        topPage = target
        scheduleSave()
        if target == pages.count - 1 { markRead(chapterIndex) }
    }

    /// The slider moved to a page.
    private func scrub(to page: Int) {
        let page = min(max(page, 0), pages.count - 1)
        guard page != topPage else { return }
        if mode == .vertical {
            stopAutoScroll()
            keyTarget = page
        } else {
            turn(page - topPage)
        }
    }

    private func toggleAutoScroll() {
        if isAutoScrolling {
            stopAutoScroll()
        } else {
            autoScroller.speed = autoScrollSpeed
            autoScroller.onReachedEnd = { stopAutoScroll() }
            autoScroller.start()
            isAutoScrolling = true
        }
    }

    private func stopAutoScroll() {
        autoScroller.stop()
        isAutoScrolling = false
    }

    private var chapterEnd: some View {
        VStack(spacing: 14) {
            (chapter.map { Text("reader.end_of \($0.displayName)") } ?? Text("reader.end_of_chapter"))
                .font(.headline)
                .foregroundStyle(.secondary)
            if hasNext {
                Button("reader.next_chapter_named \(context.chapters[chapterIndex + 1].displayName)") { go(to: chapterIndex + 1) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 48)
        .padding(.bottom, 120)
    }

    private func failure(_ message: String) -> some View {
        VStack(spacing: 12) {
            IconView("exclamationmark.triangle").font(.largeTitle).foregroundStyle(.secondary)
            Text(message).foregroundStyle(.secondary)
            Button("library.try_again") { Task { await load() } }
        }
    }

    // MARK: Loading and progress

    private func go(to index: Int) {
        guard context.chapters.indices.contains(index), index != chapterIndex else { return }
        stopAutoScroll()
        save()
        if index > chapterIndex { markRead(chapterIndex) }
        pendingResume = nil
        chapterIndex = index
    }

    private func load() async {
        guard let chapter else {
            loadError = String(localized: "common.no_chapters_found")
            isLoading = false
            return
        }
        isLoading = true
        loadError = nil
        pages = []
        pageTops.tops = [:]
        topPage = 0
        do {
            // A downloaded chapter reads from disk.
            let result: [String]
            if let local = MangaDownloadManager.shared.localPages(forChapterHref: chapter.href) {
                result = local
            } else {
                result = try await CloudflareBypassManager.shared.pastWall { try await JSEngine.shared.mangaImages(url: chapter.href) }
            }
            guard !Task.isCancelled else { return }
            if result.isEmpty {
                loadError = String(localized: "reader.no_pages_found")
            } else {
                pages = result
                topPage = min(pendingResume ?? 0, result.count - 1)
            }
        } catch {
            loadError = error.localizedDescription
        }
        isLoading = false
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            save()
        }
    }

    private func save() {
        guard let chapter, !pages.isEmpty else { return }
        MangaProgressManager.shared.saveProgress(MangaReadingItem(
            mangaTitle: context.mangaTitle,
            mangaHref: context.mangaHref,
            coverImage: context.coverImage,
            moduleId: context.moduleId,
            chapterHref: chapter.href,
            chapterName: chapter.displayName,
            chapterNumber: chapter.number,
            pageIndex: topPage,
            totalPages: pages.count,
            pageFraction: 0,
            lastReadAt: .now))
    }

    /// Records the chapter as read locally, in the library, and on a linked tracker.
    private func markRead(_ index: Int) {
        guard context.chapters.indices.contains(index), !markedRead.contains(index) else { return }
        markedRead.insert(index)
        let chapter = context.chapters[index]
        MangaProgressManager.shared.markChapterRead(mangaHref: context.mangaHref, chapterHref: chapter.href)
        Task {
            await MangaTrackingCoordinator.shared.record(
                match: context.match, mangaHref: context.mangaHref, moduleId: context.moduleId,
                chapterNumber: chapter.number,
                title: context.mangaTitle, coverImage: context.coverImage)
        }
    }
}

private final class PageTops {
    var tops: [Int: CGFloat] = [:]
}

/// Scrolls the strip on by itself, `speed` points a second, until it's stopped or reaches the
/// end. Moves the strip's own NSScrollView, which SwiftUI's ScrollView has no way to do smoothly.
@MainActor
final class MacReaderAutoScroller {
    weak var scrollView: NSScrollView?
    var speed: Double = 120
    var onReachedEnd: () -> Void = {}
    private var timer: Timer?
    private var last: CFTimeInterval = 0
    /// Where the text should be. Slow scrolling moves it by less than a pixel a frame, which
    /// reading the place back from the clip view would round away.
    private var position: CGFloat = 0

    func start() {
        stop()
        position = scrollView?.contentView.bounds.origin.y ?? 0
        last = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        let now = CACurrentMediaTime()
        let elapsed = min(now - last, 0.1)
        last = now
        guard let scrollView, let document = scrollView.documentView else { return }
        let clip = scrollView.contentView
        let maxY = max(0, document.frame.height - clip.bounds.height)
        // The document is flipped: y grows down the strip.
        // Something else moved it (a scroll, the page slider): carry on from there.
        if abs(position - clip.bounds.origin.y) > 2 { position = clip.bounds.origin.y }
        let y = min(position + CGFloat(speed * elapsed), maxY)
        position = y
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
        scrollView.reflectScrolledClipView(clip)
        if y >= maxY {
            stop()
            onReachedEnd()
        }
    }
}

/// Hands over the NSScrollView a SwiftUI ScrollView is drawn with.
private struct MacEnclosingScrollView: NSViewRepresentable {
    let found: (NSScrollView) -> Void

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async {
            if let scrollView = view.enclosingScrollView { found(scrollView) }
        }
    }
}

// MARK: - Page

/// One page, fetched with the source's referer and any Cloudflare clearance, as iOS's are.
struct MacReaderPage: View {
    let urlString: String
    let referer: String
    let pageNumber: Int
    /// What a saved copy is called, before its extension.
    let fileName: String
    @State private var failed = false
    @State private var attempt = 0
    /// Tries since the last success or "Try Again"; ``ReaderPageRetry`` says how many more.
    @State private var failures = 0

    var body: some View {
        if let url = URL(string: urlString) {
            KFImage(source: KingfisherImageCache.source(for: url, cacheKey: urlString))
                .requestModifier(Self.modifier(for: url, referer: referer))
                .onSuccess { _ in failures = 0 }
                .onFailure { _ in retryOrFail() }
                .placeholder {
                    ZStack {
                        Color.white.opacity(0.04)
                        if failed {
                            VStack(spacing: 6) {
                                Text("reader.page_didnt_load \(pageNumber)").foregroundStyle(.secondary)
                                Button("library.try_again") { failed = false; failures = 0; attempt += 1 }
                            }
                        } else {
                            ProgressView()
                        }
                    }
                    .aspectRatio(2 / 3, contentMode: .fit)
                }
                .resizable()
                .scaledToFit()
                .contextMenu {
                    Button("reader.save_page_to_pictures") { save() }
                    Button("reader.copy_page") { copy() }
                }
                // A String, so it can't collide with the strip's Int page ids the keys scroll to.
                .id("\(urlString)#\(attempt)")
        }
    }

    /// Tries again by itself a few times, waiting longer each time, before showing the error.
    private func retryOrFail() {
        failures += 1
        guard let delay = ReaderPageRetry.delay(afterFailure: failures) else {
            failed = true
            return
        }
        let tried = attempt
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            if attempt == tried { attempt += 1 }
        }
    }

    /// The page as the site sent it, from Kingfisher's disk cache, or the file for a
    /// downloaded chapter.
    private func originalData() -> Data? {
        guard let url = URL(string: urlString) else { return nil }
        if url.isFileURL { return try? Data(contentsOf: url) }
        return try? ImageCache.default.diskStorage.value(forKey: url.cacheKey)
    }

    /// Into Pictures › Shirox, where the player's saved frames go, in the page's own format.
    private func save() {
        guard let data = originalData(),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }) else {
            ToastManager.shared.show(message: String(localized: "reader.this_page_hasnt_loaded_yet"), type: .error)
            return
        }
        let folder = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Shirox", isDirectory: true)
        let name = fileName.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let file = folder.appendingPathComponent(name)
            .appendingPathExtension(type.preferredFilenameExtension ?? "png")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: file)
            ToastManager.shared.show(message: String(localized: "reader.page_saved_to_pictures_shirox"), type: .success)
        } catch {
            ToastManager.shared.show(message: String(localized: "reader.couldnt_save_page \(error.localizedDescription)"), type: .error)
        }
    }

    private func copy() {
        guard let data = originalData(), let image = NSImage(data: data) else {
            ToastManager.shared.show(message: String(localized: "reader.this_page_hasnt_loaded_yet"), type: .error)
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
    }

    static func modifier(for url: URL, referer: String) -> AnyModifier {
        let cookie = url.host.flatMap { CloudflareBypassManager.shared.fullCookieHeader(for: $0) }
        let userAgent = url.host.flatMap { CloudflareBypassManager.shared.bypassUserAgent(for: $0) }
        let headers = KingfisherImageCache.headers(for: url, cookieHeader: cookie, bypassUserAgent: userAgent,
                                                   refererOverride: referer)
        return AnyModifier { request in
            var request = request
            for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
            return request
        }
    }
}
#endif

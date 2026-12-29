#if !os(tvOS)
import SwiftUI

// Shared with the Mac's reader.

enum MangaReadingMode: String, CaseIterable, Identifiable {
    case vertical
    case pagedLTR
    case pagedRTL

    var id: String { rawValue }

    var label: String {
        switch self {
        case .vertical: return String(localized: "reader.vertical_scroll")
        case .pagedLTR: return String(localized: "reader.paged_left_to_right")
        case .pagedRTL: return String(localized: "reader.paged_right_to_left")
        }
    }

    var icon: String {
        switch self {
        case .vertical: return "arrow.up.arrow.down"
        case .pagedLTR: return "arrow.right.square"
        case .pagedRTL: return "arrow.left.square"
        }
    }
}

// MARK: - Page retries

/// How a reader page that fails to load tries again by itself before it shows the error and
/// its retry button: a CDN's hiccup or a dropped request used to leave a page broken
/// ("Page 10 failed to load") until it was tapped.
enum ReaderPageRetry {
    /// The waits before each further try, in seconds: three more after the first.
    static let delays: [Double] = [1, 2, 4]

    static func delay(afterFailure failures: Int) -> Double? {
        delays.indices.contains(failures - 1) ? delays[failures - 1] : nil
    }
}

// MARK: - Tap zones

/// What a tap on the reader does, by where it lands: the outer thirds scroll (vertical) or
/// turn the page (paged), the middle shows and hides the controls.
///
/// Forward is on the right for vertical and left-to-right reading, on the left for right to
/// left. The reverse setting (vertical mode only) swaps the sides, the page slider and the
/// chapter buttons, tap zones or not; reversed in a paged mode, a forward turn looked like going
/// back.
enum ReaderTapZone: Equatable {
    case back, forward, middle

    static let enabledKey = "readerTapZones"
    static let reversedKey = "readerTapZonesReversed"
    /// How far a tap scrolls the vertical strip, as a share of the screen's height.
    static let scrollFraction: CGFloat = 0.4

    /// Whether the right side moves on through the chapter.
    static func rightIsForward(mode: MangaReadingMode, reversed: Bool) -> Bool {
        (mode != .pagedRTL) != reversed
    }

    /// Whether the reverse setting is in force: it's on, in vertical mode.
    static func reverses(mode: MangaReadingMode, reversed: Bool) -> Bool {
        reversed && mode == .vertical
    }

    /// `x` runs from 0 at the left edge to 1 at the right.
    static func zone(atX x: CGFloat, mode: MangaReadingMode, enabled: Bool, reversed: Bool) -> ReaderTapZone {
        guard enabled, x < 1.0 / 3 || x > 2.0 / 3 else { return .middle }
        let flipped = reverses(mode: mode, reversed: reversed)
        return (x > 2.0 / 3) == rightIsForward(mode: mode, reversed: flipped) ? .forward : .back
    }
}

// MARK: - Liquid Glass helper

extension View {
    /// Liquid Glass on iOS 26+, frosted `.ultraThinMaterial` fallback below.
    /// `tint` gives the glass a colored wash (used for the active auto-scroll
    /// button); pass `nil` for plain glass.
    @ViewBuilder
    func readerGlass(_ shape: some Shape, tint: Color? = nil, enabled: Bool) -> some View {
        mediaGlassChrome(shape, enabled: enabled, tint: tint,
                         off: tint.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.ultraThinMaterial))
    }
}
#endif

#if os(iOS)
import Kingfisher
import SwiftUI
import UIKit

/// One page in the reader strip. In vertical mode the strip STITCHES chapters
/// (Suwatte-style): finishing a chapter scrolls seamlessly into the next, and
/// the chrome shows whichever chapter is on screen. globalIdx is the stable
/// append-only position that scroll anchoring and tracking key on.
private struct StripPage: Identifiable, Equatable {
    let chapterIdx: Int   // index into context.chapters
    let pageIdx: Int      // 0-based page within that chapter
    let url: String
    let globalIdx: Int
    var id: Int { globalIdx }
}

/// Full-screen manga reader. Vertical mode is a continuous stitched strip
/// with optional auto-scroll; paged LTR/RTL show one chapter at a time with
/// pinch zoom. Progress (chapter + page + in-page fraction) is saved
/// debounced while reading and exactly on close.
struct MangaReaderView: View {
    let context: ReaderContext

    @Environment(\.dismiss) private var dismiss
    @AppStorage("mangaReadingMode") private var modeRaw = MangaReadingMode.vertical.rawValue

    // Strip + chapter state
    @State private var strip: [StripPage] = []
    @State private var chapterPageCounts: [Int: Int] = [:]
    @State private var displayedChapterIndex: Int
    @State private var isLoading = true
    @State private var loadError: String?

    // Position state (currentPage is the GLOBAL strip index; in paged mode
    // it doubles as the TabView selection via stable per-page tags)
    @State private var currentPage = 0
    @State private var pendingResume: Int?
    @State private var pendingResumeFraction: Double
    @State private var chromeVisible = true

    // Vertical infrastructure
    @State private var verticalProxy: ScrollViewProxy?
    /// Bumped by each start of the resume settle loop, so a newer start retires an older one
    /// rather than both steering the scroll.
    @State private var settleRun = 0
    /// The chapter and page on screen when a new reading mode was picked, taken before the switch: the
    /// vertical strip renders the moment the mode changes, and its tracker reports page 0 before
    /// the change handler runs — so a paged reader on page 3 reopened vertical at the top.
    @State private var pageAtModeSwitch: (chapter: Int, page: Int)?
    @State private var verticalScrollView: UIScrollView?
    /// Non-nil while a resume settles BEHIND the spinner. Gates the tracker
    /// so the initial top-of-list layout can't overwrite the saved position.
    @State private var verticalResumeTarget: Int?
    @State private var verticalResumeFraction: Double = 0
    @State private var visibleVerticalPage = 0
    /// True while the resume offset settles — the strip is hidden (opacity 0,
    /// not hit-testable) so no adjustment is ever visible.
    @State private var isSettling = false

    /// Latest page frames + the pixel-exact save anchor (page under the
    /// viewport top + fraction into it). Reference type on purpose: mutating
    /// it every scroll frame must not invalidate the view.
    private final class GeomStore {
        var geoms: [Int: ReaderPageGeom] = [:]
        var topPage = 0
        var topFraction: Double = 0
        /// The width the pages were last laid out at. A change is a rotation (or an iPad
        /// resize): every page's height scales with it, so the scroll offset in points lands
        /// on a different page — the reader has to re-anchor to where it was.
        var layoutWidth: CGFloat = 0
        /// Real laid-out height per page, keyed by "<url>@<width>".
        ///
        /// A page that hasn't decoded yet falls back to a fixed 2:3 placeholder, but real
        /// pages vary and webtoon strips run far taller. Scrolling *down* that mismatch is
        /// invisible — the correction happens below the viewport. Scrolling back *up*,
        /// LazyVStack re-creates the pages above you, each briefly claiming 2:3 before
        /// snapping to its true height, and every one of those corrections moves the content
        /// you're anchored to: the reader appears to teleport between pages. Remembering the
        /// measured height lets a re-created page reserve the right space immediately.
        var heights: [String: CGFloat] = [:]

        static func heightKey(_ url: String, width: CGFloat) -> String {
            "\(url)@\(Int(width.rounded()))"
        }
    }
    @State private var geomStore = GeomStore()

    // Auto-scroll (vertical mode)
    @State private var autoScroller = ReaderAutoScroller()
    @State private var isAutoScrolling = false
    @AppStorage("mangaAutoScrollSpeed") private var autoScrollSpeed = 120.0
    @AppStorage("readerLiquidGlass") private var readerLiquidGlass = true
    @AppStorage(DetailLayoutSetting.newReaderKey) private var newReader = true
    /// The cover's colours, for the new design's controls.
    @State private var artworkTint = ArtworkTint.neutral
    /// The page a finger is at on the new design's page line; nil while none is.
    @State private var draggedPage: Int?
    @State private var showsChapters = false
    /// Apple Books' page curl for the paged modes; off, pages slide.
    @AppStorage("readerPageCurl") private var pageCurl = true
    @AppStorage(ReaderTapZone.enabledKey) private var tapZones = true
    @AppStorage(ReaderTapZone.reversedKey) private var tapZonesReversed = false
    // Live speed range (pt/s): top is ~6.7× the old "Turbo" preset (120).
    private static let autoScrollSpeedRange: ClosedRange<Double> = 20...800

    // Next-chapter prefetch / stitching
    @State private var prefetchedHref: String?
    @State private var prefetchedPages: [String]?
    @State private var prefetchTask: Task<Void, Never>?

    // In-chapter page prefetch: warm a sliding window of upcoming pages so they
    // decode into cache before scrolling into view. warmedPages dedupes so each
    // advance only kicks off the single newly-entered page (after the initial
    // burst), giving a steady read-ahead pipeline instead of cold on-demand loads.
    @State private var warmedPages: Set<Int> = []
    private static let prefetchAhead = 8
    private static let prefetchBehind = 1

    // Pinch-to-zoom (vertical mode). Purely a visual magnification (scaleEffect)
    // anchored where you pinch — the scroll position is never touched, so a
    // pinch zooms in place and never scrolls. Clamped to ≥ 1 so pages never
    // shrink below fit-width. pinchStartScale compounds zoom across pinches.
    @State private var zoomScale: CGFloat = 1
    @State private var pinching = false
    @State private var pinchStartScale: CGFloat = 1
    @State private var pinchAnchor: UnitPoint = .center
    /// Sideways offset while zoomed, in points. Zero at fit-to-width.
    @State private var horizontalPan: CGFloat = 0
    /// Pan at the moment the current drag began, so a drag is applied as a delta.
    @State private var panStart: CGFloat = 0
    @State private var isPanning = false
    /// Drives the sideways pan from UIKit, alongside the scroll view's own pan.
    @State private var zoomPan = ReaderZoomPan()
    /// The strip's taps, from UIKit, told from double taps sooner than SwiftUI does.
    @State private var readerTaps = ReaderTaps()
    private static let maxZoom: CGFloat = 3
    /// What a double-tap zooms to, the same as the paged modes.
    private static let doubleTapZoom: CGFloat = 2.5

    // Debounced progress saving (a synchronous save on every page crossing
    // caused visible hitches while scrolling)
    @State private var saveTask: Task<Void, Never>?

    init(context: ReaderContext) {
        self.context = context
        // `count - 1` is -1 for an empty chapter list, which would make every
        // `context.chapters[displayedChapterIndex]` below a negative-index crash. Clamp to 0 and
        // let loadChapter surface the empty case as an error state instead.
        _displayedChapterIndex = State(initialValue: min(max(context.chapterIndex, 0), max(context.chapters.count - 1, 0)))
        _pendingResume = State(initialValue: context.resumePage)
        _pendingResumeFraction = State(initialValue: context.resumeFraction ?? 0)
    }

    private var mode: MangaReadingMode { MangaReadingMode(rawValue: modeRaw) ?? .vertical }
    /// The iPhone's new design: slim bars, the page left uncovered between them.
    private var usesNewDesign: Bool { newReader && DetailLayoutSetting.isPhone }
    private var isRTL: Bool { mode == .pagedRTL }
    /// Reversed (vertical only): the tap sides, the slider and the chapter buttons all flip.
    private var controlsReversed: Bool {
        ReaderTapZone.reverses(mode: mode, reversed: tapZonesReversed)
    }
    /// The page slider fills from the side the taps move back toward.
    private var sliderRunsRightToLeft: Bool {
        !ReaderTapZone.rightIsForward(mode: mode, reversed: controlsReversed)
    }

    private var displayedChapter: MangaChapter? { context.chapters[safe: displayedChapterIndex] }

    /// The manga and chapter open, as the Discord status.
    private func showOnDiscord() {
        DiscordPresence.shared.updateManga(title: context.mangaTitle, chapter: displayedChapter?.displayName,
                                           volume: nil, coverURL: context.coverImage)
    }
    private var hasNextChapter: Bool { displayedChapterIndex + 1 < context.chapters.count }
    private var hasPrevChapter: Bool { displayedChapterIndex > 0 }

    /// Page position within the DISPLAYED chapter — never a combined count.
    private var pageInChapter: Int { strip[safe: currentPage]?.pageIdx ?? 0 }
    private var displayedChapterPageCount: Int { chapterPageCounts[displayedChapterIndex] ?? max(strip.count, 1) }
    private var displayedChapterStripStart: Int {
        strip.firstIndex(where: { $0.chapterIdx == displayedChapterIndex }) ?? 0
    }

    /// The chapter after the last one in the strip, if any (vertical stitching).
    private var nextUnstitchedChapter: Int? {
        guard let last = strip.last else { return nil }
        let next = last.chapterIdx + 1
        return next < context.chapters.count ? next : nil
    }

    /// Source-site origin (NOT the image host) — manga CDNs hotlink-protect
    /// against the site that embeds them.
    private var referer: String {
        guard let url = URL(string: context.mangaHref),
              let scheme = url.scheme, let host = url.host else { return "" }
        return "\(scheme)://\(host)/"
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if isLoading {
                ProgressView().tint(.white)
            } else if let loadError {
                errorView(loadError)
            } else {
                readerContent
                    .opacity(isSettling ? 0 : 1)
                if isSettling {
                    ProgressView().tint(.white)
                }
            }

            // Fallback for when stitching couldn't run (prefetch failed) and
            // for paged mode; stitched vertical reading never needs it.
            if !isLoading, loadError == nil, !strip.isEmpty,
               currentPage >= strip.count - 1, nextUnstitchedChapter != nil {
                nextChapterPill
            }

            chrome
        }
        // The reader is a full-screen cover, above the app's own toast overlay.
        .overlay(alignment: .bottom) {
            ToastView()
                .allowsHitTesting(false)
        }
        .statusBar(hidden: !chromeVisible)
        .sheet(isPresented: $showsChapters) {
            ReaderChapterList(chapters: context.chapters, current: displayedChapterIndex) { goToChapter($0) }
        }
        .task { await loadChapter(displayedChapterIndex) }
        .onChangeOf(currentPage) { page in
            updateDisplayedChapter(for: page)
            scheduleSave()
            prepareUpcomingChapter()
            warmUpcomingPages(around: page)
        }
        .onChangeOf(modeRaw) { _ in
            // Mode switch: rebuild the strip for the displayed chapter at the
            // current page (stitched context doesn't translate to paged).
            stopAutoScroll()
            verticalResumeTarget = nil
            isSettling = false
            let chapterIdx = pageAtModeSwitch?.chapter ?? displayedChapterIndex
            pendingResume = pageAtModeSwitch?.page ?? pageInChapter
            pageAtModeSwitch = nil
            pendingResumeFraction = 0
            Task { await loadChapter(chapterIdx) }
        }
        .onChangeOf(autoScrollSpeed) { newSpeed in
            autoScroller.pointsPerSecond = newSpeed
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            // Saves are debounced by 1.2s, and a swipe-away kill runs neither onDisappear nor
            // applicationWillTerminate — so leaving the app right after a page turn dropped that
            // page. This is the last reliable signal before that, same as the player's handler.
            saveTask?.cancel()
            performSave()
        }
        .onAppear {
            showOnDiscord()
            // Reading session: keep the screen awake until the reader closes.
            UIApplication.shared.isIdleTimerDisabled = true
            // The reader turns with the phone, as the player does, unless Settings → Reader →
            // Portrait Only says not to; the rest of the iPhone app stays portrait.
            if !UserDefaults.standard.bool(forKey: "readerPortraitOnly") {
                PlayerPresenter.shared.updateOrientationLock(.allButUpsideDown)
            }
        }
        .onChangeOf(displayedChapterIndex) { showOnDiscord() }
        .onDisappear {
            DiscordPresence.shared.clear()
            UIApplication.shared.isIdleTimerDisabled = false
            PlayerPresenter.shared.resetToAppOrientation(shouldRotate: true)
            saveTask?.cancel()
            performSave()
            verticalResumeTarget = nil   // stop a pending settle loop
            isSettling = false
            stopAutoScroll()
            prefetchTask?.cancel()
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var readerContent: some View {
        if mode == .vertical {
            verticalReader
        } else {
            pagedReader
                // Recreate only on MODE (or curl) change — chapter boundaries are
                // crossed by swiping within the same stitched pager.
                .id("\(mode.rawValue)-\(pageCurl)")
        }
    }

    private var verticalReader: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(strip) { item in
                        ReaderPageView(
                            urlString: item.url,
                            referer: referer,
                            pageNumber: item.pageIdx + 1,
                            knownHeight: geomStore.heights[
                                GeomStore.heightKey(item.url, width: UIScreen.main.bounds.width)]
                        )
                            .id(item.globalIdx)
                            .background(
                                GeometryReader { geo in
                                    Color.clear.preference(
                                        key: ReaderPageFrameKey.self,
                                        value: [item.globalIdx: ReaderPageGeom(
                                            minY: geo.frame(in: .named("readerScroll")).minY,
                                            height: geo.size.height,
                                            width: geo.size.width)]
                                    )
                                }
                            )
                    }
                }
                .background(ScrollViewGrabber { scrollView in
                    if verticalScrollView !== scrollView { verticalScrollView = scrollView }
                    zoomPan.attach(to: scrollView)
                    readerTaps.attach(to: scrollView)
                })
            }
            .softScrollEdges()
            .modifier(PinchToZoom(
                zoomScale: $zoomScale, anchor: $pinchAnchor,
                pinching: $pinching, startScale: $pinchStartScale, maxZoom: Self.maxZoom))
            .coordinateSpace(name: "readerScroll")
            .onPreferenceChange(ReaderPageFrameKey.self) { frames in
                if let width = frames.values.first(where: { $0.width > 1 })?.width {
                    let previous = geomStore.layoutWidth
                    geomStore.layoutWidth = width
                    if previous > 1, abs(width - previous) > 1, verticalResumeTarget == nil, !strip.isEmpty {
                        // Rotated: go back to the page under the top edge, the same distance into
                        // it, as it was before the width changed. The anchor isn't updated from
                        // this pass — its frames are already the new layout's.
                        verticalResumeFraction = geomStore.topFraction
                        verticalResumeTarget = geomStore.topPage
                        geomStore.geoms = frames
                        DispatchQueue.main.async { startVerticalResume() }
                        return
                    }
                }
                geomStore.geoms = frames
                for (idx, geom) in frames where geom.height > 1 && geom.width > 1 {
                    guard let url = strip[safe: idx]?.url else { continue }
                    geomStore.heights[GeomStore.heightKey(url, width: geom.width)] = geom.height
                }
                // Pixel-exact save anchor: the page under the viewport's TOP
                // edge and how far into it the top sits. (The display page
                // below uses a mid-screen rule, which can be one panel ahead
                // for short panels — never use it for saving position.)
                if let top = frames.first(where: { $0.value.minY <= 0 && $0.value.minY + $0.value.height > 0 }) {
                    geomStore.topPage = top.key
                    geomStore.topFraction = ReaderPageMapping.inPageFraction(minY: top.value.minY, height: top.value.height)
                }
                // Current page = the last page whose top edge is above mid-screen.
                let mid = UIScreen.main.bounds.height * 0.5
                guard let page = frames.filter({ $0.value.minY <= mid }).max(by: { $0.value.minY < $1.value.minY })?.key else { return }
                // While a resume scroll is settling the tracker must not win:
                // the first layout pass always reports page 0, which would
                // reset currentPage and overwrite the saved position.
                if visibleVerticalPage != page { visibleVerticalPage = page }
                if verticalResumeTarget == nil, currentPage != page {
                    currentPage = page   // onChangeOf(currentPage) does the rest
                }
            }
            .onAppear {
                readerTaps.onTap = handleTap(atX:)
                readerTaps.onDoubleTap = toggleDoubleTapZoom(at:)
            }
            .onDisappear { readerTaps.cancel() }
            .onAppear {
                verticalProxy = proxy
                startVerticalResume()
            }
            // Pure visual magnification anchored at the pinch point — the scroll
            // position is never touched, so pinching zooms in place and never
            // scrolls. Overflow past the screen edges is clipped by the window.
            .scaleEffect(zoomScale, anchor: pinchAnchor)
            // Zoomed in, the parts of a page that overflow the screen sideways were
            // unreachable: the ScrollView moves vertically and nothing moved horizontally,
            // so magnifying a wide panel just cropped it. Drag to pan across it. Vertical
            // movement stays with the ScrollView, which already does it well.
            .offset(x: horizontalPan)
            .onAppear { zoomPan.onPan = handleZoomPan }
            .onChangeOf(zoomScale) { scale in
                zoomPan.isZoomed = scale > 1
                // Back to fit — recentre, and clamp if the new scale exposes less slack.
                withAnimation(.easeOut(duration: 0.2)) {
                    horizontalPan = scale <= 1 ? 0 : clampedPan(horizontalPan, at: scale)
                }
            }
            // Last, so the magnification measures its anchor against the full-screen frame
            // that the pinch and the double-tap report their points in. With the scale outside
            // it, the anchor was taken against the safe-area frame instead, and a zoom landed
            // above the spot you touched.
            .ignoresSafeArea()
        }
    }

    @ViewBuilder
    private var pagedReader: some View {
        if pageCurl {
            // Reading order both ways; right to left moves the spine, not the pages.
            PageCurlPager(pageIDs: strip.map(\.globalIdx), current: $currentPage, rightToLeft: isRTL) { id, onZoomChange in
                curlPage(id, onZoomChange: onZoomChange)
            }
            .ignoresSafeArea()
        } else {
            slidingPager
        }
    }

    @ViewBuilder
    private func curlPage(_ id: Int, onZoomChange: @escaping (CGFloat) -> Void) -> some View {
        if let item = strip.first(where: { $0.globalIdx == id }) {
            ZoomableContainer(onSingleTapAt: handleTap(atX:), onZoomChange: onZoomChange) {
                ReaderPageView(urlString: item.url, referer: referer, pageNumber: item.pageIdx + 1)
            }
        }
    }

    private var slidingPager: some View {
        // Stable tags (globalIdx) + reversed data order for RTL: appending a
        // stitched chapter never shifts existing pages' identity, so the
        // current page holds still while the strip grows in either direction.
        let displayOrder = isRTL ? Array(strip.reversed()) : strip
        return TabView(selection: $currentPage) {
            ForEach(displayOrder) { item in
                ZoomableContainer(onSingleTapAt: handleTap(atX:)) {
                    ReaderPageView(urlString: item.url, referer: referer, pageNumber: item.pageIdx + 1)
                }
                .tag(item.globalIdx)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .ignoresSafeArea()
    }

    // MARK: - Chrome

    private var chrome: some View {
        VStack(spacing: 0) {
            if chromeVisible {
                Group {
                    if usesNewDesign { slimTopBar } else { topBar }
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            Spacer()
            if chromeVisible, !isLoading, loadError == nil, !strip.isEmpty {
                Group {
                    if usesNewDesign { slimBottomBar } else { bottomBar }
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if isAutoScrolling, mode == .vertical {
                // Chrome hidden but still auto-scrolling: the pause control must
                // never disappear mid-scroll. Same right-side glass button as in
                // the bar, snapped in with no appear/disappear animation.
                HStack {
                    Spacer()
                    Button { toggleAutoScroll() } label: {
                        IconView("pause.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.black)
                            .frame(width: 46, height: 46)
                            .readerGlass(Circle(), tint: usesNewDesign ? artworkTint.accent : .white, enabled: readerLiquidGlass)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 40)
                .transition(.identity)
            }
        }
        // The glass is the whole button, as in the player. A system-styled button drew its own
        // platter around it under the iOS 27 SDK: a second, lighter bubble ringing each control.
        .buttonStyle(.plain)
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button(action: close) {
                IconView("xmark")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 46, height: 46)
                    .readerGlass(Circle(), enabled: readerLiquidGlass)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(context.mangaTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                // Always the chapter ON SCREEN — scrolling back into the
                // previous chapter flips this back too.
                Text(displayedChapter?.displayName ?? "")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
            }

            Spacer()

            Menu {
                readerMenu
            } label: {
                IconView("book")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 46, height: 46)
                    .readerGlass(Circle(), enabled: readerLiquidGlass)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 20)
        .background(
            LinearGradient(colors: [.black.opacity(0.7), .clear],
                           startPoint: .top, endPoint: .bottom)
        )
    }

    private func close() {
        saveTask?.cancel()
        performSave()
        // Upright before leaving, so the screen underneath never shows sideways.
        PlayerPresenter.shared.resetToAppOrientation(shouldRotate: true)
        dismiss()
    }

    @ViewBuilder private var readerMenu: some View {
        Picker("reader.reading_mode", selection: Binding(
            get: { modeRaw },
            set: { newMode in
                guard newMode != modeRaw else { return }
                pageAtModeSwitch = (displayedChapterIndex, pageInChapter)
                modeRaw = newMode
            })) {
            ForEach(MangaReadingMode.allCases) { m in
                Label(m.label, icon: m.icon).tag(m.rawValue)
            }
        }
        Toggle(isOn: $pageCurl) {
            Label("reader.page_curl", icon: "book.pages")
        }
        .disabled(mode == .vertical)
        Section {
            Toggle(isOn: $tapZones) {
                Label(mode == .vertical ? String(localized: "reader.tap_sides_to_scroll") : String(localized: "reader.tap_sides_to_turn"), icon: "hand.tap")
            }
            Toggle(isOn: $tapZonesReversed) {
                Label("reader.reverse_direction", icon: "arrow.left.arrow.right")
            }
            .disabled(mode != .vertical)
        }
    }

    // MARK: New design

    private var slimTopBar: some View {
        HStack(spacing: 12) {
            Button(action: close) {
                IconView("chevron.left")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .readerGlass(Circle(), enabled: readerLiquidGlass)
            }
            .accessibilityLabel("profile.close")

            VStack(alignment: .leading, spacing: 1) {
                Text(context.mangaTitle)
                    .font(.system(size: 17, weight: .heavy))
                    .foregroundStyle(.white)
                Text(displayedChapter?.displayName ?? "")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(artworkTint.accent)
            }
            .lineLimit(1)
            .shadow(color: .black.opacity(0.5), radius: 4)
            .accessibilityElement(children: .combine)

            Spacer(minLength: 0)

            HStack(spacing: 4) {
                Button { showsChapters = true } label: { slimBarIcon("list.bullet") }
                    .accessibilityLabel("detail.chapters_menu")
                Menu {
                    readerMenu
                } label: {
                    slimBarIcon("ellipsis")
                }
                .accessibilityLabel("reader.reader_settings")
            }
            .padding(.horizontal, 6)
            .readerGlass(Capsule(), enabled: readerLiquidGlass)
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 24)
        .background {
            LinearGradient(colors: [.black.opacity(0.8), .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
        .background {
            // The cover, never seen: read for its colours.
            CachedAsyncImage(urlString: context.coverImage, onLoad: { image in
                guard let cgImage = image.cgImage, let found = ArtworkTint(cgImage: cgImage) else { return }
                withAnimation(.easeInOut(duration: 0.3)) { artworkTint = found }
            })
            .frame(width: 1, height: 1)
            .opacity(0)
            .accessibilityHidden(true)
        }
    }

    private func slimBarIcon(_ icon: String) -> some View {
        IconView(icon)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 42, height: 44)
            .contentShape(Rectangle())
    }

    private var slimBottomBar: some View {
        let pages = displayedChapterPages
        return VStack(spacing: 0) {
            if let draggedPage {
                ReaderPageStrip(pages: pages, page: draggedPage, runsRightToLeft: sliderRunsRightToLeft,
                                referer: referer, accent: artworkTint.accent)
                    .padding(.bottom, 6)
                    .transition(.opacity)
            }

            if mode == .vertical {
                HStack(spacing: 10) {
                    if isAutoScrolling {
                        IconView("tortoise.fill")
                        Slider(value: $autoScrollSpeed, in: Self.autoScrollSpeedRange)
                            .tint(.white)
                        IconView("hare.fill")
                    } else {
                        Spacer()
                    }
                    Button { toggleAutoScroll() } label: {
                        IconView(isAutoScrolling ? "pause.fill" : "play.fill")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(artworkTint.onAccent)
                            .frame(width: 50, height: 50)
                            .background(artworkTint.accent, in: Circle())
                    }
                    .accessibilityLabel(isAutoScrolling ? String(localized: "reader.stop_auto_scroll") : String(localized: "reader.auto_scroll"))
                    .padding(.leading, 6)
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white.opacity(0.8))
            }

            HStack(spacing: 6) {
                slimChapterButton(previous: !controlsReversed)
                if pages.count > 1 {
                    ReaderPageLine(pages: pages, page: pageInChapter, runsRightToLeft: sliderRunsRightToLeft,
                                   referer: referer, accent: artworkTint.accent, draggedPage: $draggedPage,
                                   onPick: { jump(toChapterPage: $0) })
                } else {
                    Spacer()
                }
                slimChapterButton(previous: controlsReversed)
            }

            // Per-chapter position, never a combined-strip count.
            Text("reader.page_of \((draggedPage ?? pageInChapter) + 1) \(displayedChapterPageCount)")
                .font(.system(size: 14, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.9))
                .accessibilityHidden(pages.count > 1)
        }
        .padding(.horizontal, 16)
        .padding(.top, 44)
        .padding(.bottom, 10)
        .background {
            // Dark by the first row: in scroll mode the pages under it are often white.
            LinearGradient(stops: [.init(color: .black.opacity(0), location: 0), .init(color: .black.opacity(0.6), location: 0.28),
                                   .init(color: .black.opacity(0.9), location: 1)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
        .animation(.easeOut(duration: 0.2), value: draggedPage == nil)
        .animation(.easeOut(duration: 0.2), value: isAutoScrolling)
    }

    /// The images of the chapter on screen, in reading order.
    private var displayedChapterPages: [String] {
        strip.filter { $0.chapterIdx == displayedChapterIndex }.map(\.url)
    }

    private func slimChapterButton(previous: Bool) -> some View {
        let enabled = previous ? hasPrevChapter : hasNextChapter
        return Button { goToChapter(displayedChapterIndex + (previous ? -1 : 1)) } label: {
            IconView(previous ? "backward.end.fill" : "forward.end.fill")
                .font(.system(size: 18, weight: .semibold))
                .scaleEffect(x: controlsReversed ? -1 : 1, y: 1)
                .foregroundStyle(.white.opacity(enabled ? 1 : 0.3))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .disabled(!enabled)
        .accessibilityLabel(previous ? String(localized: "reader.previous_chapter") : String(localized: "reader.next_chapter"))
    }

    // MARK: Old design

    private var bottomBar: some View {
        VStack(spacing: 8) {
            if isAutoScrolling {
                // Full-width live speed control sitting above the whole control
                // cluster. Dragging feeds autoScrollSpeed, which onChangeOf
                // pushes straight into the running scroller — no stopping.
                HStack(spacing: 10) {
                    IconView("tortoise.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.7))
                    Slider(value: $autoScrollSpeed, in: Self.autoScrollSpeedRange)
                        .tint(.white)
                    IconView("hare.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .readerGlass(Capsule(), enabled: readerLiquidGlass)
                .padding(.bottom, 4)
                .transition(
                    .move(edge: .bottom)
                        .combined(with: .opacity)
                        .combined(with: .scale(scale: 0.92, anchor: .bottom))
                )
            }

            HStack(spacing: 14) {
                // Reversed, the next chapter's button is on the left, where the taps go on.
                chapterButton(previous: !controlsReversed)

                if displayedChapterPageCount > 1 {
                    Slider(
                        value: Binding(
                            get: { Double(pageInChapter) },
                            set: { scrub(toChapterPage: Int($0.rounded())) }
                        ),
                        in: 0...Double(max(displayedChapterPageCount - 1, 1)),
                        step: 1
                    )
                    .tint(.white)
                    // In right-to-left mode page 1 is on the right, so a slider that fills
                    // left-to-right runs backwards against the pages it controls; reversed tap
                    // sides flip it too, so it fills the way a tap moves. Mirrored rather than
                    // given a right-to-left layout direction: under the iOS 27 SDK that moved
                    // the thumb but left the fill on the left.
                    .scaleEffect(x: sliderRunsRightToLeft ? -1 : 1, y: 1)
                } else {
                    Spacer()
                }

                chapterButton(previous: controlsReversed)

                // Auto-scroll toggle lives on the right, always present in the bar
                // (vertical mode); it hides with the chrome, not on its own.
                if mode == .vertical {
                    Button { toggleAutoScroll() } label: {
                        IconView(isAutoScrolling ? "pause.fill" : "play.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(isAutoScrolling ? .black : .white)
                            .frame(width: 46, height: 46)
                            .readerGlass(Circle(), tint: isAutoScrolling ? .white : nil, enabled: readerLiquidGlass)
                    }
                }
            }

            // Per-chapter position, never a combined-strip count.
            Text("\(pageInChapter + 1) / \(displayedChapterPageCount)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.85))
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .padding(.bottom, 24)
        .background(
            LinearGradient(colors: [.clear, .black.opacity(0.7)],
                           startPoint: .top, endPoint: .bottom)
        )
        .animation(.spring(response: 0.38, dampingFraction: 0.78), value: isAutoScrolling)
    }

    /// Previous or next chapter. Reversed, the arrows are mirrored to point the way the slider
    /// and the taps run.
    private func chapterButton(previous: Bool) -> some View {
        let enabled = previous ? hasPrevChapter : hasNextChapter
        return Button { goToChapter(displayedChapterIndex + (previous ? -1 : 1)) } label: {
            IconView(previous ? "backward.end.fill" : "forward.end.fill")
                .font(.system(size: 17, weight: .semibold))
                .scaleEffect(x: controlsReversed ? -1 : 1, y: 1)
                .foregroundStyle(.white.opacity(enabled ? 1 : 0.3))
                .frame(width: 46, height: 46)
                .readerGlass(Circle(), enabled: readerLiquidGlass)
        }
        .disabled(!enabled)
    }

    private var nextChapterPill: some View {
        VStack {
            Spacer()
            Button { goToChapter(displayedChapterIndex + 1) } label: {
                Label("reader.next_chapter", icon: "arrow.right")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .readerGlass(Capsule(), enabled: readerLiquidGlass)
            }
            .buttonStyle(.plain)
            .padding(.bottom, chromeVisible ? (usesNewDesign && mode == .vertical ? 150 : 118) : 40)
        }
    }

    private func errorView(_ message: String) -> some View {
        VStack(spacing: 12) {
            IconView("exclamationmark.triangle")
                .font(.title)
                .foregroundStyle(.white.opacity(0.8))
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.8))
                .multilineTextAlignment(.center)
            Button("common.retry") {
                let chapterIdx = displayedChapterIndex
                Task { await loadChapter(chapterIdx) }
            }
            .buttonStyle(.borderedProminent)
            .tint(.white.opacity(0.25))
        }
        .padding(24)
    }

    // MARK: - Loading & chapter navigation

    /// Full strip (re)build starting at `idx`. Used for the initial open and
    /// explicit navigation (prev/next buttons, retry, mode switch) — never
    /// for the seamless stitched transition, which appends instead.
    @MainActor
    private func loadChapter(_ idx: Int) async {
        // A manga whose chapter list came back empty (module returned nothing, stale Continue
        // Reading entry) used to reach `context.chapters[-1]` and crash the app.
        guard !context.chapters.isEmpty else {
            strip = []
            loadError = String(localized: "common.no_chapters_found")
            isLoading = false
            return
        }
        let clamped = min(max(idx, 0), context.chapters.count - 1)
        isLoading = true
        loadError = nil
        strip = []
        chapterPageCounts = [:]
        warmedPages = []
        currentPage = 0
        displayedChapterIndex = clamped
        geomStore.geoms = [:]
        geomStore.topPage = 0
        geomStore.topFraction = 0
        do {
            let target = context.chapters[clamped]
            let result: [String]
            if let local = MangaDownloadManager.shared.localPages(forChapterHref: target.href) {
                result = local
            } else if prefetchedHref == target.href, let cached = prefetchedPages, !cached.isEmpty {
                result = cached
            } else {
                result = try await CloudflareBypassManager.shared.pastWall { try await JSEngine.shared.mangaImages(url: target.href) }
            }
            if result.isEmpty {
                loadError = String(localized: "reader.no_pages_found")
            } else {
                strip = result.enumerated().map {
                    StripPage(chapterIdx: clamped, pageIdx: $0.offset, url: $0.element, globalIdx: $0.offset)
                }
                chapterPageCounts[clamped] = result.count
                let resume = min(max(pendingResume ?? 0, 0), result.count - 1)
                let fraction = pendingResumeFraction
                pendingResume = nil
                pendingResumeFraction = 0
                currentPage = resume
                verticalResumeFraction = fraction
                let wantsResume = resume > 0 || fraction > 0.001
                verticalResumeTarget = wantsResume ? resume : nil
                // Settle behind the spinner so no offset adjustment is visible.
                // The strip hierarchy is recreated after loading, so
                // verticalReader.onAppear kicks the settle loop.
                isSettling = wantsResume && mode == .vertical
                // THE BUG: the settle loop was started only by verticalReader's onAppear. Pages
                // already on hand (downloaded, prefetched) load without suspending, so the
                // spinner never rendered, the vertical strip was never re-created, onAppear
                // never fired — and switching from paged to vertical sat on the spinner forever.
                if isSettling {
                    DispatchQueue.main.async { startVerticalResume() }
                }
                // Auto-fetch the upcoming chapter right away (vertical) so
                // forward navigation is instant and stays scroll-back-able.
                prepareUpcomingChapter()
                // Warm the first window immediately — onChangeOf(currentPage)
                // won't fire when resuming at page 0.
                warmUpcomingPages(around: resume)
            }
        } catch {
            loadError = error.localizedDescription
        }
        isLoading = false
    }

    /// Single chokepoint for "chapter finished": records local read state and
    /// always records chapter progress into My Library (via the coordinator),
    /// pushing to AniList/MAL too when the manga is linked + logged in.
    private func markRead(chapterIdx: Int) {
        guard context.chapters.indices.contains(chapterIdx) else { return }
        let chapter = context.chapters[chapterIdx]
        MangaProgressManager.shared.markChapterRead(
            mangaHref: context.mangaHref, chapterHref: chapter.href)
        Task {
            await MangaTrackingCoordinator.shared.record(
                match: context.match, mangaHref: context.mangaHref, moduleId: context.moduleId,
                chapterNumber: chapter.number,
                title: context.mangaTitle, coverImage: context.coverImage)
        }
    }

    private func jumpToChapter(_ idx: Int) {
        guard context.chapters.indices.contains(idx) else { return }
        if idx > displayedChapterIndex {
            markRead(chapterIdx: displayedChapterIndex)
        }
        stopAutoScroll()
        saveTask?.cancel()
        pendingResume = nil
        pendingResumeFraction = 0
        Task { await loadChapter(idx) }
    }

    /// Called by the tracker when scrolling crosses a chapter boundary in the
    /// stitched strip. Forward: the previous chapter was finished — mark it
    /// read. Backward: just show the earlier chapter's identity again.
    private func updateDisplayedChapter(for globalIdx: Int) {
        guard let item = strip[safe: globalIdx], item.chapterIdx != displayedChapterIndex else { return }
        if item.chapterIdx > displayedChapterIndex {
            for idx in displayedChapterIndex..<item.chapterIdx {
                markRead(chapterIdx: idx)
            }
        }
        displayedChapterIndex = item.chapterIdx
        // Entered a new chapter — keep the strip one chapter ahead.
        prepareUpcomingChapter()
    }

    /// Prev/next navigation. When the target chapter is already stitched into
    /// the strip, jump within it — the rest of the strip stays reachable by
    /// scrolling/swiping, in both directions. Otherwise rebuild.
    private func goToChapter(_ target: Int) {
        guard context.chapters.indices.contains(target) else { return }
        if let start = strip.firstIndex(where: { $0.chapterIdx == target }) {
            if target > displayedChapterIndex {
                markRead(chapterIdx: displayedChapterIndex)
            }
            currentPage = strip[start].globalIdx   // paged: drives the TabView tag
            displayedChapterIndex = target
            if mode == .vertical {
                verticalProxy?.scrollTo(strip[start].globalIdx, anchor: .top)
            }
            scheduleSave()
            prepareUpcomingChapter()
        } else {
            jumpToChapter(target)
        }
    }

    // MARK: - Stitching & prefetch

    /// Keeps the strip exactly ONE chapter ahead of the reading position in
    /// EVERY mode: the upcoming chapter is fetched and APPENDED as soon as
    /// the current one opens (stable identity means the visible page never
    /// moves), so vertical scrolls and paged LTR/RTL swipes flow straight
    /// into the next chapter — and back across the boundary — seamlessly.
    /// Bounded to displayed+1 so it never chain-fetches the whole manga.
    private func prepareUpcomingChapter() {
        guard !strip.isEmpty, let nextIdx = nextUnstitchedChapter,
              nextIdx <= displayedChapterIndex + 1 else { return }
        let next = context.chapters[nextIdx]

        if let local = MangaDownloadManager.shared.localPages(forChapterHref: next.href) {
            appendChapter(nextIdx, pages: local)
            return
        }
        if prefetchedHref == next.href, let pages = prefetchedPages, !pages.isEmpty {
            appendChapter(nextIdx, pages: pages)
            return
        }
        guard prefetchTask == nil else { return }
        prefetchTask = Task {
            defer { prefetchTask = nil }
            guard let result = try? await JSEngine.shared.mangaImages(url: next.href),
                  !result.isEmpty, !Task.isCancelled else { return }
            prefetchedHref = next.href
            prefetchedPages = result
            for url in result.prefix(3) { warmImage(url) }
            // Still the strip's next chapter? (User may have jumped meanwhile.)
            if nextUnstitchedChapter == nextIdx, nextIdx <= displayedChapterIndex + 1 {
                appendChapter(nextIdx, pages: result)
            }
        }
    }

    private func appendChapter(_ chapterIdx: Int, pages: [String]) {
        guard strip.last?.chapterIdx == chapterIdx - 1,
              chapterPageCounts[chapterIdx] == nil else { return }
        let base = strip.count
        strip.append(contentsOf: pages.enumerated().map {
            StripPage(chapterIdx: chapterIdx, pageIdx: $0.offset, url: $0.element, globalIdx: base + $0.offset)
        })
        chapterPageCounts[chapterIdx] = pages.count
    }

    /// Fire-and-forget Kingfisher fetch so the image is cached before display.
    /// Uses ReaderPageView's exact pipeline so the cache keys match.
    private func warmImage(_ urlString: String) {
        guard let url = URL(string: urlString) else { return }
        KingfisherManager.shared.retrieveImage(
            with: KF.ImageResource(downloadURL: url, cacheKey: urlString),
            options: ReaderPageView.imageOptions(referer: referer, for: url)) { _ in }
    }

    /// Warm a sliding window of pages around `page` so upcoming pages are
    /// already decoded in cache when they scroll into view — the biggest lever
    /// on perceived loading speed while reading/auto-scrolling. `warmedPages`
    /// dedupes, so steady-state each advance only warms one new page ahead.
    private func warmUpcomingPages(around page: Int) {
        guard !strip.isEmpty else { return }
        let lower = max(0, page - Self.prefetchBehind)
        let upper = min(strip.count - 1, page + Self.prefetchAhead)
        guard lower <= upper else { return }
        for idx in lower...upper where warmedPages.insert(idx).inserted {
            warmImage(strip[idx].url)
        }
    }

    // MARK: - Tap zones

    /// A single tap, `x` across the screen from 0 (left) to 1 (right).
    private func handleTap(atX x: CGFloat) {
        switch ReaderTapZone.zone(atX: x, mode: mode, enabled: tapZones, reversed: tapZonesReversed) {
        case .middle:
            withAnimation(.easeInOut(duration: 0.2)) { chromeVisible.toggle() }
        case .forward:
            if mode == .vertical { tapScroll(down: true) } else { tapTurn(1) }
        case .back:
            if mode == .vertical { tapScroll(down: false) } else { tapTurn(-1) }
        }
    }

    /// Part of a screen up or down the strip; chapters stitched below carry on as in a scroll.
    private func tapScroll(down: Bool) {
        guard !isSettling, let scrollView = verticalScrollView else { return }
        let step = scrollView.bounds.height * ReaderTapZone.scrollFraction
        let maxY = max(0, scrollView.contentSize.height - scrollView.bounds.height)
        let y = min(max(scrollView.contentOffset.y + (down ? step : -step), 0), maxY)
        // Auto-scroll moves the offset every frame, which would cut an animation short.
        scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: y), animated: !isAutoScrolling)
    }

    /// A page on or back in reading order. Past the strip's last page is the next chapter, if it
    /// couldn't be stitched on; before the first stays put, as a swipe does.
    private func tapTurn(_ delta: Int) {
        guard !strip.isEmpty else { return }
        let target = currentPage + delta
        guard strip.indices.contains(target) else {
            if delta > 0, nextUnstitchedChapter != nil { goToChapter(displayedChapterIndex + 1) }
            return
        }
        if pageCurl {
            currentPage = target   // the pager curls to it
        } else {
            withAnimation(.easeInOut(duration: 0.25)) { currentPage = target }
        }
    }

    // MARK: - Zoom panning

    /// How far the content may slide sideways at `scale` before its edge comes past the
    /// screen edge. Half the overflow in each direction, so the page can be walked from one
    /// margin to the other and no further.
    ///
    /// The overflow on each side depends on where the zoom is anchored: zoomed in on the left
    /// third, most of it is on the right. Halving it both ways, as this did, kept one side of a
    /// page out of reach after any zoom that wasn't dead centre.
    private func panRange(at scale: CGFloat) -> ClosedRange<CGFloat> {
        guard scale > 1 else { return 0...0 }
        #if os(iOS)
        let width = UIScreen.main.bounds.width
        #else
        let width: CGFloat = 1_024
        #endif
        let anchorX = min(max(pinchAnchor.x, 0), 1)
        let overflow = width * (scale - 1)
        return -(1 - anchorX) * overflow ... anchorX * overflow
    }

    private func clampedPan(_ value: CGFloat, at scale: CGFloat) -> CGFloat {
        let range = panRange(at: scale)
        return min(max(value, range.lowerBound), range.upperBound)
    }

    /// Double-tap zooms in on the spot tapped and stays there while you scroll, until another
    /// double-tap brings it back to fit, from a pinched zoom too.
    private func toggleDoubleTapZoom(at location: CGPoint) {
        guard zoomScale <= 1 else {
            withAnimation(.easeInOut(duration: 0.25)) { zoomScale = 1 }
            return
        }
        // Moved at fit, where it changes nothing on screen, so the zoom grows out of the
        // tapped spot instead of sliding over to it.
        if let size = verticalScrollView?.bounds.size, size.width > 0, size.height > 0 {
            pinchAnchor = UnitPoint(x: location.x / size.width, y: location.y / size.height)
        } else {
            pinchAnchor = .center
        }
        withAnimation(.easeInOut(duration: 0.25)) { zoomScale = Self.doubleTapZoom }
    }

    /// The sideways half of a pan while zoomed; the scroll view moves the strip up and down
    /// from the same drag, so a page can be panned in any direction, as in a photo viewer.
    private func handleZoomPan(_ translationX: CGFloat, _ state: UIGestureRecognizer.State) {
        guard zoomScale > 1 else { return }
        switch state {
        case .began:
            isPanning = true
            panStart = horizontalPan
        case .changed:
            horizontalPan = clampedPan(panStart + translationX, at: zoomScale)
        default:
            isPanning = false
        }
    }

    // MARK: - Auto-scroll

    private func toggleAutoScroll() {
        if isAutoScrolling {
            stopAutoScroll()
            return
        }
        guard mode == .vertical, !isSettling, let scrollView = verticalScrollView else { return }
        autoScroller.scrollView = scrollView
        autoScroller.pointsPerSecond = autoScrollSpeed
        // Chapters stitch into the strip before the bottom is reachable, so
        // hitting the absolute end means the last chapter (or a failed
        // prefetch) — just stop.
        autoScroller.onReachedEnd = { stopAutoScroll() }
        autoScroller.start()
        isAutoScrolling = true
    }

    private func stopAutoScroll() {
        autoScroller.stop()
        isAutoScrolling = false
    }

    // MARK: - Scrubbing

    private func scrub(toChapterPage page: Int) {
        guard !strip.isEmpty else { return }
        let clampedInChapter = min(max(page, 0), displayedChapterPageCount - 1)
        let global = min(displayedChapterStripStart + clampedInChapter, strip.count - 1)
        verticalResumeTarget = nil   // user takes over — cancel any pending resume
        isSettling = false
        currentPage = global   // paged: the TabView selection tag
        if mode == .vertical {
            verticalProxy?.scrollTo(global, anchor: .top)
        }
    }

    /// The new page line's one jump, when the finger lifts. The strip dropped a single `scrollTo`
    /// to a page it hadn't laid out, which the slider's stream of them hid, so in vertical mode
    /// this lands the way a resume does.
    private func jump(toChapterPage page: Int) {
        guard mode == .vertical, !strip.isEmpty else { return scrub(toChapterPage: page) }
        let target = min(displayedChapterStripStart + page, strip.count - 1)
        if isAutoScrolling {
            // Moving on its own, the strip would never settle on the page; it goes on from there.
            autoScroller.stop()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                if isAutoScrolling { autoScroller.start() }
            }
        }
        verticalResumeFraction = 0
        verticalResumeTarget = target
        currentPage = target
        startVerticalResume()
    }

    // MARK: - Exact resume (vertical)

    /// Vertical-mode resume to the EXACT saved position. Runs entirely while
    /// the strip is hidden behind the spinner (isSettling), so no adjustment
    /// is ever visible: measure the target page, correct the offset, repeat
    /// until the error is under 3pt, then reveal already in position. After
    /// the reveal NOTHING programmatic touches the scroll — no locking, no
    /// snapping, the user's scroll is the only thing that moves the reader.
    private func startVerticalResume() {
        guard let proxy = verticalProxy, let target = verticalResumeTarget else { return }
        settleRun += 1
        performVerticalResume(proxy, target: target, attempt: 0, run: settleRun)
    }

    private func performVerticalResume(_ proxy: ScrollViewProxy, target: Int, attempt: Int, run: Int) {
        guard run == settleRun else { return }   // a newer start took over
        guard verticalResumeTarget == target else {   // cancelled (scrub/chapter/mode change)
            isSettling = false
            return
        }

        func reveal(at page: Int) {
            verticalResumeTarget = nil
            currentPage = page
            isSettling = false
            updateDisplayedChapter(for: page)
        }

        // Defensive: the hidden strip isn't hit-testable, but if a drag got
        // in before hiding, the user wins immediately.
        if let scrollView = verticalScrollView,
           scrollView.isDragging || scrollView.isDecelerating {
            reveal(at: visibleVerticalPage)
            return
        }

        // Window over (~1.2s) — reveal wherever we got to; never adjust again.
        if attempt >= 12 {
            reveal(at: target)
            return
        }

        if let geom = geomStore.geoms[target], geom.height > 0,
           let scrollView = verticalScrollView {
            let delta = ReaderPageMapping.offsetDelta(
                currentMinY: geom.minY, height: geom.height, fraction: verticalResumeFraction)
            if abs(delta) < 3, attempt >= 3 {
                // Pixel-close and layout has had a few passes to stabilize.
                reveal(at: target)
                return
            }
            if abs(delta) >= 3 {
                var y = scrollView.contentOffset.y + delta
                let maxY = max(0, scrollView.contentSize.height - scrollView.bounds.height)
                y = min(max(0, y), maxY)
                scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: y), animated: false)
            }
            currentPage = target
        } else {
            // Target not laid out yet (lazy stack) — materialize it first.
            proxy.scrollTo(target, anchor: .top)
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            performVerticalResume(proxy, target: target, attempt: attempt + 1, run: run)
        }
    }

    // MARK: - Progress saving (debounced)

    /// Saving on every page crossing hitched the scroll (JSON encode +
    /// UserDefaults + @Published fan-out on the main thread). Debounce while
    /// reading; the close/dismiss paths save immediately via performSave().
    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            performSave()
        }
    }

    private func performSave() {
        guard !strip.isEmpty else { return }
        // Pixel-exact anchor: the page under the viewport top + fraction into
        // it. While a resume is settling, keep the saved values instead of
        // transient layout. Paged mode: the page itself is the position.
        let (globalIdx, fraction): (Int, Double) = {
            if let target = verticalResumeTarget { return (target, verticalResumeFraction) }
            if mode == .vertical, !geomStore.geoms.isEmpty {
                return (geomStore.topPage, geomStore.topFraction)
            }
            return (currentPage, 0)
        }()
        guard let item = strip[safe: min(max(globalIdx, 0), strip.count - 1)],
              let chapterMeta = context.chapters[safe: item.chapterIdx] else { return }
        let total = chapterPageCounts[item.chapterIdx] ?? strip.count
        MangaProgressManager.shared.saveProgress(MangaReadingItem(
            mangaTitle: context.mangaTitle,
            mangaHref: context.mangaHref,
            coverImage: context.coverImage,
            moduleId: context.moduleId,
            chapterHref: chapterMeta.href,
            chapterName: chapterMeta.displayName,
            chapterNumber: chapterMeta.number,
            pageIndex: item.pageIdx,
            totalPages: total,
            pageFraction: fraction,
            lastReadAt: .now))
        if MangaProgressManager.reachedLastPage(pageIndex: item.pageIdx, totalPages: total) {
            markRead(chapterIdx: item.chapterIdx)
        }
    }
}

// MARK: - Safe indexing

extension Array {
    fileprivate subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

// MARK: - Auto-scroll driver

/// CADisplayLink-driven continuous scroll for vertical mode: advances the
/// content offset by pointsPerSecond every frame. While the user touches the
/// scroll view (drag/momentum) it idles and resumes when they let go.
/// Reports reaching the bottom so the reader can flip the button back.
final class ReaderAutoScroller {
    weak var scrollView: UIScrollView?
    var pointsPerSecond: Double = 40
    var onReachedEnd: (() -> Void)?

    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval = 0

    func start() {
        guard link == nil else { return }
        lastTimestamp = 0
        let displayLink = CADisplayLink(target: self, selector: #selector(tick(_:)))
        // Run at native refresh (120Hz on ProMotion) — the dt math already
        // makes the speed frame-rate independent.
        displayLink.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        displayLink.add(to: .main, forMode: .common)
        link = displayLink
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    deinit { link?.invalidate() }

    @objc private func tick(_ link: CADisplayLink) {
        guard let scrollView else { return }
        defer { lastTimestamp = link.timestamp }
        guard lastTimestamp > 0 else { return }   // first frame: establish dt baseline
        // Finger down or momentum: the user moves freely; resume after.
        if scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating { return }
        let maxY = max(0, scrollView.contentSize.height - scrollView.bounds.height)
        guard maxY > 0 else { return }
        let dt = link.timestamp - lastTimestamp
        let y = min(scrollView.contentOffset.y + CGFloat(pointsPerSecond * dt), maxY)
        scrollView.contentOffset.y = y
        if y >= maxY - 0.5 {
            onReachedEnd?()
        }
    }
}

// MARK: - Vertical page tracking

struct ReaderPageGeom: Equatable {
    let minY: CGFloat
    let height: CGFloat
    /// Layout width the height was measured at. A cached height is only valid for the width
    /// it was measured at, so rotation or an iPad split-view resize misses rather than
    /// restoring a stale height.
    var width: CGFloat = 0
}

private struct ReaderPageFrameKey: PreferenceKey {
    static var defaultValue: [Int: ReaderPageGeom] = [:]
    static func reduce(value: inout [Int: ReaderPageGeom], nextValue: () -> [Int: ReaderPageGeom]) {
        value.merge(nextValue()) { $1 }
    }
}

/// Resolves the UIScrollView backing a SwiftUI ScrollView by walking up the
/// view hierarchy from a zero-sized background view. Needed for exact-offset
/// resume: ScrollViewReader can only anchor to view ids, not pixel offsets.
/// A pan recognizer on the vertical reader's scroll view that runs together with the scroll
/// view's own. Zoomed in, the scroll view took every drag, so the SwiftUI drag that was meant
/// to move the page sideways rarely got one and a diagonal drag only ever went up or down.
/// This one reports the horizontal part of the same drag. Off at fit width.
final class ReaderZoomPan: NSObject, UIGestureRecognizerDelegate {
    var onPan: (CGFloat, UIGestureRecognizer.State) -> Void = { _, _ in }
    var isZoomed = false
    private weak var scrollView: UIScrollView?
    private var recognizer: UIPanGestureRecognizer?

    func attach(to scrollView: UIScrollView) {
        guard self.scrollView !== scrollView else { return }
        if let recognizer { recognizer.view?.removeGestureRecognizer(recognizer) }
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handle(_:)))
        pan.delegate = self
        pan.cancelsTouchesInView = false
        scrollView.addGestureRecognizer(pan)
        self.scrollView = scrollView
        recognizer = pan
    }

    @objc private func handle(_ pan: UIPanGestureRecognizer) {
        // In window points: the strip is drawn scaled, and its own views measure in unscaled ones.
        onPan(pan.translation(in: nil).x, pan.state)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool { isZoomed }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

private struct ScrollViewGrabber: UIViewRepresentable {
    let onResolve: (UIScrollView) -> Void

    func makeUIView(context: Context) -> GrabberView {
        GrabberView(onResolve: onResolve)
    }

    func updateUIView(_ uiView: GrabberView, context: Context) {}

    final class GrabberView: UIView {
        private let onResolve: (UIScrollView) -> Void

        init(onResolve: @escaping (UIScrollView) -> Void) {
            self.onResolve = onResolve
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { fatalError("unused") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            var view: UIView? = superview
            while let current = view, !(current is UIScrollView) {
                view = current.superview
            }
            if let scrollView = view as? UIScrollView {
                onResolve(scrollView)
            }
        }
    }
}

// MARK: - Pinch-to-zoom

/// Pinch magnification whose anchor is the point you pinch on. iOS 17+'s
/// `MagnifyGesture` reports `startAnchor` (a `UnitPoint`) directly; older iOS
/// falls back to `MagnificationGesture`, which has no location, so it anchors on
/// the center. Only updates the zoom scale + anchor — never the scroll position.
private struct PinchToZoom: ViewModifier {
    @Binding var zoomScale: CGFloat
    @Binding var anchor: UnitPoint
    @Binding var pinching: Bool
    @Binding var startScale: CGFloat
    let maxZoom: CGFloat

    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.simultaneousGesture(
                MagnifyGesture()
                    .onChanged { value in
                        if !pinching {
                            pinching = true
                            startScale = zoomScale
                            // Only re-anchor from an unzoomed state; changing the
                            // anchor mid-zoom would snap the content, so a pinch
                            // while already zoomed keeps the existing anchor.
                            if zoomScale <= 1 { anchor = value.startAnchor }
                        }
                        zoomScale = min(max(startScale * value.magnification, 1), maxZoom)
                    }
                    .onEnded { _ in pinching = false }
            )
        } else {
            content.simultaneousGesture(
                MagnificationGesture()
                    .onChanged { value in
                        if !pinching {
                            pinching = true
                            startScale = zoomScale
                            anchor = .center
                        }
                        zoomScale = min(max(startScale * value, 1), maxZoom)
                    }
                    .onEnded { _ in pinching = false }
            )
        }
    }
}

/// The vertical strip's taps, on its scroll view: a double tap zooms, a single tap scrolls
/// from the sides or shows and hides the chrome. ``QuickTaps`` tells them apart within 0.15 s
/// of a second; SwiftUI's tap gestures made every single tap wait about a third, and paging
/// through a chapter by tapping lagged on each one.
final class ReaderTaps: NSObject, UIGestureRecognizerDelegate {
    /// Where across the screen the tap landed, 0 at the left edge to 1 at the right.
    var onTap: (CGFloat) -> Void = { _ in }
    /// The point in the strip's visible area.
    var onDoubleTap: (CGPoint) -> Void = { _ in }
    private weak var scrollView: UIScrollView?
    private var recognizer: UITapGestureRecognizer?
    private let taps = QuickTaps()

    override init() {
        super.init()
        taps.onSingle = { [weak self] point in
            guard let self, let width = self.scrollView?.bounds.width, width > 0 else { return }
            self.onTap(min(max(point.x / width, 0), 1))
        }
        taps.onDouble = { [weak self] point in self?.onDoubleTap(point) }
    }

    func attach(to scrollView: UIScrollView) {
        guard self.scrollView !== scrollView else { return }
        if let recognizer { recognizer.view?.removeGestureRecognizer(recognizer) }
        let tap = QuickTapRecognizer(target: self, action: #selector(handle(_:)))
        tap.onTouchDown = { [weak self, weak scrollView] touch in
            guard let self, let scrollView else { return }
            self.taps.touchDown(at: Self.framePoint(touch.location(in: scrollView), in: scrollView))
        }
        tap.delegate = self
        tap.cancelsTouchesInView = false
        scrollView.addGestureRecognizer(tap)
        recognizer = tap
        self.scrollView = scrollView
    }

    func cancel() { taps.cancel() }

    @objc private func handle(_ tap: UITapGestureRecognizer) {
        guard let scrollView else { return }
        taps.tap(at: Self.framePoint(tap.location(in: scrollView), in: scrollView))
    }

    /// A point in the strip's content, moved into the visible area.
    private static func framePoint(_ point: CGPoint, in scrollView: UIScrollView) -> CGPoint {
        CGPoint(x: point.x - scrollView.contentOffset.x, y: point.y - scrollView.contentOffset.y)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

#endif

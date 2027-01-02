#if os(iOS)
import SwiftUI
import UIKit

extension UIEdgeInsets {
    fileprivate init(_ insets: EdgeInsets) {
        self.init(top: insets.top, left: insets.leading, bottom: insets.bottom, right: insets.trailing)
    }
}

extension EdgeInsets {
    fileprivate init(_ insets: UIEdgeInsets) {
        self.init(top: insets.top, leading: insets.left, bottom: insets.bottom, trailing: insets.right)
    }
}

// MARK: - Text views

private func makeNovelTextView() -> UITextView {
    let view: UITextView
    if #available(iOS 16.0, *) {
        view = UITextView(usingTextLayoutManager: false)
    } else {
        view = UITextView()
    }
    view.isEditable = false
    view.isSelectable = false
    view.backgroundColor = .clear
    view.textContainer.lineFragmentPadding = 0
    view.contentInsetAdjustmentBehavior = .never
    return view
}

/// One page, or the preview in the settings panel.
struct NovelPageText: UIViewRepresentable {
    let text: NSAttributedString
    let insets: EdgeInsets
    /// Where a tap landed, 0 at the left edge and 1 at the right.
    var onTap: ((CGFloat) -> Void)?

    final class Coordinator: NSObject {
        var onTap: ((CGFloat) -> Void)?
        /// What was last put in the view. The view's own copy can't be compared with: UIKit swaps
        /// in a font that has the characters, for Japanese in New York say, so it is never equal.
        var shown: NSAttributedString?

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view, view.bounds.width > 0 else { return }
            onTap?(gesture.location(in: view).x / view.bounds.width)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UITextView {
        let view = makeNovelTextView()
        // Left scrollable so it fills its frame, with the pan off so pages can turn.
        view.panGestureRecognizer.isEnabled = false
        view.bounces = false
        view.showsVerticalScrollIndicator = false
        view.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator,
                                                         action: #selector(Coordinator.tapped(_:))))
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.onTap = onTap
        view.textContainerInset = UIEdgeInsets(insets)
        guard context.coordinator.shown?.isEqual(to: text) != true else { return }
        context.coordinator.shown = text
        view.attributedText = text
    }
}

/// Steering the scrolling text, and remembering where it is without redrawing SwiftUI on every frame.
extension NovelSession {
    private var maxOffset: CGFloat {
        guard let textView else { return 0 }
        return max(0, textView.contentSize.height - textView.bounds.height)
    }

    func scroll(toFraction fraction: CGFloat) {
        textView?.setContentOffset(CGPoint(x: 0, y: maxOffset * min(max(fraction, 0), 1)), animated: false)
    }

    func step(down: Bool, animated: Bool) {
        guard let textView else { return }
        let distance = textView.bounds.height * ReaderTapZone.scrollFraction
        let y = min(max(textView.contentOffset.y + (down ? distance : -distance), 0), maxOffset)
        textView.setContentOffset(CGPoint(x: 0, y: y), animated: animated)
        if !animated { recordPosition() }
    }

    func restorePosition() {
        guard let textView, textView.bounds.height > 0, textView.textStorage.length > 0 else { return }
        textView.layoutManager.ensureLayout(for: textView.textContainer)
        textView.layoutIfNeeded()
        guard position > 0 else {
            textView.setContentOffset(.zero, animated: false)
            return
        }
        let glyph = textView.layoutManager.glyphIndexForCharacter(at: min(position, textView.textStorage.length - 1))
        let line = textView.layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        textView.setContentOffset(CGPoint(x: 0, y: min(max(line.minY + min(lineOffset, line.height - 1), 0), maxOffset)), animated: false)
    }

    func recordPosition() {
        guard isPlaced, let textView, textView.textStorage.length > 0 else { return }
        // The reading line sits one top inset down the screen, clear of the bar.
        let point = CGPoint(x: 1, y: max(0, textView.contentOffset.y) + 1)
        let glyph = textView.layoutManager.glyphIndex(for: point, in: textView.textContainer)
        position = textView.contentOffset.y <= 1 ? 0 : textView.layoutManager.characterIndexForGlyph(at: glyph)
        lineOffset = max(0, textView.contentOffset.y - textView.layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY)
    }
}

private struct NovelScrollText: UIViewRepresentable {
    let text: NSAttributedString
    let insets: UIEdgeInsets
    let session: NovelSession
    var onTap: (CGFloat) -> Void
    var onDrag: () -> Void

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: NovelScrollText
        /// What was last put in the view; see ``NovelPageText``.
        var shown: NSAttributedString?
        var width: CGFloat = 0

        init(_ parent: NovelScrollText) { self.parent = parent }

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view, view.bounds.width > 0 else { return }
            parent.onTap(gesture.location(in: view).x / view.bounds.width)
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { parent.onDrag() }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard parent.session.isPlaced else { return }
            let end = scrollView.contentSize.height - scrollView.bounds.height
            let percent = end > 0 ? Int((min(max(scrollView.contentOffset.y / end, 0), 1) * 100).rounded()) : 100
            let session = parent.session
            // Always passed on: a stale one may still be on its way.
            DispatchQueue.main.async { if session.percent != percent { session.percent = percent } }
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate { parent.session.recordPosition() }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { parent.session.recordPosition() }

        func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { parent.session.recordPosition() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let view = makeNovelTextView()
        view.layoutManager.allowsNonContiguousLayout = false
        view.showsVerticalScrollIndicator = false
        view.delegate = context.coordinator
        view.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator,
                                                         action: #selector(Coordinator.tapped(_:))))
        session.textView = view
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        let changed = coordinator.shown?.isEqual(to: text) != true || view.textContainerInset != insets
        guard changed || coordinator.width != view.bounds.width else { return }
        coordinator.width = view.bounds.width
        session.isPlaced = false
        if changed {
            view.textContainerInset = insets
            view.attributedText = text
            coordinator.shown = text
        }
        guard text.length > 0 else { return }
        DispatchQueue.main.async {
            session.restorePosition()
            session.isPlaced = true
            coordinator.scrollViewDidScroll(view)
        }
    }
}

// MARK: - Auto-scroll

/// Text scrolls far slower than manga pages, under a pixel a frame, so the position is
/// accumulated here instead of being read back from the scroll view, which rounds it.
private final class NovelAutoScroller {
    weak var scrollView: UIScrollView?
    var pointsPerSecond = 30.0
    var onReachedEnd: (() -> Void)?

    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var position: CGFloat?

    func start() {
        guard link == nil else { return }
        last = 0
        position = nil
        let displayLink = CADisplayLink(target: self, selector: #selector(tick(_:)))
        displayLink.add(to: .main, forMode: .common)
        link = displayLink
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let scrollView else { return }
        defer { last = link.timestamp }
        guard last > 0 else { return }
        if scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating {
            position = nil
            return
        }
        let end = max(0, scrollView.contentSize.height - scrollView.bounds.height)
        var y = position ?? scrollView.contentOffset.y
        // Something else moved the text (a tap, the progress line): carry on from there.
        if abs(y - scrollView.contentOffset.y) > 2 { y = scrollView.contentOffset.y }
        y = min(y + CGFloat(pointsPerSecond * (link.timestamp - last)), end)
        position = y
        scrollView.contentOffset.y = y
        if y >= end - 0.5 { onReachedEnd?() }
    }
}

// MARK: - Reader

/// The reader a chapter opens in: text for a novel, pages for manga.
struct ChapterReaderView: View {
    let context: ReaderContext

    var body: some View {
        if context.isNovel {
            NovelReaderView(context: context)
        } else {
            MangaReaderView(context: context)
        }
    }
}

/// Full-screen novel reader: a chapter's text scrolling or in pages, in the look chosen under
/// "Aa". Where the reading is lives in ``NovelSession``.
struct NovelReaderView: View {
    @StateObject private var session: NovelSession

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    @AppStorage("novelReadingMode") private var modeRaw = MangaReadingMode.vertical.rawValue
    @AppStorage("readerPageCurl") private var pageCurl = true
    @AppStorage("readerLiquidGlass") private var liquidGlass = true
    @AppStorage("novelAutoScrollSpeed") private var speed = 30.0
    @AppStorage(ReaderTapZone.enabledKey) private var tapZones = true

    @State private var prefs = NovelPrefs.load()
    @State private var snapshot = NovelPrefs.load()
    @State private var panel: NovelPanel?
    @State private var chromeVisible = true
    @State private var showsChapters = false

    @State private var document = NSAttributedString()
    @State private var pages: [NSRange] = []
    @State private var page = 0
    @State private var layoutID = 0
    @State private var autoScroller = NovelAutoScroller()
    @State private var isAutoScrolling = false
    @State private var tint = ArtworkTint.neutral

    init(context: ReaderContext) {
        _session = StateObject(wrappedValue: NovelSession(context: context))
    }

    private var context: ReaderContext { session.context }
    private var mode: MangaReadingMode { MangaReadingMode(rawValue: modeRaw) ?? .vertical }
    private var barScheme: ColorScheme { prefs.theme.isDark ? .dark : .light }

    private struct LayoutKey: Equatable {
        let prefs: NovelPrefs
        let size: CGSize
        let paged: Bool
        let paragraphs: Int
        let images: Int
        let chapter: Int
    }

    var body: some View {
        GeometryReader { geo in
            let safe = geo.safeAreaInsets
            let size = CGSize(width: geo.size.width + safe.leading + safe.trailing,
                              height: geo.size.height + safe.top + safe.bottom)
            let margin = prefs.margin(inWidth: size.width - safe.leading - safe.trailing)
            let insets = UIEdgeInsets(top: safe.top + 72, left: safe.leading + margin,
                                      bottom: safe.bottom + 40, right: safe.trailing + margin)
            let pageSize = CGSize(width: size.width - insets.left - insets.right,
                                  height: size.height - insets.top - insets.bottom)
            let key = LayoutKey(prefs: prefs, size: pageSize, paged: mode != .vertical,
                                paragraphs: session.paragraphs.count, images: session.images.count,
                                chapter: session.chapterIndex)

            screen(insets: insets)
                .task(id: key) { layOut(pageSize: pageSize) }
        }
        // The status bar takes the app's appearance, so it's hidden where it would vanish
        // into the page (white on Original, black on OLED).
        .statusBar(hidden: !chromeVisible || prefs.theme.isDark != (scheme == .dark))
        .background(coverProbe)
        .sheet(isPresented: $showsChapters) {
            ReaderChapterList(chapters: context.chapters, current: session.chapterIndex) { go(to: $0) }
        }
        .task(id: session.loadID) { await session.load() }
        .overlay(alignment: .bottom) {
            // A full-screen cover, above the app's own toasts.
            ToastView().allowsHitTesting(false)
        }
        .onChangeOf(prefs) { $0.save() }
        .onChangeOf(speed) { autoScroller.pointsPerSecond = $0 }
        .onChangeOf(page) { newPage in
            guard pages.indices.contains(newPage) else { return }
            session.position = pages[newPage].location
            session.percent = Int((Double(newPage + 1) / Double(pages.count) * 100).rounded(.down))
        }
        .onChangeOf(modeRaw) { _ in
            stopAutoScroll()
        }
        .onChangeOf(session.images.count) { _ in
            // Mid-scroll too: the text is set again and brought back to its place.
            if mode == .vertical { session.recordPosition() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            // A swipe-away kill runs nothing later.
            saveNow()
        }
        .onAppear {
            session.showOnDiscord()
            UIApplication.shared.isIdleTimerDisabled = true
            if !UserDefaults.standard.bool(forKey: "readerPortraitOnly") {
                PlayerPresenter.shared.updateOrientationLock(.allButUpsideDown)
            }
        }
        .onDisappear {
            stopAutoScroll()
            saveNow()
            DiscordPresence.shared.clear()
            UIApplication.shared.isIdleTimerDisabled = false
            PlayerPresenter.shared.resetToAppOrientation(shouldRotate: true)
        }
    }

    private func screen(insets: UIEdgeInsets) -> some View {
        ZStack {
            Color(prefs.theme.background).ignoresSafeArea()

            content(insets: insets)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                if chromeVisible && panel == nil { topBar }
                Spacer(minLength: 0)
                if !session.isLoading && session.errorText == nil && panel == nil { bottomArea }
            }

            if panel != nil {
                // A tap outside the panel keeps the changes and closes it.
                Color.black.opacity(0.001)
                    .ignoresSafeArea()
                    .onTapGesture { withAnimation { panel = nil } }
                VStack {
                    Spacer(minLength: 0)
                    NovelSettingsPanel(prefs: $prefs, panel: $panel, snapshot: snapshot,
                                       accent: tint.novelAccent(dark: scheme == .dark),
                                       onAccent: scheme == .dark ? Color.black : Color.white,
                                       glass: liquidGlass, sample: session.sample)
                }
                .transition(.move(edge: .bottom))
            }
        }
    }

    /// The cover, never seen: read for its colour.
    private var coverProbe: some View {
        CachedAsyncImage(urlString: context.coverImage, onLoad: { image in
            guard let cgImage = image.cgImage, let found = ArtworkTint(cgImage: cgImage) else { return }
            tint = found
        })
        .frame(width: 1, height: 1)
        .opacity(0)
        .accessibilityHidden(true)
    }

    // MARK: Content

    @ViewBuilder
    private func content(insets: UIEdgeInsets) -> some View {
        if session.isLoading {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorText = session.errorText {
            VStack(spacing: 14) {
                Text(errorText).multilineTextAlignment(.center)
                Button("common.retry") { session.retry() }
            }
            .foregroundStyle(Color(prefs.theme.foreground))
            .padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if mode == .vertical {
            NovelScrollText(text: document,
                            insets: UIEdgeInsets(top: insets.top, left: insets.left,
                                                 bottom: insets.bottom + 110, right: insets.right),
                            session: session,
                            onTap: { handleTap(atX: $0) },
                            onDrag: { hideChrome() })
        } else if pages.isEmpty {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if pageCurl {
            PageCurlPager(pageIDs: Array(pages.indices), current: turnBinding,
                          rightToLeft: mode == .pagedRTL) { index, _ in
                pageView(index, insets: insets)
            }
            // The curl only redraws when the page number changes, so rebuild it for a new look.
            .id(layoutID)
        } else {
            TabView(selection: turnBinding) {
                ForEach(Array(pages.indices), id: \.self) { index in
                    pageView(index, insets: insets)
                        .environment(\.layoutDirection, .leftToRight)
                        .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .environment(\.layoutDirection, mode == .pagedRTL ? .rightToLeft : .leftToRight)
            .id(modeRaw)
        }
    }

    /// A page turned by swipe hides the controls.
    private var turnBinding: Binding<Int> {
        Binding(get: { page }, set: { new in
            guard new != page else { return }
            page = new
            hideChrome()
        })
    }

    @ViewBuilder
    private func pageView(_ index: Int, insets: UIEdgeInsets) -> some View {
        if pages.indices.contains(index) {
            NovelPageText(text: NovelTypesetter.page(pages[index], of: document), insets: EdgeInsets(insets),
                          onTap: { handleTap(atX: $0) })
                .background(Color(prefs.theme.background))
                .ignoresSafeArea()
        }
    }

    // MARK: Bars

    private var barForeground: Color { Color(prefs.theme.foreground) }

    private func fade(_ edge: UnitPoint) -> some View {
        let color = Color(prefs.theme.background)
        return LinearGradient(stops: [.init(color: color, location: 0),
                                      .init(color: color, location: edge == .top ? 0.8 : 0.55),
                                      .init(color: color.opacity(0), location: 1)],
                              startPoint: edge, endPoint: edge == .top ? .bottom : .top)
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                PlayerPresenter.shared.resetToAppOrientation(shouldRotate: true)
                dismiss()
            } label: {
                IconView("chevron.left")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .novelGlass(Circle(), enabled: liquidGlass, scheme: barScheme)
            }
            .accessibilityLabel("profile.close")

            VStack(alignment: .leading, spacing: 1) {
                Text(context.mangaTitle).font(.system(size: 17, weight: .heavy))
                Text(session.chapter?.displayName ?? "")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(tint.novelAccent(dark: prefs.theme.isDark))
            }
            .lineLimit(1)

            Spacer(minLength: 0)

            HStack(spacing: 4) {
                Button {
                    stopAutoScroll()
                    showsChapters = true
                } label: { barIcon("list.bullet") }
                .accessibilityLabel("detail.chapters_menu")

                Button {
                    stopAutoScroll()
                    snapshot = prefs
                    withAnimation(.easeInOut(duration: 0.25)) { panel = .themes }
                } label: {
                    Text(verbatim: "Aa")
                        .font(.system(size: 18, weight: .semibold, design: .serif))
                        .frame(width: 42, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("reader.themes_and_text")

                Menu {
                    menuItems
                } label: { barIcon("slider.horizontal.3") }
                .accessibilityLabel("reader.reader_settings")
            }
            .padding(.horizontal, 6)
            .novelGlass(Capsule(), enabled: liquidGlass, scheme: barScheme)
        }
        .buttonStyle(.plain)
        .foregroundStyle(barForeground)
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 20)
        .background(fade(.top))
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    private func barIcon(_ name: String) -> some View {
        IconView(name)
            .font(.system(size: 17, weight: .semibold))
            .frame(width: 42, height: 44)
            .contentShape(Rectangle())
    }

    @ViewBuilder
    private var menuItems: some View {
        Picker("reader.reading_mode", selection: Binding(
            get: { modeRaw },
            set: { newMode in
                if mode == .vertical { session.recordPosition() }
                modeRaw = newMode
            })) {
            ForEach(MangaReadingMode.allCases) { item in
                Label(item.label, icon: item.icon).tag(item.rawValue)
            }
        }
        Toggle(isOn: $pageCurl) {
            Label("reader.page_curl", icon: "book.pages")
        }
        .disabled(mode == .vertical)
        Toggle(isOn: $tapZones) {
            Label(mode == .vertical ? String(localized: "reader.tap_sides_to_scroll")
                                    : String(localized: "reader.tap_sides_to_turn"), icon: "hand.tap")
        }
    }

    private var atEnd: Bool {
        mode == .vertical ? session.percent >= 99 : !pages.isEmpty && page >= pages.count - 1
    }

    @ViewBuilder
    private var bottomArea: some View {
        VStack(spacing: 8) {
            if atEnd && session.hasNext {
                Button { go(by: 1) } label: {
                    Text("reader.next_chapter")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(barForeground)
                        .padding(.horizontal, 20)
                        .frame(height: 44)
                        .novelGlass(Capsule(), enabled: liquidGlass, scheme: barScheme)
                }
            }
            if chromeVisible {
                bottomBar
            } else if isAutoScrolling {
                HStack {
                    Spacer()
                    playButton
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
        }
        .buttonStyle(.plain)
    }

    private var playButton: some View {
        Button { toggleAutoScroll() } label: {
            IconView(isAutoScrolling ? "pause.fill" : "play.fill")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(prefs.theme.isDark ? Color.black : Color.white)
                .frame(width: 50, height: 50)
                .background(tint.novelAccent(dark: prefs.theme.isDark), in: Circle())
        }
        .accessibilityLabel(isAutoScrolling ? String(localized: "reader.stop_auto_scroll")
                                            : String(localized: "reader.auto_scroll"))
    }

    private var bottomBar: some View {
        let count = max(pages.count, 1)
        let progress: CGFloat = mode == .vertical
            ? CGFloat(session.percent) / 100
            : (count > 1 ? CGFloat(page) / CGFloat(count - 1) : 1)
        return VStack(spacing: 0) {
            if mode == .vertical {
                HStack(spacing: 10) {
                    if isAutoScrolling {
                        IconView("tortoise.fill")
                        Slider(value: $speed, in: 5...150).tint(barForeground)
                        IconView("hare.fill")
                    } else {
                        Spacer()
                    }
                    playButton.padding(.leading, 6)
                }
                .foregroundStyle(barForeground)
            }
            HStack(spacing: 6) {
                chapterButton("backward.end.fill", enabled: session.hasPrevious,
                              label: String(localized: "reader.previous_chapter")) {
                    go(by: -1)
                }
                NovelProgressLine(progress: progress, accent: tint.novelAccent(dark: prefs.theme.isDark),
                                  track: barForeground.opacity(0.2)) { fraction in
                    seek(to: fraction)
                }
                chapterButton("forward.end.fill", enabled: session.hasNext,
                              label: String(localized: "reader.next_chapter")) {
                    go(by: 1)
                }
            }
            Group {
                if mode == .vertical {
                    Text((Double(session.percent) / 100).formatted(.percent.precision(.fractionLength(0))))
                } else {
                    Text("reader.page_of \(page + 1) \(count)")
                }
            }
            .font(.system(size: 14, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(barForeground)
        }
        .padding(.horizontal, 16)
        .padding(.top, 36)
        .padding(.bottom, 10)
        .background(fade(.bottom))
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func chapterButton(_ icon: String, enabled: Bool, label: String,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            IconView(icon)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .foregroundStyle(barForeground)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .accessibilityLabel(label)
    }

    // MARK: Actions

    private func hideChrome() {
        guard chromeVisible else { return }
        withAnimation(.easeInOut(duration: 0.2)) { chromeVisible = false }
    }

    private func handleTap(atX x: CGFloat) {
        switch ReaderTapZone.zone(atX: x, mode: mode, enabled: tapZones, reversed: false) {
        case .middle:
            withAnimation(.easeInOut(duration: 0.2)) { chromeVisible.toggle() }
        case .forward:
            if mode == .vertical {
                session.step(down: true, animated: !isAutoScrolling)
            } else if page + 1 < pages.count {
                turnBinding.wrappedValue = page + 1
            } else if session.hasNext {
                go(by: 1)
            }
        case .back:
            if mode == .vertical {
                session.step(down: false, animated: !isAutoScrolling)
            } else if page > 0 {
                turnBinding.wrappedValue = page - 1
            }
        }
    }

    private func seek(to fraction: CGFloat) {
        if mode == .vertical {
            session.scroll(toFraction: fraction)
        } else if !pages.isEmpty {
            page = Int((fraction * CGFloat(pages.count - 1)).rounded())
        }
    }

    private func toggleAutoScroll() {
        if isAutoScrolling {
            stopAutoScroll()
            return
        }
        guard mode == .vertical, let view = session.textView else { return }
        autoScroller.scrollView = view
        autoScroller.pointsPerSecond = speed
        autoScroller.onReachedEnd = { stopAutoScroll() }
        autoScroller.start()
        isAutoScrolling = true
    }

    private func stopAutoScroll() {
        autoScroller.stop()
        isAutoScrolling = false
        if mode == .vertical { session.recordPosition() }
    }

    private func go(by offset: Int) { go(to: session.chapterIndex + offset) }

    private func go(to index: Int) {
        guard context.chapters.indices.contains(index), index != session.chapterIndex else { return }
        stopAutoScroll()
        pages = []
        page = 0
        document = NSAttributedString()
        session.open(index)
    }

    private func saveNow() {
        if mode == .vertical { session.recordPosition() }
        session.save()
    }

    // MARK: Setting in type

    private func layOut(pageSize: CGSize) {
        guard !session.paragraphs.isEmpty else { return }
        let text = NovelTypesetter.document(label: session.label, title: session.title, body: session.paragraphs, prefs: prefs,
                                            images: session.images, imageHeight: pageSize.height)
        session.place(inLength: text.length)
        document = text
        guard mode != .vertical else {
            pages = []
            return
        }
        let ranges = NovelTypesetter.pages(of: text, size: pageSize)
        pages = ranges
        layoutID += 1
        page = ranges.firstIndex { session.position < NSMaxRange($0) } ?? max(ranges.count - 1, 0)
        session.percent = ranges.isEmpty ? 0 : Int((Double(page + 1) / Double(ranges.count) * 100).rounded(.down))
    }
}
#endif

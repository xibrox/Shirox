#if os(macOS)
import AppKit
import SwiftUI

/// The novel reader on a Mac, over the app's window as the manga one is: the chapter as one
/// scrolling column, with the iOS reader's looks and settings. Space and the arrow keys scroll,
/// left and right change chapter, and ⌘+ and ⌘− the text size. A click hides the controls.
/// shortcut: scrolls only, pages are iOS's; add them here if someone asks for pages on a Mac.
struct MacNovelReaderView: View {
    @StateObject private var session: NovelSession
    @ObservedObject private var cover = MacPlayerWindowManager.shared
    @Environment(\.colorScheme) private var scheme
    @AppStorage("readerLiquidGlass") private var liquidGlass = true
    @AppStorage("novelAutoScrollSpeed") private var speed = 30.0

    @State private var prefs = NovelPrefs.load()
    @State private var snapshot = NovelPrefs.load()
    @State private var panel: NovelPanel?
    @State private var chromeVisible = true
    @State private var document = NSAttributedString()
    @State private var autoScroller = MacReaderAutoScroller()
    @State private var isAutoScrolling = false
    @State private var tint = ArtworkTint.neutral

    init(context: ReaderContext) {
        _session = StateObject(wrappedValue: NovelSession(context: context))
    }

    private struct LayoutKey: Equatable {
        let prefs: NovelPrefs
        let paragraphs: Int
        let images: Int
        let chapter: Int
    }

    private var foreground: Color { Color(prefs.theme.foreground) }
    private var accent: Color { tint.novelAccent(dark: prefs.theme.isDark) }
    private var barScheme: ColorScheme { prefs.theme.isDark ? .dark : .light }
    private var hasText: Bool { !session.isLoading && session.errorText == nil }

    var body: some View {
        ZStack {
            Color(prefs.theme.background)
            content
            VStack(spacing: 0) {
                if chromeVisible { topBar }
                Spacer(minLength: 0)
                if hasText { bottomArea }
            }
            if panel != nil { settings }
        }
        .ignoresSafeArea()
        .background(coverProbe)
        .task(id: session.loadID) { await session.load() }
        .task(id: LayoutKey(prefs: prefs, paragraphs: session.paragraphs.count, images: session.images.count, chapter: session.chapterIndex)) {
            guard !session.paragraphs.isEmpty else { return }
            session.recordPosition()
            let text = NovelTypesetter.document(label: session.label, title: session.title, body: session.paragraphs, prefs: prefs,
                                                images: session.images)
            session.place(inLength: text.length)
            document = text
        }
        .onReceive(MacReaderWindowManager.shared.keys) { handle($0) }
        .onChangeOf(prefs) { $0.save() }
        .onChangeOf(speed) { autoScroller.speed = $0 }
        .onChangeOf(chromeVisible) { cover.setWindowButtonsVisible($0) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in saveNow() }
        .onAppear { session.showOnDiscord() }
        .onDisappear {
            stopAutoScroll()
            saveNow()
            DiscordPresence.shared.clear()
            cover.setWindowButtonsVisible(true)
        }
    }

    @ViewBuilder private var content: some View {
        if session.isLoading {
            ProgressView().controlSize(.large)
        } else if let errorText = session.errorText {
            VStack(spacing: 14) {
                Text(errorText).multilineTextAlignment(.center)
                Button("common.retry") { session.retry() }
            }
            .foregroundStyle(foreground)
            .padding(32)
        } else {
            GeometryReader { geo in
                MacNovelText(text: document, inset: NSSize(width: prefs.margin(inWidth: geo.size.width), height: 90),
                             session: session) {
                    withAnimation(.easeOut(duration: 0.2)) { chromeVisible.toggle() }
                }
            }
        }
    }

    private var settings: some View {
        ZStack(alignment: .bottomTrailing) {
            // A click outside the panel keeps the changes and closes it.
            Color.black.opacity(0.001).onTapGesture { withAnimation { panel = nil } }
            NovelSettingsPanel(prefs: $prefs, panel: $panel, snapshot: snapshot,
                               accent: tint.novelAccent(dark: scheme == .dark),
                               onAccent: scheme == .dark ? .black : .white, glass: liquidGlass, sample: session.sample)
                .frame(maxWidth: 420)
                .padding(16)
        }
        .transition(.opacity)
    }

    /// The cover, never seen: read for its colour.
    private var coverProbe: some View {
        CachedAsyncImage(urlString: session.context.coverImage, onLoad: { image in
            if let found = ArtworkTint(image: image) { tint = found }
        })
        .frame(width: 1, height: 1)
        .opacity(0)
        .accessibilityHidden(true)
    }

    // MARK: Bars

    private func fade(_ edge: UnitPoint) -> some View {
        let color = Color(prefs.theme.background)
        return LinearGradient(stops: [.init(color: color, location: 0), .init(color: color, location: edge == .top ? 0.8 : 0.55),
                                      .init(color: color.opacity(0), location: 1)],
                              startPoint: edge, endPoint: edge == .top ? .bottom : .top)
            .allowsHitTesting(false)
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            // After the window's buttons, out of full screen.
            if !cover.isFullScreen { Color.clear.frame(width: 62, height: 1) }
            Button { MacReaderWindowManager.shared.close() } label: {
                IconView("chevron.left")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 32, height: 32)
                    .novelGlass(Circle(), enabled: liquidGlass, scheme: barScheme)
                    .contentShape(Circle())
            }
            .accessibilityLabel("profile.close")
            .help("player.close_esc")

            VStack(alignment: .leading, spacing: 1) {
                Text(session.context.mangaTitle).font(.system(size: 15, weight: .heavy))
                Text(session.title).font(.system(size: 12, weight: .bold)).foregroundStyle(accent)
            }
            .lineLimit(1)
            .accessibilityElement(children: .combine)

            Spacer(minLength: 0)

            HStack(spacing: 4) {
                PlayerMenuButton(menuTitle: String(localized: "detail.chapters_menu"),
                                 label: .symbol("list.bullet", size: 14, weight: .semibold), items: { chapterItems })
                    .tinted(prefs.theme.foreground)
                    .frame(width: 34, height: 32)
                    .help("detail.chapters_menu")
                Button {
                    stopAutoScroll()
                    snapshot = prefs
                    withAnimation(.easeInOut(duration: 0.2)) { panel = .themes }
                } label: {
                    Text(verbatim: "Aa")
                        .font(.system(size: 15, weight: .semibold, design: .serif))
                        .frame(width: 34, height: 32)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("reader.themes_and_text")
                .help("reader.themes_and_text")
            }
            .padding(.horizontal, 6)
            .novelGlass(Capsule(), enabled: liquidGlass, scheme: barScheme)
        }
        .buttonStyle(.plain)
        .foregroundStyle(foreground)
        .environment(\.colorScheme, barScheme)
        .frame(minHeight: 32)
        .padding(.horizontal, 14)
        .padding(.top, cover.isFullScreen ? 10 : MacPlayerWindowManager.windowTopRowMidY - 16)
        .padding(.bottom, 24)
        .background(fade(.top))
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    private var chapterItems: [PlayerMenuItem] {
        session.context.chapters.indices.reversed().map { index in
            PlayerMenuItem(title: session.context.chapters[index].displayName, isOn: index == session.chapterIndex) { go(to: index) }
        }
    }

    private var bottomArea: some View {
        VStack(spacing: 8) {
            if session.percent >= 99, session.hasNext {
                Button { go(to: session.chapterIndex + 1) } label: {
                    Text("reader.next_chapter")
                        .font(.body.weight(.semibold))
                        .padding(.horizontal, 20)
                        .frame(height: 38)
                        .novelGlass(Capsule(), enabled: liquidGlass, scheme: barScheme)
                        .contentShape(Capsule())
                }
            }
            if chromeVisible {
                bottomBar
            } else if isAutoScrolling {
                // Hidden controls still leave a way to stop.
                playButton.frame(maxWidth: .infinity, alignment: .trailing).padding(24)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(foreground)
    }

    private var bottomBar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Spacer(minLength: 0)
                if isAutoScrolling {
                    IconView("tortoise.fill")
                    Slider(value: $speed, in: 5...150).tint(accent).frame(maxWidth: 420)
                    IconView("hare.fill")
                }
                playButton
            }
            .font(.system(size: 12, weight: .semibold))
            HStack(spacing: 6) {
                chapterButton("backward.end.fill", to: session.chapterIndex - 1, enabled: session.hasPrevious)
                    .help("reader.previous_chapter").accessibilityLabel("reader.previous_chapter")
                NovelProgressLine(progress: CGFloat(session.percent) / 100, accent: accent, track: foreground.opacity(0.2)) {
                    session.scroll(toFraction: $0)
                }
                chapterButton("forward.end.fill", to: session.chapterIndex + 1, enabled: session.hasNext)
                    .help("reader.next_chapter").accessibilityLabel("reader.next_chapter")
            }
            Text((Double(session.percent) / 100).formatted(.percent.precision(.fractionLength(0))))
                .font(.system(size: 13, weight: .bold))
                .monospacedDigit()
        }
        .padding(.horizontal, 28)
        .padding(.top, 36)
        .padding(.bottom, 16)
        .background(fade(.bottom))
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func chapterButton(_ icon: String, to index: Int, enabled: Bool) -> some View {
        Button { go(to: index) } label: {
            IconView(icon)
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
    }

    private var playButton: some View {
        Button { toggleAutoScroll() } label: {
            IconView(isAutoScrolling ? "pause.fill" : "play.fill")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(prefs.theme.isDark ? Color.black : Color.white)
                .frame(width: 36, height: 36)
                .background(accent, in: Circle())
        }
        .help(isAutoScrolling ? String(localized: "reader.stop_auto_scroll") : String(localized: "reader.auto_scroll"))
    }

    // MARK: Actions

    private func handle(_ key: MacReaderKey) {
        // The panel has a field to type in, and space would scroll behind it.
        guard panel == nil else { return }
        switch key {
        case .nextPage: session.step(down: true)
        case .previousPage: session.step(down: false)
        case .nextChapter: go(to: session.chapterIndex + 1)
        case .previousChapter: go(to: session.chapterIndex - 1)
        case .wider: prefs.resize(by: 10)
        case .narrower: prefs.resize(by: -10)
        }
    }

    private func go(to index: Int) {
        guard session.context.chapters.indices.contains(index), index != session.chapterIndex else { return }
        stopAutoScroll()
        session.recordPosition()
        session.open(index)
        document = NSAttributedString()
    }

    private func saveNow() {
        session.recordPosition()
        session.save()
    }

    private func toggleAutoScroll() {
        guard !isAutoScrolling else { return stopAutoScroll() }
        autoScroller.scrollView = session.textView?.enclosingScrollView
        autoScroller.speed = speed
        autoScroller.onReachedEnd = { stopAutoScroll() }
        autoScroller.start()
        isAutoScrolling = true
    }

    private func stopAutoScroll() {
        autoScroller.stop()
        isAutoScrolling = false
    }
}

// MARK: - Text

/// Steering the scrolling text, and reading back where it is.
extension NovelSession {
    private var clip: NSClipView? { textView?.enclosingScrollView?.contentView }
    fileprivate var maxOffset: CGFloat { max(0, (textView?.frame.height ?? 0) - (clip?.bounds.height ?? 0)) }

    private func scroll(to y: CGFloat, animated: Bool = false) {
        guard let clip else { return }
        let origin = NSPoint(x: 0, y: min(max(y, 0), maxOffset))
        guard animated else {
            clip.scroll(to: origin)
            textView?.enclosingScrollView?.reflectScrolledClipView(clip)
            return
        }
        NSAnimationContext.runAnimationGroup { animation in
            animation.duration = 0.25
            clip.animator().setBoundsOrigin(origin)
        }
    }

    func scroll(toFraction fraction: CGFloat) { scroll(to: maxOffset * fraction) }

    /// Most of a window, so the last lines read are still there at the top.
    func step(down: Bool) {
        guard let clip else { return }
        scroll(to: clip.bounds.origin.y + clip.bounds.height * (down ? 0.8 : -0.8), animated: true)
    }

    func restorePosition() {
        guard let textView, let layout = textView.layoutManager, let container = textView.textContainer,
              let length = textView.textStorage?.length, length > 0 else { return }
        layout.ensureLayout(for: container)
        textView.sizeToFit()
        // Grown from an empty view it can end up a few points off the top.
        textView.setFrameOrigin(.zero)
        let glyph = layout.glyphIndexForCharacter(at: min(position, length - 1))
        let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        scroll(to: position > 0 ? line.minY + min(lineOffset, line.height - 1) : 0)
    }

    func recordPosition() {
        guard isPlaced, let textView, let clip, let layout = textView.layoutManager, let container = textView.textContainer,
              let length = textView.textStorage?.length, length > 0 else { return }
        // The reading line sits one inset down the window, clear of the bar.
        let glyph = layout.glyphIndex(for: NSPoint(x: 1, y: max(0, clip.bounds.origin.y) + 1), in: container)
        position = clip.bounds.origin.y <= 1 ? 0 : layout.characterIndexForGlyph(at: glyph)
        lineOffset = max(0, clip.bounds.origin.y - layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY)
    }
}

private func makeNovelTextView() -> NSTextView {
    // TextKit 1, as on iOS: the place in the text is read from its layout manager.
    let view = NSTextView(usingTextLayoutManager: false)
    view.isEditable = false
    view.isSelectable = false
    view.drawsBackground = false
    view.textContainer?.lineFragmentPadding = 0
    view.isVerticallyResizable = true
    view.autoresizingMask = [.width]
    view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    return view
}

/// The preview in the settings panel.
struct NovelPageText: NSViewRepresentable {
    let text: NSAttributedString
    let insets: EdgeInsets

    func makeNSView(context: Context) -> NSTextView { makeNovelTextView() }

    func updateNSView(_ view: NSTextView, context: Context) {
        view.textContainerInset = NSSize(width: insets.leading, height: insets.top)
        view.textStorage?.setAttributedString(text)
    }
}

private struct MacNovelText: NSViewRepresentable {
    let text: NSAttributedString
    let inset: NSSize
    let session: NovelSession
    let onClick: () -> Void

    @MainActor
    final class Coordinator: NSObject {
        var parent: MacNovelText
        var shown: NSAttributedString?
        var inset = NSSize.zero

        init(_ parent: MacNovelText) { self.parent = parent }

        @objc func clicked() { parent.onClick() }

        @objc func scrolled() {
            guard parent.session.isPlaced, let clip = parent.session.textView?.enclosingScrollView?.contentView else { return }
            let session = parent.session
            let end = session.maxOffset
            let percent = end > 0 ? Int((min(max(clip.bounds.origin.y / end, 0), 1) * 100).rounded()) : 100
            session.recordPosition()
            // Always passed on: a stale one may still be on its way.
            DispatchQueue.main.async { if session.percent != percent { session.percent = percent } }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.automaticallyAdjustsContentInsets = false
        let view = makeNovelTextView()
        scrollView.documentView = view
        session.textView = view
        scrollView.addGestureRecognizer(NSClickGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.clicked)))
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.scrolled),
                                               name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let view = session.textView,
              coordinator.shown?.isEqual(to: text) != true || coordinator.inset != inset else { return }
        session.isPlaced = false
        coordinator.inset = inset
        view.textContainerInset = inset
        if coordinator.shown?.isEqual(to: text) != true {
            coordinator.shown = text
            view.textStorage?.setAttributedString(text)
        }
        guard text.length > 0 else { return }
        DispatchQueue.main.async {
            session.restorePosition()
            session.isPlaced = true
            coordinator.scrolled()
        }
    }
}
#endif

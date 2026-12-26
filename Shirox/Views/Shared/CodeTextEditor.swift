import SwiftUI

#if !os(tvOS)

/// A script while it's being edited. The text stays in the text view: a script can be hundreds of
/// kilobytes, and handing it to SwiftUI for every letter made typing lag. What the page shows about
/// it (its size, whether it changed) follows a moment after typing stops.
@MainActor
final class CodeBuffer: ObservableObject {
    @Published private(set) var isEdited = false
    @Published private(set) var lines = 0
    @Published private(set) var bytes = 0
    /// Goes up each time typing has paused, or the whole text was swapped.
    @Published private(set) var revision = 0

    private var saved = ""
    /// The text while no text view has it.
    private var stored = ""
    private var settling: Task<Void, Never>?
    fileprivate weak var view: CodeView?
    /// In the order of the text, not overlapping.
    private var colours: [(range: NSRange, kind: JavaScriptHighlighter.Kind)] = []
    /// The part of the text that has its colours.
    private var coloured = NSRange(location: 0, length: 0)

    var text: String { view?.code ?? stored }

    /// Starts on `text`, as last saved.
    func open(_ text: String) {
        saved = text
        replace(with: text)
        isEdited = false
    }

    /// Swaps the whole text.
    func replace(with text: String) {
        stored = text
        view?.code = text
        colours = []
        coloured = NSRange(location: 0, length: 0)
        isEdited = true
        settle(after: 0)
    }

    fileprivate func attach(_ view: CodeView) {
        view.code = stored
        self.view = view
        coloured = NSRange(location: 0, length: 0)
    }

    fileprivate func detach(_ old: CodeView) {
        guard view === old else { return }
        stored = old.code
        view = nil
    }

    fileprivate func typed() {
        if !isEdited { isEdited = true }
        settle(after: 0.3)
    }

    private func settle(after seconds: Double) {
        settling?.cancel()
        settling = Task { [weak self] in
            if seconds > 0 { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
            guard let self, !Task.isCancelled else { return }
            let text = self.text
            let saved = self.saved
            let found = await Task.detached(priority: .userInitiated) {
                (colours: JavaScriptHighlighter.ranges(in: text).sorted { $0.0.location < $1.0.location },
                 lines: text.isEmpty ? 0 : text.utf8.reduce(into: 1) { if $1 == 0x0A { $0 += 1 } },
                 bytes: text.utf8.count, isEdited: text != saved)
            }.value
            // Typed on meanwhile: the colours would land beside their words.
            guard !Task.isCancelled else { return }
            self.colours = found.colours.map { (range: $0.0, kind: $0.1) }
            self.coloured = NSRange(location: 0, length: 0)
            self.lines = found.lines
            self.bytes = found.bytes
            self.isEdited = found.isEdited
            self.revision += 1
            self.colourVisible()
        }
    }

    /// Colours the part on screen, and some around it. The rest waits until it's scrolled to, as
    /// colouring a whole long script makes the text view lay all of it out again.
    fileprivate func colourVisible() {
        guard let view, !colours.isEmpty || coloured.length > 0, !view.isComposing else { return }
        let visible = view.visibleCharacters
        guard visible.length > 0, NSIntersectionRange(visible, coloured) != visible else { return }
        let start = max(visible.location - Self.margin, 0)
        let part = NSRange(location: start, length: min(NSMaxRange(visible) + Self.margin, view.length) - start)
        view.colour(part, with: Self.colours(colours, in: part))
        coloured = part
    }

    private static let margin = 2_000

    /// The ones of `all` that reach into `part`, cut to it.
    static func colours(_ all: [(range: NSRange, kind: JavaScriptHighlighter.Kind)],
                        in part: NSRange) -> [(range: NSRange, kind: JavaScriptHighlighter.Kind)] {
        // They don't overlap, so their ends are in order too.
        var low = 0
        var high = all.count
        while low < high {
            let middle = (low + high) / 2
            if NSMaxRange(all[middle].range) <= part.location { low = middle + 1 } else { high = middle }
        }
        return all[low...].prefix { $0.range.location < NSMaxRange(part) }
            .map { (range: NSIntersectionRange($0.range, part), kind: $0.kind) }
    }
}

/// Plain monospaced text with every typing aid off: smart quotes and dashes would turn `"` and
/// `--` into characters JavaScript can't read. Coloured as VS Code colours JavaScript, a moment
/// after typing stops.
#if os(iOS)
struct CodeTextEditor: UIViewRepresentable {
    let buffer: CodeBuffer

    func makeUIView(context: Context) -> CodeView {
        let view = CodeView.make()
        view.delegate = context.coordinator
        buffer.attach(view)
        return view
    }

    func updateUIView(_ view: CodeView, context: Context) {}

    static func dismantleUIView(_ view: CodeView, coordinator: Coordinator) {
        coordinator.buffer.detach(view)
    }

    func makeCoordinator() -> Coordinator { Coordinator(buffer: buffer) }

    final class Coordinator: NSObject, UITextViewDelegate {
        let buffer: CodeBuffer
        init(buffer: CodeBuffer) { self.buffer = buffer }

        func textViewDidChange(_ view: UITextView) {
            buffer.typed()
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            buffer.colourVisible()
        }
    }
}

final class CodeView: UITextView {
    private static let codeFont = UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    private var plain: [NSAttributedString.Key: Any] = [.font: codeFont, .foregroundColor: UIColor.label]

    static func make() -> CodeView {
        // TextKit 1, which can lay out only what's on screen of a long line; TextKit 2 lays out
        // the whole line, and a minified script is one line.
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        layout.allowsNonContiguousLayout = true
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        let view = CodeView(frame: .zero, textContainer: container)
        view.font = codeFont
        view.autocorrectionType = .no
        view.autocapitalizationType = .none
        view.spellCheckingType = .no
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.keyboardType = .asciiCapable
        view.alwaysBounceVertical = true
        view.keyboardDismissMode = .interactive
        view.textContainerInset = UIEdgeInsets(top: 12, left: 8, bottom: 12, right: 8)
        view.backgroundColor = .systemBackground
        return view
    }

    var code: String {
        get { text }
        set {
            // Finding the words to wrap a minified script's one huge line at takes a moment for
            // every letter typed, so that one is cut at any character.
            let style = NSMutableParagraphStyle()
            if newValue.utf8.split(separator: 0x0A).contains(where: { $0.count > 5_000 }) {
                style.lineBreakMode = .byCharWrapping
            }
            plain[.paragraphStyle] = style
            attributedText = NSAttributedString(string: newValue, attributes: plain)
            typingAttributes = plain
        }
    }

    var length: Int { textStorage.length }

    /// Part of a letter is typed, as with Japanese or an accent: changing the text now would end it.
    var isComposing: Bool { markedTextRange != nil }

    var visibleCharacters: NSRange {
        let shown = bounds.offsetBy(dx: -textContainerInset.left, dy: -textContainerInset.top)
        let glyphs = layoutManager.glyphRange(forBoundingRect: shown, in: textContainer)
        return layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    }

    func colour(_ part: NSRange, with colours: [(range: NSRange, kind: JavaScriptHighlighter.Kind)]) {
        textStorage.beginEditing()
        textStorage.addAttribute(.foregroundColor, value: UIColor.label, range: part)
        for colour in colours {
            textStorage.addAttribute(.foregroundColor, value: JavaScriptHighlighter.color(colour.kind), range: colour.range)
        }
        textStorage.endEditing()
        typingAttributes = plain
    }
}
#elseif os(macOS)
struct CodeTextEditor: NSViewRepresentable {
    let buffer: CodeBuffer

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        let view = CodeView.make()
        scroll.documentView = view
        view.delegate = context.coordinator
        buffer.attach(view)
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.scrolled),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {}

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        if let view = scroll.documentView as? CodeView { coordinator.buffer.detach(view) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(buffer: buffer) }

    final class Coordinator: NSObject, NSTextViewDelegate {
        let buffer: CodeBuffer
        init(buffer: CodeBuffer) { self.buffer = buffer }

        func textDidChange(_ note: Notification) {
            buffer.typed()
        }

        @MainActor @objc func scrolled() {
            buffer.colourVisible()
        }
    }
}

final class CodeView: NSTextView {
    private static let codeFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    static func make() -> CodeView {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        layout.allowsNonContiguousLayout = true
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        let view = CodeView(frame: .zero, textContainer: container)
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.isVerticallyResizable = true
        view.autoresizingMask = .width
        view.font = codeFont
        view.textColor = .textColor
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.isRichText = false
        view.allowsUndo = true
        view.textContainerInset = NSSize(width: 6, height: 10)
        return view
    }

    var code: String {
        get { string }
        set { string = newValue }
    }

    var length: Int { textStorage?.length ?? 0 }

    /// Part of a letter is typed, as with Japanese or an accent.
    var isComposing: Bool { hasMarkedText() }

    var visibleCharacters: NSRange {
        guard let layoutManager, let textContainer else { return NSRange(location: 0, length: 0) }
        let shown = visibleRect.offsetBy(dx: -textContainerOrigin.x, dy: -textContainerOrigin.y)
        let glyphs = layoutManager.glyphRange(forBoundingRect: shown, in: textContainer)
        return layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
    }

    /// Colours only the drawing, which leaves the layout as it is.
    func colour(_ part: NSRange, with colours: [(range: NSRange, kind: JavaScriptHighlighter.Kind)]) {
        layoutManager?.removeTemporaryAttribute(.foregroundColor, forCharacterRange: part)
        for colour in colours {
            layoutManager?.addTemporaryAttribute(.foregroundColor, value: JavaScriptHighlighter.color(colour.kind),
                                                 forCharacterRange: colour.range)
        }
    }
}
#endif
#endif

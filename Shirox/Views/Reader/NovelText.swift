#if !os(tvOS)
import SwiftUI

// How a novel's chapter becomes text on screen, apart from the readers: the look someone chose,
// the module's HTML as paragraphs, and those set in type. Shared by the iOS reader and the Mac's.

#if os(macOS)
typealias PlatformColor = NSColor
typealias PlatformFont = NSFont
typealias PlatformFontDescriptor = NSFontDescriptor
#else
typealias PlatformColor = UIColor
typealias PlatformFont = UIFont
typealias PlatformFontDescriptor = UIFontDescriptor
#endif

// MARK: - The look

enum NovelTheme: String, CaseIterable, Codable {
    case original, focus, calm, paper, quiet, oled

    var name: String {
        switch self {
        case .original: return String(localized: "reader.theme_original")
        case .focus: return String(localized: "reader.theme_focus")
        case .calm: return String(localized: "reader.theme_calm")
        case .paper: return String(localized: "reader.theme_paper")
        case .quiet: return String(localized: "reader.theme_quiet")
        case .oled: return "OLED"
        }
    }

    var isDark: Bool { self == .quiet || self == .oled }

    var background: PlatformColor {
        switch self {
        case .original: return rgb(0xFFFFFF)
        case .focus: return rgb(0xFFFCF5)
        case .calm: return rgb(0xEFE2CB)
        case .paper: return rgb(0xEDEDED)
        case .quiet: return rgb(0x4A4A4F)
        case .oled: return rgb(0x000000)
        }
    }

    var foreground: PlatformColor {
        switch self {
        case .original: return rgb(0x111111)
        case .focus: return rgb(0x1C1A14)
        case .calm: return rgb(0x3A302A)
        case .paper: return rgb(0x222222)
        case .quiet: return rgb(0xD1D1D6)
        case .oled: return rgb(0xFFFFFF)
        }
    }

    private func rgb(_ hex: Int) -> PlatformColor {
        PlatformColor(red: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

struct NovelSpacing: Codable, Equatable {
    var line: Double
    var paragraph: Double
    var margin: Double
    var letter: Double = 0
    var word: Double = 0

    static let compact = NovelSpacing(line: 1.4, paragraph: 0.5, margin: 14)
    static let comfortable = NovelSpacing(line: 1.6, paragraph: 1, margin: 24)
    static let airy = NovelSpacing(line: 1.9, paragraph: 1.5, margin: 38)
}

enum NovelAlignment: Int, Codable, CaseIterable {
    case left, center, right, justify

    var name: String {
        switch self {
        case .left: return String(localized: "reader.align_left")
        case .center: return String(localized: "reader.align_center")
        case .right: return String(localized: "reader.align_right")
        case .justify: return String(localized: "reader.align_justify")
        }
    }

    var textAlignment: NSTextAlignment {
        switch self {
        case .left: return .left
        case .center: return .center
        case .right: return .right
        case .justify: return .justified
        }
    }

    var stack: HorizontalAlignment {
        switch self {
        case .center: return .center
        case .right: return .trailing
        default: return .leading
        }
    }
}

struct NovelFont: Identifiable {
    let id: String
    let name: String
    /// nil for the two system designs.
    let postScript: String?

    static let all: [NovelFont] = [
        NovelFont(id: "serif", name: "New York", postScript: nil),
        NovelFont(id: "sans", name: "San Francisco", postScript: nil),
        NovelFont(id: "iowan", name: "Iowan Old Style", postScript: "IowanOldStyle-Roman"),
        NovelFont(id: "palatino", name: "Palatino", postScript: "Palatino-Roman"),
        NovelFont(id: "athelas", name: "Athelas", postScript: "Athelas-Regular"),
        NovelFont(id: "georgia", name: "Georgia", postScript: "Georgia"),
        NovelFont(id: "helvetica", name: "Helvetica Neue", postScript: "HelveticaNeue"),
        NovelFont(id: "seravek", name: "Seravek", postScript: "Seravek"),
        NovelFont(id: "arial", name: "Arial", postScript: "ArialMT"),
        NovelFont(id: "mono", name: "Menlo", postScript: "Menlo-Regular"),
        NovelFont(id: "papyrus", name: "Papyrus", postScript: "Papyrus"),
        NovelFont(id: "snell", name: "Snell Roundhand", postScript: "SnellRoundhand")
    ]

    static var installed: [NovelFont] {
        all.filter { $0.postScript == nil || PlatformFont(name: $0.postScript ?? "", size: 12) != nil }
    }

    static func named(_ id: String) -> NovelFont {
        installed.first { $0.id == id } ?? all[0]
    }

    func font(size: CGFloat, bold: Bool = false, italic: Bool = false) -> PlatformFont {
        var descriptor: PlatformFontDescriptor
        if let postScript, let custom = PlatformFont(name: postScript, size: size) {
            descriptor = custom.fontDescriptor
        } else {
            descriptor = PlatformFont.systemFont(ofSize: size).fontDescriptor
            if id == "serif", let serif = descriptor.withDesign(.serif) { descriptor = serif }
        }
        var traits: PlatformFontDescriptor.SymbolicTraits = []
        #if os(macOS)
        if bold { traits.insert(.bold) }
        if italic { traits.insert(.italic) }
        if !traits.isEmpty { descriptor = descriptor.withSymbolicTraits(traits) }
        return PlatformFont(descriptor: descriptor, size: size) ?? .systemFont(ofSize: size)
        #else
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        if !traits.isEmpty, let styled = descriptor.withSymbolicTraits(traits) { descriptor = styled }
        return PlatformFont(descriptor: descriptor, size: size)
        #endif
    }
}

struct NovelPrefs: Codable, Equatable {
    var theme: NovelTheme = .original
    var font = "serif"
    var sizePercent = 100
    var spacing = NovelSpacing.comfortable
    var isCustom = false
    /// The last Custom setup, kept while a preset is in use.
    var savedCustom: NovelSpacing?
    var alignment: NovelAlignment = .left
    var indent = false

    static let sizeRange = 70...200
    /// JSON in a string, so it travels in a backup with the other settings.
    private static let key = "novelReaderPrefs"

    var pointSize: CGFloat { 18 * CGFloat(sizePercent) / 100 }

    static func load() -> NovelPrefs {
        guard let json = UserDefaults.standard.string(forKey: key),
              let prefs = try? JSONDecoder().decode(NovelPrefs.self, from: Data(json.utf8)) else { return NovelPrefs() }
        return prefs
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(String(bytes: data, encoding: .utf8), forKey: Self.key)
        }
    }

    /// The margin chosen, or more where that would make lines too long to follow.
    func margin(inWidth width: CGFloat) -> CGFloat { max(CGFloat(spacing.margin), (width - 700) / 2) }

    mutating func resize(by delta: Int) {
        sizePercent = min(max(sizePercent + delta, Self.sizeRange.lowerBound), Self.sizeRange.upperBound)
    }

    mutating func usePreset(_ preset: NovelSpacing) {
        if isCustom { savedCustom = spacing }
        isCustom = false
        spacing = preset
    }

    /// Starts from Comfortable the first time, then from whatever was last adjusted.
    mutating func useCustom() {
        guard !isCustom else { return }
        isCustom = true
        spacing = savedCustom ?? .comfortable
    }
}

// MARK: - Chapter text

struct NovelRun {
    var text: String
    var bold: Bool
    var italic: Bool
    /// A picture, alone in its paragraph; `text` is its description then.
    var image: URL?
}

/// Turns a module's HTML into paragraphs of plain and emphasised text, and pictures. Nothing is
/// executed and nothing is fetched here: every tag other than breaks, emphasis and pictures is dropped.
enum NovelHTML {
    /// `page` is the chapter's own address, for pictures with a relative one.
    static func paragraphs(from html: String, page: URL? = nil) -> [[NovelRun]] {
        var source = html
        for pattern in ["(?is)<(script|style|head|noscript)[^>]*>.*?</\\1>", "(?s)<!--.*?-->"] {
            source = source.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        let isHTML = source.range(of: "(?i)<(p|br|div|img)[ />]", options: .regularExpression) != nil
        if isHTML {
            // In HTML a newline is only white space.
            source = source.replacingOccurrences(of: "[ \\r\\n\\t]+", with: " ", options: .regularExpression)
        }

        var result: [[NovelRun]] = []
        var line: [NovelRun] = []
        var bold = 0
        var italic = 0

        func endLine() {
            if var first = line.first {
                first.text = String(first.text.drop(while: { $0.isWhitespace }))
                line[0] = first
            }
            if line.contains(where: { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }) {
                result.append(line)
            }
            line = []
        }

        func add(_ text: Substring) {
            guard !text.isEmpty else { return }
            let pieces = decode(String(text)).components(separatedBy: "\n")
            for (index, piece) in pieces.enumerated() {
                if index > 0 { endLine() }
                if !piece.isEmpty { line.append(NovelRun(text: piece, bold: bold > 0, italic: italic > 0)) }
            }
        }

        var rest = Substring(source)
        while let open = rest.firstIndex(of: "<") {
            add(rest[..<open])
            // "<3" and "a < b" are text: a tag starts with a letter, a slash or a "!".
            let next = rest[rest.index(after: open)...].first
            guard let next, next.isLetter || next == "/" || next == "!" else {
                line.append(NovelRun(text: "<", bold: bold > 0, italic: italic > 0))
                rest = rest[rest.index(after: open)...]
                continue
            }
            guard let close = rest[open...].firstIndex(of: ">") else {
                rest = rest[open...]
                break
            }
            let raw = String(rest[rest.index(after: open)..<close])
            var tag = raw.lowercased()
            let closing = tag.hasPrefix("/")
            if closing { tag.removeFirst() }
            let name = String(tag.prefix(while: { $0.isLetter || $0.isNumber }))
            switch name {
            case "p", "br", "div", "li", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "hr", "tr":
                endLine()
            case "img":
                if let url = imageURL(in: raw, page: page) {
                    endLine()
                    result.append([NovelRun(text: attribute("alt", of: raw) ?? "", bold: false, italic: false, image: url)])
                }
            case "b", "strong":
                bold = max(0, bold + (closing ? -1 : 1))
            case "i", "em":
                italic = max(0, italic + (closing ? -1 : 1))
            default:
                break
            }
            rest = rest[rest.index(after: close)...]
        }
        add(rest)
        endLine()
        return result
    }

    /// Pages that load pictures late keep the real address aside, with a stand-in in `src`.
    private static func imageURL(in tag: String, page: URL?) -> URL? {
        for name in ["data-src", "data-lazy-src", "data-original", "src"] {
            if let address = attribute(name, of: tag)?.trimmingCharacters(in: .whitespacesAndNewlines), !address.isEmpty,
               let url = URL(string: address, relativeTo: page)?.absoluteURL,
               ["http", "https", "data"].contains(url.scheme?.lowercased()) {
                return url
            }
        }
        return nil
    }

    private static func attribute(_ name: String, of tag: String) -> String? {
        let pattern = "(?i)\\s\(name)\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s\"'>]+))"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)) else { return nil }
        return (1...3).lazy.compactMap { Range(match.range(at: $0), in: tag) }.first.map { decode(String(tag[$0])) }
    }

    // shortcut: the names novels use, not all of HTML's; add one when a chapter shows it raw.
    private static let named = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00A0}",
                 "mdash": "\u{2014}", "ndash": "\u{2013}", "hellip": "\u{2026}",
                 "lsquo": "\u{2018}", "rsquo": "\u{2019}", "ldquo": "\u{201C}", "rdquo": "\u{201D}",
                 "laquo": "\u{00AB}", "raquo": "\u{00BB}", "agrave": "à", "aacute": "á", "acirc": "â", "auml": "ä",
                 "ccedil": "ç", "egrave": "è", "eacute": "é", "ecirc": "ê", "euml": "ë", "iacute": "í", "icirc": "î",
                 "iuml": "ï", "ntilde": "ñ", "oacute": "ó", "ocirc": "ô", "ouml": "ö", "ugrave": "ù", "uacute": "ú",
                 "ucirc": "û", "uuml": "ü", "szlig": "ß", "oelig": "œ", "Agrave": "À", "Eacute": "É", "Ccedil": "Ç"]

    private static func decode(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var output = ""
        var rest = Substring(text)
        while let amp = rest.firstIndex(of: "&") {
            output += rest[..<amp]
            let after = rest[rest.index(after: amp)...]
            if let semi = after.prefix(10).firstIndex(of: ";") {
                let entity = String(after[..<semi])
                var value = named[entity]
                if value == nil, entity.hasPrefix("#") {
                    let digits = entity.dropFirst()
                    let code = digits.hasPrefix("x") || digits.hasPrefix("X")
                        ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
                    value = code.flatMap(UnicodeScalar.init).map { String(Character($0)) }
                }
                if let value {
                    output += value
                    rest = after[after.index(after: semi)...]
                    continue
                }
            }
            output += "&"
            rest = after
        }
        return output + rest
    }
}

/// A chapter's picture: as wide as the text at most, and never taller than a page, which it
/// couldn't be put on.
final class NovelImageAttachment: NSTextAttachment {
    var maxHeight = CGFloat.infinity
    /// nil until it has loaded, with about a book page's room kept for it; empty when it couldn't be.
    var picture: PlatformImage? {
        // Without an image at all it draws a sheet of paper.
        didSet { image = picture ?? PlatformImage() }
    }

    override func attachmentBounds(for textContainer: NSTextContainer?, proposedLineFragment lineFrag: CGRect,
                                   glyphPosition position: CGPoint, characterIndex charIndex: Int) -> CGRect {
        let size = picture?.size ?? CGSize(width: lineFrag.width, height: lineFrag.width * 1.4)
        guard size.width > 0, size.height > 0 else { return .zero }
        let scale = min(1, lineFrag.width / size.width, maxHeight / size.height)
        return CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale)
    }
}

enum NovelTypesetter {
    /// `images` are those loaded so far.
    static func document(label: String?, title: String, body: [[NovelRun]], prefs: NovelPrefs,
                         images: [URL: PlatformImage] = [:], imageHeight: CGFloat = .infinity) -> NSAttributedString {
        let font = NovelFont.named(prefs.font)
        let size = prefs.pointSize
        let color = prefs.theme.foreground
        let output = NSMutableAttributedString()

        func style(fontSize: CGFloat, alignment: NSTextAlignment, indent: CGFloat, after: CGFloat) -> NSParagraphStyle {
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = alignment
            paragraph.lineSpacing = max(0, fontSize * CGFloat(prefs.spacing.line) - naturalLineHeight(font.font(size: fontSize)))
            paragraph.paragraphSpacing = after
            paragraph.firstLineHeadIndent = indent
            paragraph.hyphenationFactor = alignment == .justified ? 1 : 0
            return paragraph
        }

        if let label {
            output.append(NSAttributedString(string: label + "\n", attributes: [
                .font: font.font(size: size * 0.72),
                .foregroundColor: color.withAlphaComponent(0.6),
                .paragraphStyle: style(fontSize: size * 0.72, alignment: .center, indent: 0, after: size)
            ]))
        }
        output.append(NSAttributedString(string: title + "\n", attributes: [
            .font: font.font(size: size * 1.5, bold: true),
            .foregroundColor: color,
            .paragraphStyle: style(fontSize: size * 1.5, alignment: prefs.alignment.textAlignment,
                                   indent: 0, after: size * 0.8)
        ]))

        let bodyStyle = style(fontSize: size, alignment: prefs.alignment.textAlignment,
                              indent: prefs.indent ? size * 1.5 : 0,
                              after: size * CGFloat(prefs.spacing.paragraph))
        for (index, runs) in body.enumerated() {
            for run in runs {
                if let url = run.image {
                    let attachment = NovelImageAttachment()
                    attachment.maxHeight = imageHeight
                    attachment.picture = images[url]
                    #if !os(macOS)
                    attachment.accessibilityLabel = run.text
                    #endif
                    let picture = NSMutableAttributedString(attachment: attachment)
                    picture.addAttributes([
                        .font: font.font(size: size),
                        .paragraphStyle: style(fontSize: size, alignment: .center, indent: 0, after: size)
                    ], range: NSRange(location: 0, length: picture.length))
                    output.append(picture)
                    continue
                }
                output.append(NSAttributedString(string: run.text, attributes: [
                    .font: font.font(size: size, bold: run.bold, italic: run.italic),
                    .foregroundColor: color,
                    .paragraphStyle: bodyStyle,
                    .kern: size * CGFloat(prefs.spacing.letter)
                ]))
            }
            if index < body.count - 1 {
                output.append(NSAttributedString(string: "\n", attributes: [
                    .font: font.font(size: size), .paragraphStyle: bodyStyle
                ]))
            }
        }

        // Word spacing: widen the spaces.
        if prefs.spacing.word > 0 {
            let text = output.string as NSString
            let extra = size * CGFloat(prefs.spacing.letter + prefs.spacing.word)
            for location in 0..<text.length where text.character(at: location) == 32 { // a space
                output.addAttribute(.kern, value: extra, range: NSRange(location: location, length: 1))
            }
        }
        return output
    }

    /// NSFont has no `lineHeight`.
    private static func naturalLineHeight(_ font: PlatformFont) -> CGFloat { font.ascender - font.descender + font.leading }

    /// The character ranges that fit on each page of `size`.
    static func pages(of text: NSAttributedString, size: CGSize) -> [NSRange] {
        guard text.length > 0, size.width > 50, size.height > 50 else { return [] }
        let storage = NSTextStorage(attributedString: text)
        let manager = NSLayoutManager()
        storage.addLayoutManager(manager)
        var ranges: [NSRange] = []
        while true {
            let container = NSTextContainer(size: size)
            container.lineFragmentPadding = 0
            manager.addTextContainer(container)
            let glyphs = manager.glyphRange(for: container)
            guard glyphs.length > 0 else { break }
            ranges.append(manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil))
            if NSMaxRange(glyphs) >= manager.numberOfGlyphs { break }
        }
        return ranges
    }

    static func page(_ range: NSRange, of text: NSAttributedString) -> NSAttributedString {
        let page = NSMutableAttributedString(attributedString: text.attributedSubstring(from: range))
        // A paragraph carried over from the page before must not be indented again.
        let source = text.string as NSString
        if range.location > 0, source.character(at: range.location - 1) != 10, // a line break
           page.length > 0,
           let style = page.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle,
           let copy = style.mutableCopy() as? NSMutableParagraphStyle {
            copy.firstLineHeadIndent = 0
            let first = (page.string as NSString).paragraphRange(for: NSRange(location: 0, length: 0))
            page.addAttribute(.paragraphStyle, value: copy, range: first)
        }
        return page
    }
}
#endif

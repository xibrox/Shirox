import Foundation
@preconcurrency import JavaScriptCore

// MARK: - Manga bridge (Luna-style modules)
//
// Luna manga modules expose searchResults / extractDetails / extractChapters /
// extractImages and return RAW JS values — unlike Sora modules, which return
// JSON strings. callAsyncJS stringifies results with toString(), which garbles
// objects, so every manga call routes through __shiroxCallJSON, which
// JSON.stringifies on the JS side first.
//
// Novel modules are read the same way but keep the Sora contract: their functions return JSON
// strings holding flat lists, and `extractText` gives a chapter's text as HTML.

extension JSEngine {
    static let mangaBridgeJS = """
    function __shiroxCallJSON(fnName, args) {
        return Promise.resolve(globalThis[fnName].apply(null, args)).then(function(r) {
            return JSON.stringify(r);
        });
    }
    """

    /// Injects the JSON-stringifying call helper. Called from setupContext()
    /// so every fresh module context has it.
    func setupMangaBridge() {
        context.evaluateScript(Self.mangaBridgeJS)
    }

    // MARK: - Calls

    func mangaSearch(keyword: String) async throws -> [SearchItem] {
        let json = try await callAsyncJS("__shiroxCallJSON", args: ["searchResults", [keyword]])
        guard let data = json.data(using: .utf8),
              let array = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw JSEngineError.parseError(String(localized: "shared.could_not_parse_manga_search"))
        }
        for (image, headers) in Self.mangaImageHeaders(array) { MangaPageHeaders.shared.record(headers, for: image) }
        ModuleWebLinks.shared.record(array, hrefKey: "id", moduleId: ModuleManager.shared.activeModule?.id)
        return Self.parseMangaSearchItems(array)
    }

    func mangaDetails(url: String) async throws -> (description: String, tags: [String]) {
        let json = try await callAsyncJS("__shiroxCallJSON", args: ["extractDetails", [url]])
        let object = try Self.moduleObject(json)
        guard let dict = object as? [String: Any] ?? (object as? [[String: Any]])?.first else {
            throw JSEngineError.parseError(String(localized: "shared.could_not_parse_manga_details"))
        }
        return Self.parseMangaDetails(dict)
    }

    func mangaChapters(url: String) async throws -> [MangaChapter] {
        let json = try await callAsyncJS("__shiroxCallJSON", args: ["extractChapters", [url]])
        guard let object = try? Self.moduleObject(json) else {
            throw JSEngineError.parseError(String(localized: "shared.could_not_parse_manga_chapters"))
        }
        if let list = object as? [[String: Any]] { return Self.parseNovelChapters(list, novelHref: url) }
        return Self.parseMangaChapters(object)
    }

    /// A novel chapter's text, as the HTML the module found.
    func novelText(url: String) async throws -> String {
        Self.novelText(fromModule: try await callAsyncJS("extractText", args: [url]))
    }

    func mangaImages(url: String) async throws -> [String] {
        let json = try await callAsyncJS("__shiroxCallJSON", args: ["extractImages", [url]])
        guard let data = json.data(using: .utf8),
              let array = try JSONSerialization.jsonObject(with: data) as? [Any] else {
            throw JSEngineError.parseError(String(localized: "shared.could_not_parse_manga_pages"))
        }
        let pages = Self.parseMangaPages(array)
        for page in pages { MangaPageHeaders.shared.record(page.headers, for: page.url) }
        return pages.map(\.url)
    }

    // MARK: - Pure parsers (nonisolated so tests can call them directly)

    /// What a module function returned. A Sora-style one returns JSON in a string, so it comes
    /// through `__shiroxCallJSON` encoded twice.
    nonisolated static func moduleObject(_ json: String) throws -> Any {
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed)
        guard let inner = object as? String else { return object }
        return try JSONSerialization.jsonObject(with: Data(inner.utf8), options: .fragmentsAllowed)
    }

    /// `[{href, title?, number?}]`, oldest first. Modules answer a failure with one entry that
    /// links back to the novel itself; that isn't a chapter.
    nonisolated static func parseNovelChapters(_ list: [[String: Any]], novelHref: String) -> [MangaChapter] {
        var seen: Set<String> = [novelHref]
        var found: [(href: String, title: String, number: Double?)] = []
        for item in list {
            guard let href = item["href"] as? String, !href.isEmpty, seen.insert(href).inserted else { continue }
            let title = MangaDetailViewModel.decodeHTMLEntities((item["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
            let number = (item["number"] as? NSNumber)?.doubleValue ?? (item["number"] as? String).flatMap(Double.init)
            found.append((href, title, number ?? chapterNumber(in: title)))
        }
        // Newest first when the numbers mostly go down; one odd number doesn't turn the list round.
        let numbers = found.compactMap(\.number)
        let steps = zip(numbers, numbers.dropFirst())
        if steps.filter({ $0 > $1 }).count > steps.filter({ $0 < $1 }).count { found.reverse() }
        return found.enumerated().map { index, item in
            let number = item.number ?? Double(index + 1)
            return MangaChapter(href: item.href, number: number,
                                label: number.truncatingRemainder(dividingBy: 1) == 0 ? String(format: "%.0f", number) : String(number),
                                title: item.title.isEmpty ? nil : item.title, group: nil, language: "")
        }
    }

    /// The 12.5 of "Chapter 12.5: The Door".
    nonisolated private static func chapterNumber(in title: String) -> Double? {
        guard let match = title.range(of: #"(?i)\bch(apter|apitre|ap)?\.?\s*\d+(\.\d+)?"#, options: .regularExpression),
              let digits = title[match].firstIndex(where: \.isNumber) else { return nil }
        return Double(title[digits..<match.upperBound])
    }

    /// Modules give the text itself, or `{"text": …}`. One that failed says so in English in the
    /// text's place, and one with nothing returns null, which arrives as a word.
    nonisolated static func novelText(fromModule result: String) -> String {
        var text = result
        if let object = try? JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any],
           let inner = object["text"] as? String {
            text = inner
        }
        let plain = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ["null", "undefined", "error extracting text"].contains(plain) ? "" : text
    }

    nonisolated static func parseMangaSearchItems(_ array: [[String: Any]]) -> [SearchItem] {
        array.compactMap { item in
            guard let title = item["title"] as? String,
                  let href = (item["id"] as? String) ?? (item["href"] as? String),
                  !href.isEmpty else { return nil }
            let image = (item["imageURL"] as? String) ?? (item["image"] as? String) ?? ""
            return SearchItem(title: title, image: image, href: href)
        }
    }

    /// Headers a search result gave for its cover — a Seanime provider's site Referer — by address.
    nonisolated static func mangaImageHeaders(_ array: [[String: Any]]) -> [String: [String: String]] {
        var headersByImage: [String: [String: String]] = [:]
        for item in array {
            guard let image = (item["imageURL"] as? String) ?? (item["image"] as? String), !image.isEmpty,
                  let headers = item["imageHeaders"] as? [String: String], !headers.isEmpty else { continue }
            headersByImage[image] = headers
        }
        return headersByImage
    }

    /// A page is its address, or — from a Seanime provider — `{url, headers}`.
    nonisolated static func parseMangaPages(_ array: [Any]) -> [(url: String, headers: [String: String])] {
        array.compactMap { item in
            if let url = item as? String { return url.isEmpty ? nil : (url, [:]) }
            guard let object = item as? [String: Any], let url = object["url"] as? String, !url.isEmpty else { return nil }
            return (url, object["headers"] as? [String: String] ?? [:])
        }
    }

    nonisolated static func parseMangaDetails(_ dict: [String: Any]) -> (description: String, tags: [String]) {
        ((dict["description"] as? String) ?? "", (dict["tags"] as? [String]) ?? [])
    }

    /// `{ "<lang>": [ [label, [{id, title?, chapter, scanlation_group}, …]], … ] }`
    /// Prefers "en", falls back to the first language key (sorted, for
    /// determinism). Takes the first version of each chapter, then normalizes to
    /// ascending order (oldest → newest) so index 0 is always chapter 1 —
    /// modules that list newest → oldest (e.g. 650 … 1) get flipped, which the
    /// reader relies on for correct next/prev navigation and stitching.
    nonisolated static func parseMangaChapters(_ object: Any) -> [MangaChapter] {
        guard let dict = object as? [String: Any] else { return [] }
        let langKey = dict["en"] != nil ? "en" : dict.keys.sorted().first
        guard let langKey, let entries = dict[langKey] as? [[Any]] else { return [] }
        // `hasNumber` distinguishes a genuinely parsed chapter number (incl. a
        // real 0, e.g. MangaKatana's 0-based first chapter) from the fallback
        // used for unnumbered specials — the two must sort differently.
        var chapters: [(chapter: MangaChapter, hasNumber: Bool)] = []
        for entry in entries {
            guard entry.count >= 2,
                  let versions = entry[1] as? [[String: Any]],
                  let first = versions.first,
                  let href = first["id"] as? String, !href.isEmpty else { continue }
            let label = (entry[0] as? String) ?? String(describing: entry[0])
            let number: Double
            let hasNumber: Bool
            if let d = first["chapter"] as? Double {
                number = d; hasNumber = true
            } else if let i = first["chapter"] as? Int {
                number = Double(i); hasNumber = true
            } else if let parsed = Double(label) {
                number = parsed; hasNumber = true
            } else {
                number = 0; hasNumber = false
            }
            let title = (first["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let group = (first["scanlation_group"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            chapters.append((MangaChapter(
                href: href, number: number, label: label,
                title: title, group: group, language: langKey), hasNumber))
        }
        // Normalize to ascending chapter number so index 0 is always chapter 1.
        // Numbered chapters come first (ascending); unnumbered specials keep the
        // module's own order and land at the END — in a descending module the
        // newest release is often an unnumbered special listed first, and the
        // user wants it last, never before chapter 1. Stable on the original
        // index so equal keys never shuffle.
        return chapters
            .enumerated()
            .sorted { lhs, rhs in
                let (l, r) = (lhs.element, rhs.element)
                if l.hasNumber != r.hasNumber { return l.hasNumber }
                if l.hasNumber, l.chapter.number != r.chapter.number {
                    return l.chapter.number < r.chapter.number
                }
                return lhs.offset < rhs.offset
            }
            .map { $0.element.chapter }
    }
}

import Foundation

/// One readable chapter of a manga. `parseMangaChapters` normalizes the list to
/// ascending order (oldest → newest, index 0 = chapter 1) regardless of the
/// order the module returned, which the reader's navigation/stitching rely on.
struct MangaChapter: Identifiable, Codable, Equatable {
    var id: String { href }
    let href: String
    let number: Double
    let label: String
    let title: String?
    let group: String?
    let language: String

    /// Human-readable row text. Modules disagree about which field carries the
    /// chapter name (some abuse scanlation_group for it), so prefer title,
    /// then group, then a generic "Chapter <label>".
    var displayName: String {
        if let title, !title.isEmpty { return title }
        if let group, !group.isEmpty { return group }
        return String(localized: "shared.chapter \(label)")
    }

    /// Compact number for the row circle: whole numbers drop the ".0"
    /// (mirrors EpisodeLink.displayNumber).
    var displayNumber: String {
        number.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(number)) : String(number)
    }
}

/// Assembled by MangaDetailViewModel from extractDetails + extractChapters.
struct MangaDetail {
    let title: String
    let image: String
    let description: String
    let tags: [String]
    var chapters: [MangaChapter]
}

/// Everything the reader needs to open a chapter. Identifiable so it can
/// drive fullScreenCover(item:). chapters must be non-empty and chapterIndex
/// in range — both call sites (detail view, Continue Reading card) guarantee it.
struct ReaderContext: Identifiable {
    var id: String { mangaHref + "#" + chapters[chapterIndex].href }
    let mangaTitle: String
    let mangaHref: String
    let coverImage: String
    let moduleId: String
    let chapters: [MangaChapter]
    let chapterIndex: Int
    let resumePage: Int?
    /// How far into `resumePage` the reader was (0...1) — vertical mode
    /// restores the exact scroll position, not just the page top.
    let resumeFraction: Double?
    /// Tracking identity for this manga, if matched. Lets the reader push chapter
    /// progress without re-matching. nil ⇒ local-only read tracking.
    let match: MangaMatch?

    /// Whether the chapters are text, so which reader opens.
    @MainActor var isNovel: Bool { ModuleManager.shared.modules.first { $0.id == moduleId }?.isNovel == true }
}

/// One "Continue Reading" entry — the user's last position in a manga.
struct MangaReadingItem: Codable, Identifiable, Equatable {
    var id: String { mangaHref }
    let mangaTitle: String
    let mangaHref: String
    let coverImage: String
    let moduleId: String
    let chapterHref: String
    let chapterName: String
    let chapterNumber: Double
    var pageIndex: Int
    var totalPages: Int
    /// Position within the page (0...1) at save time; refines vertical resume.
    var pageFraction: Double
    var lastReadAt: Date
    /// A novel has no pages: it is counted as 100 of them, one per percent read.
    var isNovel = false

    /// "Page 3 of 20", or how much of a novel's chapter has been read.
    var positionText: String {
        if isNovel { return (Double(pageIndex + 1) / 100).formatted(.percent.precision(.fractionLength(0))) }
        return String(localized: "reader.page_of \(min(pageIndex + 1, max(totalPages, 1))) \(totalPages)")
    }

    init(mangaTitle: String, mangaHref: String, coverImage: String, moduleId: String,
         chapterHref: String, chapterName: String, chapterNumber: Double,
         pageIndex: Int, totalPages: Int, pageFraction: Double = 0, lastReadAt: Date, isNovel: Bool = false) {
        self.mangaTitle = mangaTitle
        self.mangaHref = mangaHref
        self.coverImage = coverImage
        self.moduleId = moduleId
        self.chapterHref = chapterHref
        self.chapterName = chapterName
        self.chapterNumber = chapterNumber
        self.pageIndex = pageIndex
        self.totalPages = totalPages
        self.pageFraction = pageFraction
        self.lastReadAt = lastReadAt
        self.isNovel = isNovel
    }

    private enum CodingKeys: String, CodingKey {
        case mangaTitle, mangaHref, coverImage, moduleId, chapterHref,
             chapterName, chapterNumber, pageIndex, totalPages, pageFraction, lastReadAt, isNovel
    }

    /// Decode-compat: items persisted before pageFraction or isNovel existed get their defaults.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mangaTitle = try c.decode(String.self, forKey: .mangaTitle)
        mangaHref = try c.decode(String.self, forKey: .mangaHref)
        coverImage = try c.decode(String.self, forKey: .coverImage)
        moduleId = try c.decode(String.self, forKey: .moduleId)
        chapterHref = try c.decode(String.self, forKey: .chapterHref)
        chapterName = try c.decode(String.self, forKey: .chapterName)
        chapterNumber = try c.decode(Double.self, forKey: .chapterNumber)
        pageIndex = try c.decode(Int.self, forKey: .pageIndex)
        totalPages = try c.decode(Int.self, forKey: .totalPages)
        pageFraction = try c.decodeIfPresent(Double.self, forKey: .pageFraction) ?? 0
        lastReadAt = try c.decode(Date.self, forKey: .lastReadAt)
        isNovel = try c.decodeIfPresent(Bool.self, forKey: .isNovel) ?? false
    }
}

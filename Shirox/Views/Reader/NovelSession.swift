#if !os(tvOS)
import Combine
import Kingfisher
import SwiftUI

/// One novel being read: the chapter open, its text and how far in the reading is. The iOS reader
/// and the Mac's draw it; this loads chapters, saves the place for Continue Reading and marks
/// chapters read.
@MainActor
final class NovelSession: ObservableObject {
    let context: ReaderContext
    @Published private(set) var chapterIndex: Int
    @Published private(set) var paragraphs: [[NovelRun]] = []
    /// The chapter's pictures as they load; an empty one couldn't be.
    @Published private(set) var images: [URL: PlatformImage] = [:]
    @Published private(set) var isLoading = true
    @Published private(set) var errorText: String?
    @Published private var attempt = 0
    /// How much of the chapter has been read, set as it scrolls or a page turns.
    @Published var percent = 0 {
        didSet {
            guard percent != oldValue else { return }
            if percent >= 99 { markRead(chapterIndex) }
            scheduleSave()
        }
    }
    /// The first character on screen. It stays the same place when the font, size or mode changes.
    var position = 0
    /// How far down its line the screen starts, which for a picture can be most of a screen.
    var lineOffset: CGFloat = 0
    /// Off while new text is set in type and brought to its place: until then the view is at its
    /// top, or its end when empty, and neither is where the reader is.
    var isPlaced = false
    #if os(macOS)
    weak var textView: NSTextView?
    #else
    weak var textView: UITextView?
    #endif

    private var length = 0
    /// Where to open the chapter, 0...1, until its length in characters is known.
    private var resume: Double?
    private var markedRead: Set<Int> = []
    private var saveTask: Task<Void, Never>?
    private var arrived: [URL: PlatformImage] = [:]
    private var showTask: Task<Void, Never>?

    init(context: ReaderContext) {
        self.context = context
        chapterIndex = min(max(context.chapterIndex, 0), max(context.chapters.count - 1, 0))
        resume = context.resumeFraction ?? 0
    }

    var chapter: MangaChapter? { context.chapters.indices.contains(chapterIndex) ? context.chapters[chapterIndex] : nil }
    var hasNext: Bool { chapterIndex + 1 < context.chapters.count }
    var hasPrevious: Bool { chapterIndex > 0 }
    /// Changes when there is something to load.
    var loadID: String { "\(chapterIndex)-\(attempt)" }

    var title: String { chapter?.displayName ?? "" }
    /// "Chapter 5" over a title that doesn't say so itself.
    var label: String? {
        guard let chapter, !chapter.displayName.contains(chapter.label) else { return nil }
        return String(localized: "shared.chapter \(chapter.label)")
    }
    var sample: (title: String, body: [[NovelRun]]) { (title, Array(paragraphs.filter { $0.first?.image == nil }.prefix(3))) }

    func load() async {
        isLoading = true
        errorText = nil
        paragraphs = []
        showTask?.cancel()
        showTask = nil
        arrived = [:]
        images = [:]
        percent = 0
        position = 0
        length = 0
        guard let chapter else {
            errorText = String(localized: "common.no_chapters_found")
            isLoading = false
            return
        }
        var page: URL?
        do {
            let html = try await CloudflareBypassManager.shared.pastWall {
                try await JSEngine.shared.novelText(url: chapter.href)
            }
            guard !Task.isCancelled else { return }
            page = ModuleDefinition.webURL(forHref: chapter.href, baseUrl: ModuleManager.shared.modules.first { $0.id == context.moduleId }?.baseUrl)
            paragraphs = NovelHTML.paragraphs(from: html, page: page)
            if paragraphs.isEmpty { errorText = String(localized: "reader.no_text_found") }
        } catch {
            guard !Task.isCancelled else { return }
            errorText = error.localizedDescription
        }
        isLoading = false
        await loadImages(from: page)
    }

    /// The text is there to read meanwhile.
    private func loadImages(from page: URL?) async {
        let origin = page.flatMap { page in page.host.map { "\(page.scheme ?? "https")://\($0)/" } } ?? ""
        await withTaskGroup(of: Void.self) { group in
            for url in Set(paragraphs.joined().compactMap(\.image)) {
                group.addTask { await self.loadImage(url, referer: origin) }
            }
        }
    }

    private func loadImage(_ url: URL, referer: String) async {
        let options: KingfisherOptionsInfo = [
            .requestModifier(KingfisherImageCache.modifier(for: url, referer: referer)),
            // Sharp on any screen, without a scan's full size in memory.
            .processor(DownsamplingImageProcessor(size: CGSize(width: 2_000, height: 2_000))),
            .scaleFactor(1), .backgroundDecode, .cacheOriginalImage
        ]
        let source = KingfisherImageCache.source(for: url, cacheKey: url.absoluteString)
        let image: PlatformImage? = await withCheckedContinuation { continuation in
            KingfisherManager.shared.retrieveImage(with: source, options: options) {
                continuation.resume(returning: try? $0.get().image)
            }
        }
        guard !Task.isCancelled else { return }
        arrived[url] = image ?? PlatformImage()
        // Together with the others of the moment: each time the whole chapter is set in type again.
        guard showTask == nil else { return }
        showTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled, let self else { return }
            images = arrived
            showTask = nil
        }
    }

    func retry() { attempt += 1 }

    /// Going on to a later chapter means the one before it is read, as in the manga reader.
    func open(_ index: Int) {
        guard context.chapters.indices.contains(index), index != chapterIndex else { return }
        save()
        if index > chapterIndex { markRead(chapterIndex) }
        isLoading = true
        paragraphs = []
        length = 0
        resume = 0
        chapterIndex = index
        showOnDiscord()
    }

    /// The chapter is set in type, `length` characters long: the place to open it at is known.
    func place(inLength length: Int) {
        self.length = length
        guard let resume else { return }
        position = Int((resume * Double(length)).rounded())
        lineOffset = 0
        self.resume = nil
    }

    func save() {
        saveTask?.cancel()
        guard length > 0, resume == nil, let chapter else { return }
        MangaProgressManager.shared.saveProgress(MangaReadingItem(
            mangaTitle: context.mangaTitle, mangaHref: context.mangaHref, coverImage: context.coverImage,
            moduleId: context.moduleId, chapterHref: chapter.href, chapterName: chapter.displayName,
            chapterNumber: chapter.number, pageIndex: max(percent - 1, 0), totalPages: 100,
            pageFraction: min(Double(position) / Double(length), 1), lastReadAt: .now, isNovel: true))
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    /// Records the chapter as read locally, in the library, and on a linked tracker.
    private func markRead(_ index: Int) {
        guard context.chapters.indices.contains(index), markedRead.insert(index).inserted else { return }
        let chapter = context.chapters[index]
        MangaProgressManager.shared.markChapterRead(mangaHref: context.mangaHref, chapterHref: chapter.href)
        Task {
            await MangaTrackingCoordinator.shared.record(
                match: context.match, mangaHref: context.mangaHref, moduleId: context.moduleId,
                chapterNumber: chapter.number, title: context.mangaTitle, coverImage: context.coverImage)
        }
    }

    func showOnDiscord() {
        DiscordPresence.shared.updateManga(title: context.mangaTitle, chapter: chapter?.displayName,
                                           volume: nil, coverURL: context.coverImage)
    }
}

extension ArtworkTint {
    /// The accent for a novel's page, deepened on a light one so it stays readable.
    func novelAccent(dark: Bool) -> Color {
        if let chosen = AppTint.current.color { return chosen }
        if accentHSB.y < 0.1 { return dark ? .white : .black }
        if dark { return accent }
        return Color(hue: accentHSB.x, saturation: max(accentHSB.y, 0.6), brightness: min(accentHSB.z, 0.62))
    }
}
#endif

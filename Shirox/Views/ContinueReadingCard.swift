#if !os(tvOS)
import SwiftUI

/// "Continue Reading" row on Home: one card per manga with the last-read
/// chapter/page. Tapping re-activates the manga's module if needed, re-fetches
/// the chapter list (so prev/next works in the reader), then opens the reader
/// at the saved page.
struct ContinueReadingSection: View {
    let items: [MangaReadingItem]
    /// Owned by HomeView, drives its fullScreenCover.
    @Binding var readerContext: ReaderContext?
    @State private var loadingHref: String?
    /// The manga whose page "View Details" opens. Owned by HomeView, which pushes it from
    /// outside its ScrollView.
    @Binding var detailItem: MangaReadingItem?
    @Environment(\.cinematicRows) private var cinematic

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HomeRowHeader(title: String(localized: "shared.continue_reading")) {
                NavigationLink { ContinueReadingPage() } label: { SeeAllLabel() }
                    .pressable()
            }

            HomeShelf(items: Array(items.prefix(20))) { item in
                ContinueReadingLink(item: item, readerContext: $readerContext, detailItem: $detailItem,
                                    loadingHref: $loadingHref) {
                    ContinueReadingCardDisplay(item: item, isLoading: loadingHref == item.mangaHref)
                }
                .buttonStyle(.plain)
                .frame(width: cinematic ? 150 : 120)
            }
        }
    }
}

/// What tapping and holding a Continue Reading item does, whatever it looks like.
struct ContinueReadingLink<Label: View>: View {
    let item: MangaReadingItem
    @Binding var readerContext: ReaderContext?
    @Binding var detailItem: MangaReadingItem?
    /// The manga being opened, one at a time.
    @Binding var loadingHref: String?
    /// Shows what holding the item offers in a button beside it too.
    var hasMenuButton = false
    @ViewBuilder let label: () -> Label

    var body: some View {
        if hasMenuButton {
            HStack(spacing: 0) {
                link
                ContinueMenuButton { menuItems }
            }
        } else {
            link
        }
    }

    private var link: some View {
        Button { open(item) } label: { label() }
            .contextMenu { menuItems }
    }

    @ViewBuilder private var menuItems: some View {
        Button { openDetails(item) } label: {
            SwiftUI.Label("shared.view_details", icon: "list.bullet.below.rectangle")
        }
        Button(role: .destructive) {
            withAnimation { MangaProgressManager.shared.remove(item) }
        } label: {
            SwiftUI.Label("common.remove", icon: "xmark.circle")
        }
    }

    /// Makes the manga's module the active one — the manga page and the reader both load through it.
    private func activateModule(for item: MangaReadingItem) async -> Bool {
        guard let module = ModuleManager.shared.modules.first(where: { $0.id == item.moduleId }) else {
            ToastManager.shared.show(message: String(localized: "shared.module_no_longer_installed"), type: .error)
            return false
        }
        if ModuleManager.shared.moduleReadyId != module.id {
            guard await ModuleManager.shared.selectAndAwaitReady(module) else {
                ToastManager.shared.show(message: String(localized: "shared.failed_to_load \(module.sourceName)"), type: .error)
                return false
            }
        }
        return true
    }

    private func openDetails(_ item: MangaReadingItem) {
        guard loadingHref == nil else { return }
        loadingHref = item.mangaHref
        Task {
            defer { loadingHref = nil }
            if await activateModule(for: item) { detailItem = item }
        }
    }

    private func open(_ item: MangaReadingItem) {
        guard loadingHref == nil else { return }
        loadingHref = item.mangaHref
        Task {
            defer { loadingHref = nil }
            guard await activateModule(for: item) else { return }
            do {
                let chapters = try await JSEngine.shared.mangaChapters(url: item.mangaHref)
                guard !chapters.isEmpty else {
                    ToastManager.shared.show(message: String(localized: "common.no_chapters_found"), type: .error)
                    return
                }
                let idx = chapters.firstIndex(where: { $0.href == item.chapterHref }) ?? 0
                let isResume = chapters[idx].href == item.chapterHref
                readerContext = ReaderContext(
                    mangaTitle: item.mangaTitle,
                    mangaHref: item.mangaHref,
                    coverImage: item.coverImage,
                    moduleId: item.moduleId,
                    chapters: chapters,
                    chapterIndex: idx,
                    resumePage: isResume ? item.pageIndex : nil,
                    resumeFraction: isResume ? item.pageFraction : nil,
                    match: MangaMatchManager.shared.cachedMatch(mangaHref: item.mangaHref)
                )
            } catch {
                ToastManager.shared.show(message: String(localized: "shared.failed_to_load_chapters"), type: .error)
            }
        }
    }
}

// MARK: - Card display (pure visual)

struct ContinueReadingCardDisplay: View {
    let item: MangaReadingItem
    var isLoading = false

    private var progressLabel: String {
        if item.isNovel { return "\(item.chapterName) • \(item.positionText)" }
        let page = min(item.pageIndex + 1, max(item.totalPages, 1))
        return "\(item.chapterName) • \(page)/\(item.totalPages)"
    }

    private var progressFraction: Double {
        MangaProgressManager.progressFraction(pageIndex: item.pageIndex, totalPages: item.totalPages)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.clear
                .aspectRatio(2 / 3, contentMode: .fit)
                .overlay(
                    CachedAsyncImage(urlString: item.coverImage)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                )
                .overlay(
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.55),
                            .init(color: .black.opacity(0.8), location: 1)
                        ],
                        startPoint: .top, endPoint: .bottom
                    )
                )
                .overlay(alignment: .bottomLeading) {
                    HStack(spacing: 4) {
                        IconView("book.fill")
                            .font(.system(size: 8, weight: .bold))
                        Text(progressLabel)
                            .font(.caption2.weight(.medium))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                }
                .overlay(alignment: .bottom) {
                    if progressFraction > 0 {
                        // Inset by the card's corner radius and lifted off the edge: along the
                        // very bottom the rounded corners cut the ends off, and a bar nearly full
                        // looked full.
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.25))
                                Capsule().fill(Color.primary)
                                    .frame(width: max(geo.size.width * progressFraction, 3))
                                    .shadow(color: Color.primary.opacity(0.5), radius: 3, x: 0, y: 0)
                            }
                        }
                        .frame(height: 3)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 4)
                    }
                }
                .overlay {
                    if isLoading {
                        ZStack {
                            Color.black.opacity(0.35)
                            ProgressView().tint(.white)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .shadow(color: .black.opacity(0.3), radius: 6, x: 0, y: 3)

            Text(item.mangaTitle)
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
    }
}
#endif

#if !os(tvOS)
import SwiftUI

/// Everything being watched, under one another: a tap goes on where it stopped.
struct ContinueWatchingList: View {
    @Binding var navTarget: ContinueWatchingNavTarget?
    /// The first one large, on the iPhone's Home.
    var leads = false
    @ObservedObject private var manager = ContinueWatchingManager.shared

    var body: some View {
        ContinueStack(items: manager.items, leads: leads) { item, isLead in
            ContinueWatchingLink(item: item, navTarget: $navTarget, hasMenuButton: !isLead) {
                ContinueEntry(title: item.mediaTitle, detail: detail(of: item), state: state(of: item),
                              progress: progress(of: item), symbol: "play.fill", imageRatio: 16 / 9, isLead: isLead) {
                    ContinueWatchingImage(item: item)
                }
            }
        }
    }

    private func isStarted(_ item: ContinueWatchingItem) -> Bool { !item.streamUrl.isEmpty && item.totalSeconds > 0 }

    private func detail(of item: ContinueWatchingItem) -> String {
        String(localized: "common.episode \(item.isCaughtUp ? item.availableEpisodes ?? item.episodeNumber : item.episodeNumber)")
    }

    private func state(of item: ContinueWatchingItem) -> String {
        if item.isCaughtUp { return String(localized: "shared.caught_up") }
        guard isStarted(item) else { return String(localized: "shared.up_next") }
        let minutes = max(Int(((item.totalSeconds - item.watchedSeconds) / 60).rounded(.up)), 1)
        return String(localized: "shared.min_left \(minutes)")
    }

    private func progress(of item: ContinueWatchingItem) -> Double? {
        isStarted(item) ? min(item.watchedSeconds / item.totalSeconds, 1) : nil
    }
}

/// Everything being read, the same way.
struct ContinueReadingList: View {
    @Binding var readerContext: ReaderContext?
    @Binding var detailItem: MangaReadingItem?
    var leads = false
    @State private var loadingHref: String?
    @ObservedObject private var manager = MangaProgressManager.shared

    var body: some View {
        ContinueStack(items: manager.items, leads: leads) { item, isLead in
            ContinueReadingLink(item: item, readerContext: $readerContext, detailItem: $detailItem,
                                loadingHref: $loadingHref, hasMenuButton: !isLead) {
                ContinueEntry(title: item.mangaTitle, detail: item.chapterName,
                              state: String(localized: "reader.page_of \(min(item.pageIndex + 1, max(item.totalPages, 1))) \(item.totalPages)"),
                              progress: MangaProgressManager.progressFraction(pageIndex: item.pageIndex, totalPages: item.totalPages),
                              symbol: "book.fill", imageRatio: 2 / 3, isLead: isLead, isLoading: loadingHref == item.mangaHref) {
                    CachedAsyncImage(urlString: item.coverImage)
                }
            }
        }
    }
}

// MARK: - Pages

/// Continue Watching's See All.
struct ContinueWatchingPage: View {
    @State private var navTarget: ContinueWatchingNavTarget?

    var body: some View {
        ScrollView {
            ContinueWatchingList(navTarget: $navTarget)
                .padding(.vertical, 12)
        }
        .softScrollEdges()
        .navigationTitle("shared.continue_watching")
        .continueWatchingNavigation($navTarget)
    }
}

/// Continue Reading's See All.
struct ContinueReadingPage: View {
    @State private var readerContext: ReaderContext?
    @State private var detailItem: MangaReadingItem?

    var body: some View {
        ScrollView {
            ContinueReadingList(readerContext: $readerContext, detailItem: $detailItem)
                .padding(.vertical, 12)
        }
        .softScrollEdges()
        .navigationTitle("shared.continue_reading")
        .continueReadingNavigation(readerContext: $readerContext, detailItem: $detailItem)
    }
}

extension View {
    /// Opens the reader and the manga's page for Continue Reading. Attach outside the ScrollView,
    /// where a navigation destination is honoured.
    func continueReadingNavigation(readerContext: Binding<ReaderContext?>, detailItem: Binding<MangaReadingItem?>) -> some View {
        navigationDestinationCompat(item: detailItem) { item in
            MangaDetailView(item: SearchItem(title: item.mangaTitle, image: item.coverImage, href: item.mangaHref),
                            moduleId: item.moduleId.isEmpty ? nil : item.moduleId)
        }
        #if os(iOS)
        .fullScreenCover(item: readerContext) { MangaReaderView(context: $0) }
        #else
        // The reader opens in a window of its own.
        .onChangeOf(readerContext.wrappedValue?.id) { _ in
            guard let context = readerContext.wrappedValue else { return }
            MacReaderWindowManager.shared.open(context)
            readerContext.wrappedValue = nil
        }
        #endif
    }
}

// MARK: - Pieces

/// One column on a phone, more where there's room, with the first item large over them if it leads.
private struct ContinueStack<Item: Identifiable, Row: View>: View {
    let items: [Item]
    let leads: Bool
    @ViewBuilder let row: (_ item: Item, _ isLead: Bool) -> Row

    var body: some View {
        VStack(spacing: 18) {
            if leads, let first = items.first {
                row(first, true)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 24)], spacing: 14) {
                ForEach(leads ? Array(items.dropFirst()) : items) { row($0, false) }
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
    }
}

/// How a title in progress looks: a picture with its title, episode and what's left beside it, or a
/// large picture with those on it.
private struct ContinueEntry<Picture: View>: View {
    let title: String
    let detail: String
    let state: String
    let progress: Double?
    let symbol: String
    let imageRatio: CGFloat
    let isLead: Bool
    var isLoading = false
    @ViewBuilder let picture: () -> Picture
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    /// Lower where it's an iPad's or a Mac's width, or it would take the whole screen.
    private var leadRatio: CGFloat {
        DetailLayoutSetting.usesCinematic(enabled: true, horizontalSizeClass: horizontalSizeClass) ? 2.2 : 4 / 3
    }

    var body: some View {
        if isLead { lead } else { row }
    }

    private var row: some View {
        HStack(spacing: 14) {
            Color.clear
                .frame(width: imageRatio > 1 ? 136 : 58, height: imageRatio > 1 ? 136 / imageRatio : 58 / imageRatio)
                .overlay { picture() }
                .overlay { if isLoading { busy } }
                .clipShape(RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(2)
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: 8) {
                    if let progress {
                        ContinueBar(progress: progress).frame(width: 56)
                    }
                    Text(state)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var lead: some View {
        Color.clear
            .aspectRatio(leadRatio, contentMode: .fit)
            .overlay { picture() }
            .overlay {
                LinearGradient(stops: [.init(color: .black.opacity(0), location: 0.25), .init(color: .black.opacity(0.6), location: 0.65),
                                       .init(color: .black.opacity(0.9), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .bottom) {
                HStack(alignment: .bottom, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(title)
                            .font(.title2.weight(.heavy))
                            .lineLimit(2)
                        Text(detail)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        HStack(spacing: 10) {
                            if let progress { ContinueBar(progress: progress) }
                            Text(state)
                                .font(.footnote.weight(.semibold))
                                .fixedSize()
                        }
                    }
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    IconView(symbol)
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(width: 52, height: 52)
                        .background(.white, in: Circle())
                        .accessibilityHidden(true)
                }
                .foregroundStyle(.white)
                .padding(16)
            }
            .overlay { if isLoading { busy } }
            .clipShape(RoundedRectangle(cornerRadius: 20))
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
    }

    private var busy: some View {
        ZStack {
            Color.black.opacity(0.4)
            ProgressView().tint(.white)
        }
    }
}

private struct ContinueBar: View {
    let progress: Double

    var body: some View {
        Capsule().fill(Color.primary.opacity(0.25))
            .overlay(alignment: .leading) {
                GeometryReader { geo in
                    Capsule().fill(Color.primary).frame(width: max(geo.size.width * progress, 4))
                }
            }
            .frame(height: 4)
            .accessibilityHidden(true)
    }
}
#endif

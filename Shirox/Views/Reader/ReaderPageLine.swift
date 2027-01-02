#if !os(tvOS)
import Kingfisher
import SwiftUI

/// The new reader's page slider: a line, and while a finger is on it the pages around that
/// place. The reader moves once the finger lifts, so passing a page doesn't load it.
struct ReaderPageLine: View {
    let pages: [String]
    let page: Int
    /// Page 1 is on the right.
    let runsRightToLeft: Bool
    let referer: String
    let accent: Color
    @Binding var draggedPage: Int?
    var onPick: (Int) -> Void

    @GestureState private var isPressed = false

    private var shownPage: Int { draggedPage ?? page }

    private var progress: CGFloat {
        pages.count > 1 ? CGFloat(shownPage) / CGFloat(pages.count - 1) : 1
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: runsRightToLeft ? .trailing : .leading) {
                Capsule().fill(Color.white.opacity(0.3))
                Capsule().fill(accent)
                    .frame(width: max(geo.size.width * progress, 6))
            }
            .frame(height: draggedPage == nil ? 5 : 9)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isPressed) { _, pressed, _ in pressed = true }
                    .onChanged { draggedPage = Self.page(at: $0.location.x / geo.size.width, count: pages.count, runsRightToLeft: runsRightToLeft) }
                    .onEnded {
                        onPick(Self.page(at: $0.location.x / geo.size.width, count: pages.count, runsRightToLeft: runsRightToLeft))
                        draggedPage = nil
                    }
            )
            .animation(.easeOut(duration: 0.15), value: draggedPage)
        }
        .frame(height: 44)
        // A drag the system takes over never ends, which left the pages up.
        .onChangeOf(isPressed) { pressed in
            if !pressed { draggedPage = nil }
        }
        .accessibilityElement()
        .accessibilityLabel("reader.page \(shownPage + 1)")
        .accessibilityValue("reader.page_of \(shownPage + 1) \(pages.count)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onPick(min(page + 1, pages.count - 1))
            case .decrement: onPick(max(page - 1, 0))
            @unknown default: break
            }
        }
    }

    /// The page under a finger `x` along the line, 0 at its left end and 1 at its right.
    static func page(at x: CGFloat, count: Int, runsRightToLeft: Bool) -> Int {
        guard count > 1 else { return 0 }
        let along = min(max(runsRightToLeft ? 1 - x : x, 0), 1)
        return Int((along * CGFloat(count - 1)).rounded())
    }
}

/// The pages either side of the one a finger is at on the page line, that one larger.
struct ReaderPageStrip: View {
    let pages: [String]
    let page: Int
    let runsRightToLeft: Bool
    let referer: String
    let accent: Color

    var body: some View {
        let around = Array(page - 3...page + 3)
        HStack(alignment: .bottom, spacing: 7) {
            ForEach(runsRightToLeft ? around.reversed() : around, id: \.self) { index in
                let isCurrent = index == page
                Group {
                    if pages.indices.contains(index) {
                        ReaderPageThumbnail(urlString: pages[index], referer: referer)
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(isCurrent ? accent : .clear, lineWidth: 3)
                            )
                    } else {
                        Color.clear
                    }
                }
                .frame(width: isCurrent ? 74 : 44, height: isCurrent ? 108 : 64)
                .opacity(isCurrent ? 1 : 0.65)
            }
        }
        .frame(maxWidth: .infinity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A small page, from the images the reader itself shows and keeps.
private struct ReaderPageThumbnail: View {
    let urlString: String
    let referer: String
    @State private var image: PlatformImage?

    var body: some View {
        Color(white: 0.16)
            .overlay(alignment: .top) {
                if let image {
                    Self.view(of: image).resizable().scaledToFill()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .task(id: urlString) { await load() }
    }

    private static func view(of image: PlatformImage) -> Image {
        #if os(macOS)
        Image(nsImage: image)
        #else
        Image(uiImage: image)
        #endif
    }

    private func load() async {
        guard let url = URL(string: urlString) else { return }
        #if os(macOS)
        let options: KingfisherOptionsInfo = [.requestModifier(KingfisherImageCache.modifier(for: url, referer: referer))]
        #else
        let options = ReaderPageView.imageOptions(referer: referer, for: url)
        #endif
        if let cached = ImageCache.default.retrieveImageInMemoryCache(forKey: urlString, options: options) {
            image = cached
            return
        }
        // Only pages the finger stops at are fetched, not all it passes.
        try? await Task.sleep(nanoseconds: 200_000_000)
        guard !Task.isCancelled else { return }
        let source = KingfisherImageCache.source(for: url, cacheKey: urlString)
        image = await withCheckedContinuation { (cont: CheckedContinuation<PlatformImage?, Never>) in
            KingfisherManager.shared.retrieveImage(with: source, options: options) {
                cont.resume(returning: try? $0.get().image)
            }
        }
    }
}

#if os(iOS)
/// Every chapter, opened at the one being read.
struct ReaderChapterList: View {
    let chapters: [MangaChapter]
    let current: Int
    var onPick: (Int) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    ForEach(Array(chapters.enumerated()), id: \.offset) { index, chapter in
                        Button {
                            dismiss()
                            if index != current { onPick(index) }
                        } label: {
                            HStack(spacing: 12) {
                                Text(chapter.displayName)
                                    .font(.body.weight(index == current ? .bold : .regular))
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 0)
                                if index == current {
                                    IconView("checkmark").font(.body.weight(.bold))
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(index == current ? .isSelected : [])
                        .id(index)
                    }
                }
                .listStyle(.plain)
                .onAppear { proxy.scrollTo(current, anchor: .center) }
            }
            .navigationTitle("detail.chapters_menu")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("common.done") { dismiss() }
                }
            }
        }
    }
}
#endif
#endif

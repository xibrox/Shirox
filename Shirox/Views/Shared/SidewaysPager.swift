import SwiftUI

#if !os(tvOS)
/// Pages beside one another, such as Home's lists or the Library's kinds, which follow the finger
/// from one to the next. Before iOS 17 there's only the picked one, and its tab to pick another.
struct SidewaysPager<ID: Hashable, Page: View>: View {
    let ids: [ID]
    @Binding var selection: ID
    let size: CGSize
    @ViewBuilder let page: (ID) -> Page

    /// The page the ones beside are built around: the one showing, once it has settled.
    @State private var settled: ID?
    /// Where the row of pages is scrolled to.
    @State private var scrolled: ID?

    var body: some View {
        if #available(iOS 17, macOS 14, *), ids.count > 1 {
            row
        } else {
            page(selection)
                .id(selection)
                .transition(.opacity)
        }
    }

    @available(iOS 17, macOS 14, *)
    private var row: some View {
        let middle = ids.firstIndex { $0 == settled } ?? ids.firstIndex(of: selection) ?? 0
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(Array(ids.enumerated()), id: \.element) { index, id in
                    ZStack {
                        // The ones beside are there before the swipe. Farther ones would only take memory.
                        if abs(index - middle) <= 1 || id == selection { page(id) }
                    }
                    .frame(width: size.width, height: size.height)
                    .clipped()
                    // Clipping only hides what sticks out. The artwork behind the page beside still
                    // took the presses along this one's edge, where the play buttons are.
                    .contentShape(Rectangle())
                    .id(id)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $scrolled)
        .onChangeOf(scrolled) { id in
            if let id, id != selection { selection = id }
        }
        // Picked by its tab. Past others, which aren't built, it goes there at once.
        .onChangeOf(selection) { id in
            guard let scrolled, scrolled != id else { return }
            withAnimation(ids.areBeside(scrolled, id) ? .easeInOut(duration: 0.3) : nil) { self.scrolled = id }
        }
        .onAppear(perform: place)
        // Turned or resized, it would stay at its distance, between two pages.
        .onChangeOf(size.width) { _ in place() }
        // A page that joins the row moves the others along, and the scroll view would stay where
        // it was, a page off.
        .id(ids)
        .hideScrollEdgeEffect()
        // Building a page takes a moment, which would show while the last one still slides.
        .task(id: selection) {
            guard (try? await Task.sleep(nanoseconds: 400_000_000)) != nil else { return }
            settled = selection
        }
    }

    /// Puts the row at the page picked. It takes a position only once it's laid out, and only a
    /// changed one.
    private func place() {
        let id = selection
        scrolled = nil
        DispatchQueue.main.async { scrolled = id }
    }
}

extension Array where Element: Equatable {
    func areBeside(_ one: Element, _ other: Element) -> Bool {
        guard let index = firstIndex(of: one), let otherIndex = firstIndex(of: other) else { return false }
        return abs(index - otherIndex) == 1
    }
}
#endif

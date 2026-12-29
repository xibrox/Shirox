import SwiftUI

#if os(iOS)
/// The Library and Downloads on an iPhone: a wall of posters from edge to edge, the first one large
/// and the rest in two uneven columns.
struct PosterWall<Item, ID: Hashable, Tile: View>: View {
    let items: [Item]
    let id: KeyPath<Item, ID>
    let width: CGFloat
    /// The large tile grows until the wall is at least this tall, so a few titles don't leave the
    /// rest of the screen black.
    var fillHeight: CGFloat = 0
    /// The tile for an item at a size; `isLead` is the large one.
    @ViewBuilder let tile: (_ item: Item, _ size: CGSize, _ isLead: Bool) -> Tile

    private let gap: CGFloat = 2

    /// The items in columns: all but the large one, and but the last when it would be alone in
    /// its row.
    private var paired: ArraySlice<Item> {
        let rest = items.dropFirst()
        return rest.count.isMultiple(of: 2) ? rest : rest.dropLast()
    }

    var body: some View {
        VStack(spacing: gap) {
            if let lead = items.first {
                tile(lead, CGSize(width: width, height: Self.leadHeight(count: items.count, width: width, gap: gap, fillHeight: fillHeight)), true)
            }
            HStack(alignment: .top, spacing: gap) {
                column(0)
                column(1)
            }
            if items.count > 1, items.count.isMultiple(of: 2), let last = items.last {
                tile(last, CGSize(width: width, height: width * Self.wideRatio), false)
            }
        }
    }

    private func column(_ column: Int) -> some View {
        let columnWidth = (width - gap) / 2
        let rows = Array(paired.enumerated().filter { $0.offset % 2 == column }.map(\.element).enumerated())
        return LazyVStack(spacing: gap) {
            ForEach(rows, id: (\(offset: Int, element: Item).element).appending(path: id)) { row, item in
                let ratio = Self.ratio(row: row, column: column, rows: rows.count)
                tile(item, CGSize(width: columnWidth, height: columnWidth * ratio), false)
            }
        }
        .frame(width: columnWidth)
    }

    /// The last tile's height for its width, when it fills a row by itself.
    nonisolated private static var wideRatio: CGFloat { 0.62 }

    nonisolated static func leadHeight(count: Int, width: CGFloat, gap: CGFloat, fillHeight: CGFloat) -> CGFloat {
        let rows = max(count - 1, 0) / 2
        let columnWidth = (width - gap) / 2
        var rest = (0..<rows).reduce(CGFloat(0)) { $0 + columnWidth * ratio(row: $1, column: 0, rows: rows) + gap }
        if count > 1, count.isMultiple(of: 2) { rest += width * wideRatio + gap }
        return max(width * 1.12, fillHeight - rest)
    }

    /// A tile's height for its width. The columns take turns being taller, so their edges never
    /// line up on the way down, and both end level.
    nonisolated static func ratio(row: Int, column: Int, rows: Int) -> CGFloat {
        if row == rows - 1, !rows.isMultiple(of: 2) { return 1.36 }
        return (row + column).isMultiple(of: 2) ? 1.5 : 1.22
    }
}

/// One title on the wall. How far along it is shows on its edge, and the large
/// one has a play button.
struct PosterWallTile: View {
    let title: String
    let imageURL: String
    var tvdbID: (id: Int, provider: ProviderType)?
    let size: CGSize
    let isLead: Bool
    /// "Ep 3 of 12", "12 episodes".
    let progressText: String
    let fraction: Double?
    /// How much of its bottom is under the tab bar, when it's the only one on the wall.
    var coveredHeight: CGFloat = 0
    /// It's at the very top of the page, and grows when the page is pulled down.
    var startsPage = false
    /// Resumes the episode it stopped in; nil when there's none to go on with.
    var onPlay: (() -> Void)?

    @State private var tint = ArtworkTint.neutral

    var body: some View {
        poster
            .frame(width: size.width, height: size.height)
            .overlay {
                LinearGradient(stops: [.init(color: shade.opacity(0), location: isLead ? 0.4 : 0.5),
                                       .init(color: shade.opacity(isLead ? 0.95 : 0.85), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .fillsOverscroll(size: size, top: startsPage)
            .overlay(alignment: .bottomLeading) { label }
            .overlay(alignment: .bottomLeading) {
                if let fraction, coveredHeight == 0 {
                    Rectangle()
                        .fill(isLead ? tint.accent : .white)
                        .frame(width: max(size.width * fraction, 3), height: 4)
                }
            }
            .contentShape(Rectangle())
    }

    private var shade: Color { isLead ? tint.shade : .black }

    @ViewBuilder private var poster: some View {
        if isLead {
            FullScreenArtwork(imageURL: imageURL,
                              tvdbID: tvdbID,
                              tint: $tint)
        } else {
            Color.black.overlay { CachedAsyncImage(urlString: imageURL) }.clipped()
        }
    }

    @ViewBuilder private var label: some View {
        if isLead {
            HStack(alignment: .bottom, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title)
                        .font(.system(size: 34, weight: .heavy))
                        .tracking(-0.9)
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)
                        .foregroundStyle(.white)
                    Text(progressText)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(tint.accent)
                }
                Spacer(minLength: 0)
                if let onPlay {
                    Button(action: onPlay) {
                        IconView("play.fill")
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(tint.onAccent)
                            .frame(width: 60, height: 60)
                            .background(tint.accent, in: Circle())
                    }
                    .pressable()
                    .accessibilityLabel("shared.play")
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24 + coveredHeight)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 15, weight: .bold))
                    .lineLimit(2)
                Text(progressText)
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .opacity(0.8)
                    .lineLimit(1)
            }
            .multilineTextAlignment(.leading)
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
    }
}

/// A full-screen page's name, large at the bar's left with no glass behind it.
struct BareBarTitle: ViewModifier {
    let title: LocalizedStringKey

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.toolbar {
                ToolbarItem(placement: .topBarLeading) { text }
                    .sharedBackgroundVisibility(.hidden)
            }
        } else {
            content.toolbar { ToolbarItem(placement: .topBarLeading) { text } }
        }
    }

    private var text: some View {
        Text(title)
            .font(.system(size: 26, weight: .heavy))
            .tracking(-0.6)
            .foregroundStyle(.white)
            .fixedSize()
            .padding(.leading, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The search field in a wall's header. Takes the keyboard as it appears.
struct WallSearchField: View {
    let prompt: LocalizedStringKey
    @Binding var text: String
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 10) {
            IconView("magnifyingglass").font(.system(size: 16, weight: .semibold))
            TextField(prompt, text: $text)
                .font(.system(size: 17))
                .focused($isFocused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .onAppear { isFocused = true }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .frame(height: 44)
        .background(.ultraThinMaterial, in: Capsule())
    }
}

extension View {
    /// Keeps a full-screen page's header and the bar above it readable: the artwork behind them is
    /// darkened at the top of the page, and blurred once text scrolls under it.
    func wallHeaderShade(topInset: CGFloat, isScrolled: Bool) -> some View {
        background {
            ZStack {
                LinearGradient(stops: [.init(color: .black.opacity(0.75), location: 0),
                                       .init(color: .black.opacity(0.5), location: 0.6),
                                       .init(color: .black.opacity(0), location: 1)],
                               startPoint: .top, endPoint: .bottom)
                    .opacity(isScrolled ? 0 : 1)
                HeaderBlur(tint: .black.opacity(0.25))
                    .opacity(isScrolled ? 1 : 0)
            }
            .padding(.top, -topInset)
            .padding(.bottom, -HeaderBlur.fade)
            .allowsHitTesting(false)
            .animation(.easeOut(duration: 0.2), value: isScrolled)
        }
    }

    /// Blurs what scrolls under the clock, on a page with no header of its own there.
    func clockBlur(isShown: Bool) -> some View {
        overlay {
            GeometryReader { geo in
                // Settings starts below the clock, the show pages behind it.
                let top = geo.frame(in: .global).minY
                HeaderBlur()
                    .frame(height: max(HeaderBlur.windowTopInset, top) + HeaderBlur.fade)
                    .offset(y: -top)
            }
            .opacity(isShown ? 1 : 0)
            .allowsHitTesting(false)
            .animation(.easeOut(duration: 0.2), value: isShown)
        }
    }

    /// On a scroll view's content that starts at the top of the screen: whether it has moved up by
    /// more than `distance`.
    func reportsScrolled(past distance: CGFloat, to isScrolled: Binding<Bool>) -> some View {
        background {
            GeometryReader { geo in
                Color.clear.preference(key: WallScrolledKey.self, value: geo.frame(in: .global).minY < -distance)
            }
        }
        .onPreferenceChange(WallScrolledKey.self) { isScrolled.wrappedValue = $0 }
    }
}

private struct WallScrolledKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}
#endif

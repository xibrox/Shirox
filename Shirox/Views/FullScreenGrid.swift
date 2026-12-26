import SwiftUI

/// Search and the See all lists on an iPhone in the full-screen design: small cards, three to a
/// row with the title under each poster, on a blur of the first one's artwork. Many titles have to
/// be on screen at once there, so they don't get the wall's large tiles.
extension View {
    /// Everywhere else this changes nothing, nor where `isActive` is false.
    func fullScreenGrid(imageURL: String = "", isActive: Bool = true) -> some View {
        #if os(iOS)
        modifier(FullScreenGridPage(imageURL: imageURL, isActive: isActive))
        #else
        self
        #endif
    }

    /// The blur for a grid inside such a page, which knows its titles when the page doesn't.
    func fullScreenGridGround(_ imageURL: String?) -> some View {
        #if os(iOS)
        modifier(FullScreenGridGround(imageURL: imageURL))
        #else
        self
        #endif
    }
}

#if os(iOS)
private struct FullScreenGridPage: ViewModifier {
    let imageURL: String
    let isActive: Bool
    @AppStorage(DetailLayoutSetting.fullScreenKey) private var isEnabled = true
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme

    private var isOn: Bool {
        isActive && DetailLayoutSetting.usesFullScreen(enabled: isEnabled, horizontalSizeClass: horizontalSizeClass)
    }

    // One tree for both looks: a branch would start the page over when the size class changes.
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { if isOn { ArtworkGround(imageURL: imageURL) } }
            .hideScrollEdgeEffect(isOn ? .bottom : [])
            .environment(\.colorScheme, isOn ? .dark : colorScheme)
            .environment(\.usesFullScreenGrid, isOn)
            .environment(\.usesFullScreenStates, isOn)
            .modifier(DarkBars(isActive: isOn))
    }
}

private struct FullScreenGridGround: ViewModifier {
    let imageURL: String?
    @Environment(\.usesFullScreenGrid) private var isOn

    func body(content: Content) -> some View {
        content.background { if isOn, let imageURL { ArtworkGround(imageURL: imageURL) } }
    }
}
#endif

private struct UsesFullScreenGridKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Set on the pages with `fullScreenGrid`: their cards and filters take its look.
    var usesFullScreenGrid: Bool {
        get { self[UsesFullScreenGridKey.self] }
        set { self[UsesFullScreenGridKey.self] = newValue }
    }
}

/// A grid of poster cards: `columns`, or the full-screen design's three.
struct CardGrid<Content: View>: View {
    let columns: [GridItem]
    @ViewBuilder let content: () -> Content
    @Environment(\.usesFullScreenGrid) private var isFullScreen

    var body: some View {
        LazyVGrid(columns: isFullScreen ? Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .top), count: 3) : columns,
                  spacing: isFullScreen ? 16 : 12, content: content)
            .padding(.horizontal, 16)
    }
}

/// A grid while it loads: empty cards in the full-screen design, a spinner otherwise.
struct CardGridLoading: View {
    @Environment(\.usesFullScreenGrid) private var isFullScreen

    var body: some View {
        if isFullScreen {
            CardGrid(columns: []) {
                ForEach(0..<15, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white.opacity(0.1))
                        .aspectRatio(2 / 3, contentMode: .fit)
                        .padding(.bottom, 22)
                }
            }
            .shimmer()
            .padding(.top, 8)
            .frame(maxHeight: .infinity, alignment: .top)
            .accessibilityElement()
            .accessibilityLabel("common.loading")
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// One title in such a grid.
struct CompactPosterCard<Poster: View>: View {
    let title: String
    var score: Int?
    @ViewBuilder let poster: () -> Poster
    @AppStorage(CardTitleSetting.hiddenKey) private var hidesTitle = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.white.opacity(0.08)
                .aspectRatio(2 / 3, contentMode: .fit)
                .overlay { poster() }
                .overlay(alignment: .topTrailing) {
                    if let score {
                        Text(verbatim: "\(score)%")
                            .font(.system(size: 11, weight: .bold))
                            .monospacedDigit()
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(.black.opacity(0.6), in: Capsule())
                            .padding(6)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            if !hidesTitle {
                CardTitle(title)
                    .font(.system(size: 13, weight: .semibold))
                    .multilineTextAlignment(.leading)
            }
        }
        .foregroundStyle(.white)
        .contentShape(Rectangle())
        .fullTitleContextMenu(title)
    }
}

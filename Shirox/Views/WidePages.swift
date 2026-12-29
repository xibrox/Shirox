import SwiftUI

#if !os(tvOS)
/// The artwork behind a page on an iPad or a Mac. A wide picture fills it; a poster, which would be
/// cropped to a strip, stands on the right over a blur of itself.
struct WideArtwork: View {
    let imageURL: String
    /// A wide picture to use instead, once it has loaded.
    var wideURL: String?
    /// The title, to look its wide artwork up when there's no `wideURL`.
    var media: Media?
    /// Where the colours found in it go.
    var tint: Binding<ArtworkTint>?
    /// TheTVDB's wide artwork, or AniList's banner where it has none.
    @State private var foundURL: String?
    /// Whether `imageURL` is taller than wide; nil until it's there.
    @State private var isPoster: Bool?
    @State private var hasWide = false
    /// Not while the wide picture may be about to take its place.
    @State private var showsPoster = false

    private var wide: String? {
        if let wideURL, !wideURL.isEmpty { return wideURL }
        if let foundURL { return foundURL }
        guard let media, usesTVDB(media) else { return nil }
        return TVDBMappingService.shared.getCachedArtwork(for: media.id, provider: media.provider).fanart
    }

    private func report(_ image: PlatformImage) {
        guard let tint, let found = ArtworkTint(image: image) else { return }
        withAnimation(.easeInOut(duration: 0.3)) { tint.wrappedValue = found }
    }

    private func usesTVDB(_ media: Media) -> Bool { media.usesTVDBArtwork && !media.isManga }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if !imageURL.isEmpty, !hasWide {
                    CachedAsyncImage(urlString: imageURL, onLoad: { image in
                        isPoster = image.size.height > image.size.width
                        report(image)
                    })
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .blur(radius: isPoster == true ? 50 : 0, opaque: true)
                        .overlay(Color.black.opacity(isPoster == true ? 0.35 : 0))
                        .opacity(isPoster == nil ? 0 : 1)
                    if isPoster == true, showsPoster {
                        let width = min(geo.size.width * 0.25, geo.size.height * 0.28)
                        CachedAsyncImage(urlString: imageURL)
                            .frame(width: width, height: width * 1.5)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .shadow(color: .black.opacity(0.5), radius: 24, y: 10)
                            .padding(.top, 96)
                            .padding(.trailing, 56)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                            .transition(.opacity)
                    }
                }
                if let wide {
                    CachedAsyncImage(urlString: wide, onLoad: { image in
                        hasWide = true
                        report(image)
                    })
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .opacity(hasWide ? 1 : 0)
                }
            }
        }
        .background(Color(white: 0.08))
        .accessibilityHidden(true)
        .task(id: media?.uniqueId) {
            if wide == nil, let media {
                let fanart = usesTVDB(media) ? await TVDBMappingService.shared.getArtwork(for: media.id, provider: media.provider).fanart : nil
                foundURL = fanart ?? media.bannerImage
            }
            if wide != nil { try? await Task.sleep(nanoseconds: 1_500_000_000) }
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { showsPoster = true }
        }
    }
}

/// The Library, Downloads and Upcoming on an iPad and a Mac, built like Home: one title over its
/// artwork, then the lists and the others under it.
struct WideWall<Backdrop: View, Hero: View, Rows: View>: View {
    /// The title at the top; a new one crossfades in. nil leaves the page to its rows, for a search
    /// or an empty list.
    let heroID: String?
    var heroFraction: CGFloat = 0.6
    nonisolated var onRefresh: (@Sendable () async -> Void)?
    @ViewBuilder let backdrop: () -> Backdrop
    @ViewBuilder let hero: () -> Hero
    @ViewBuilder let rows: () -> Rows
    @State private var leadingInset: CGFloat = 0

    var body: some View {
        CinematicPage(leadingInset: leadingInset, heroFraction: heroID == nil ? 0 : heroFraction,
                      minHeroHeight: heroID == nil ? 90 : 380, maxDim: 1, onRefresh: onRefresh) {
            ZStack {
                if let heroID {
                    backdrop().id(heroID).transition(.opacity)
                } else {
                    Color(white: 0.08)
                }
            }
            .animation(.easeInOut(duration: 0.35), value: heroID)
        } hero: {
            if let heroID {
                hero()
                    .padding(.horizontal, CinematicMetrics.margin)
                    // Clear of the toolbar when the window is short.
                    .padding(.top, 100)
                    .id(heroID)
                    .transition(.opacity)
            } else {
                // Nothing at all would drop the room it keeps under the toolbar.
                Color.clear.frame(height: 1)
            }
        } rows: {
            rows()
        }
        #if !os(macOS) && !targetEnvironment(macCatalyst)
        // A Mac keeps the sidebar's safe area, as on Home.
        .observeSafeAreaLeading($leadingInset)
        #endif
        .environment(\.usesFullScreenStates, true)
    }
}

/// How far along the title at the top is, under its name.
struct WideProgressLine: View {
    let text: String
    let fraction: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(text)
                .font(.headline)
                .foregroundStyle(.white.opacity(0.85))
            if let fraction {
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.25))
                    Capsule().fill(.white).frame(width: max(260 * min(fraction, 1), 4))
                }
                .frame(width: 260, height: 4)
                .accessibilityHidden(true)
            }
        }
    }
}

/// The white main button of a page like Home.
struct WideCapsuleLabel: View {
    let title: String
    var icon = "play.fill"

    var body: some View {
        HStack(spacing: 10) {
            IconView(icon).font(.system(size: 13, weight: .bold))
            Text(title).font(.system(size: 15, weight: .bold))
        }
        .foregroundStyle(Color.black)
        .padding(.horizontal, 26)
        .frame(height: 46)
        .background(Color.white, in: Capsule())
        .contentShape(Capsule())
    }
}
#endif

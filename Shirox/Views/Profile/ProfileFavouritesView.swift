import SwiftUI

struct ProfileFavouritesView: View {
    let favourites: [Media]?
    /// The full-screen page's width: the favourites are a poster wall there.
    var wallWidth: CGFloat?
    /// Called as a favourite comes on screen, so the ones after it can load.
    var onShow: (Media) -> Void = { _ in }

    @State private var targetMediaId: Int?

    /// On an iPad's or a Mac's page, which fits more to a row.
    @Environment(\.cinematicRows) private var isWide

    private var columns: [GridItem] {
        isWide ? [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 18, alignment: .top)]
            : Array(repeating: GridItem(.flexible(), spacing: 12), count: 3)
    }

    var body: some View {
        Group {
            if let anime = favourites, !anime.isEmpty {
                #if os(iOS)
                if let wallWidth {
                    wall(anime, width: wallWidth)
                } else {
                    grid(anime)
                }
                #else
                grid(anime)
                #endif
            } else {
                ContentUnavailableView("profile.no_favourites", systemImage: "heart.slash")
                    .frame(minHeight: wallWidth == nil ? nil : 260)
            }
        }
        .adaptiveSheet(item: $targetMediaId) { mid in
            AniListDetailView(mediaId: mid)
        }
    }

    private func grid(_ anime: [Media]) -> some View {
        LazyVGrid(columns: columns, spacing: 16) {
            ForEach(anime) { media in
                Button {
                    targetMediaId = media.id
                } label: {
                    AniListCardView(media: media)
                }
                .buttonStyle(PressStyle())
                .onAppear { onShow(media) }
            }
        }
        .padding(.vertical, 16)
        .padding(.horizontal, isWide ? CinematicMetrics.margin : 16)
    }

    #if os(iOS)
    private func wall(_ anime: [Media], width: CGFloat) -> some View {
        PosterWall(items: anime, id: \.id, width: width) { media, size, isLead in
            Button { targetMediaId = media.id } label: {
                PosterWallTile(title: media.title.displayTitle,
                               imageURL: media.coverImage.extraLarge ?? media.coverImage.large ?? "",
                               tvdbID: media.usesTVDBArtwork ? (media.id, media.provider) : nil,
                               size: size, isLead: isLead,
                               progressText: media.averageScore.map { "\($0)%" } ?? "", fraction: nil)
            }
            .buttonStyle(FullScreenPageStyle())
            .fullTitleContextMenu(media.title.displayTitle)
            .onAppear { onShow(media) }
        }
    }
    #endif
}

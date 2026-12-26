import SwiftUI

struct ProfileFavouritesView: View {
    let favourites: [Media]?

    @State private var targetMediaId: Int?

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var body: some View {
        Group {
            if let anime = favourites, !anime.isEmpty {
                LazyVGrid(columns: columns, spacing: 16) {
                    ForEach(anime) { media in
                        Button {
                            targetMediaId = media.id
                        } label: {
                            AniListCardView(media: media)
                        }
                        .buttonStyle(PressStyle())
                    }
                }
                .padding(16)
            } else {
                ContentUnavailableView("profile.no_favourites", systemImage: "heart.slash")
            }
        }
        .adaptiveSheet(item: $targetMediaId) { mid in
            AniListDetailView(mediaId: mid)
        }
    }
}

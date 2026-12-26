import SwiftUI

struct AnimeCardView: View {
    let item: SearchItem
    @Environment(\.usesFullScreenGrid) private var isCompact

    var body: some View {
        if isCompact {
            CompactPosterCard(title: item.title) { CachedAsyncImage(urlString: item.image) }
        } else {
            large
        }
    }

    private var large: some View {
        Color.clear
            .aspectRatio(2 / 3, contentMode: .fit)
            .overlay(
                ZStack {
                    CachedAsyncImage(urlString: item.image)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    LinearGradient(
                        colors: [.clear, .black.opacity(0.8)],
                        startPoint: .center,
                        endPoint: .bottom
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .hiddenWithCardTitles()
                }
            )
            .overlay(alignment: .bottomLeading) {
                CardTitle(item.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                    .hiddenWithCardTitles()
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .shadow(color: .black.opacity(0.3), radius: 6, x: 0, y: 3)
            .contentShape(Rectangle())
            .fullTitleContextMenu(item.title)
    }
}

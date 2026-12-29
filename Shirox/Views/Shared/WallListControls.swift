import SwiftUI

/// The full-screen design's way to pick a list, shared by the Library and Search: the list's name
/// opens the choice of lists, the kinds are words, and everything narrower is a round button.
struct WallListMenu<Choices: View>: View {
    let name: String
    @ViewBuilder let choices: () -> Choices

    var body: some View {
        Menu(content: choices) {
            HStack(spacing: 6) {
                Text(name)
                    .font(.system(size: 26, weight: .heavy))
                    .tracking(-0.6)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                IconView("chevron.down").font(.system(size: 15, weight: .bold))
            }
            .foregroundStyle(.white)
        }
        #if os(macOS)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        #endif
    }
}

/// Anime, Manga, Shows or Movies, as a word.
struct WallKindButton: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(.white.opacity(isSelected ? 1 : 0.6))
                .shadow(color: .black.opacity(0.4), radius: 4)
                .frame(height: 44)
                .contentShape(Rectangle())
        }
        .pressable()
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// One of a row of round buttons: My Library's lists, Search's genres.
struct ListPill: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 14)
                .frame(height: 34)
                .foregroundStyle(isSelected ? (colorScheme == .dark ? Color.black : .white) : .primary)
                .background {
                    // The material keeps the name readable over the wall's artwork.
                    if isSelected { Capsule().fill(Color.primary) } else { Capsule().fill(.ultraThinMaterial) }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

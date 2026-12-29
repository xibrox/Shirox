import SwiftUI

/// Opens a show or movie found without a Simkl account: its Simkl id is asked for first.
struct SignedOutTitleOpener: View {
    let tmdbID: Int
    let kind: MediaKind
    /// The search card's title and poster.
    let seed: Media

    @State private var simklID: Int?
    @State private var failure: String?

    var body: some View {
        Group {
            if let simklID {
                SimklTitlePage(simklID: simklID, kind: kind, seedTitle: seed.title.displayTitle,
                               seedPosterURL: seed.coverImage.large)
            } else if let failure {
                ContentUnavailableView("simkl.cant_open", systemImage: "questionmark.circle", description: Text(failure))
                    .fullScreenState()
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .fullScreenState()
            }
        }
        .task {
            guard simklID == nil else { return }
            do {
                simklID = try await SignedOutTitleSearch.simklID(tmdbID: tmdbID, kind: kind)
                failure = simklID == nil ? String(localized: "simkl.simkl_doesnt_have_this_title") : nil
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

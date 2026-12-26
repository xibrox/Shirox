import Combine
import Foundation

@MainActor
final class HomeViewModel: ObservableObject {
    @Published var trending: [Media] = []
    @Published var seasonal: [Media] = []
    @Published var lastSeason: [Media] = []
    @Published var popular: [Media] = []
    @Published var topRated: [Media] = []
    @Published var isLoading = false
    @Published var error: String?
    /// Whose rows these are — the provider that was first when they were asked for. A change is
    /// Home switching providers, which it animates.
    @Published private(set) var feedProvider: ProviderType?

    private var loaded = false
    private var cancellables = Set<AnyCancellable>()

    typealias Fetch = @MainActor () async throws -> HomeFeed
    private let fetch: Fetch
    private let cache: HomeCacheStore
    private let pause: @MainActor (UInt64) async -> Void

    /// The parameters are for tests; the app uses the defaults.
    init(fetch: @escaping Fetch = { try await ProviderManager.shared.call { try await $0.homeFeed() } },
         cache: HomeCacheStore? = nil,
         pause: @escaping @MainActor (UInt64) async -> Void = { try? await Task.sleep(nanoseconds: $0 * 1_000_000_000) }) {
        self.fetch = fetch
        self.cache = cache ?? .shared
        self.pause = pause
        // Cold start: show the last-saved feed for whichever provider is primary right now,
        // before any network request — the same cache-then-refresh shape `LibraryViewModel`
        // already uses. The view's `.task` calls `load()` immediately after and refreshes it.
        seedFromCache()

        ProviderManager.shared.$orderedProviders
            .map { $0.first?.providerType }
            .removeDuplicates { $0 == $1 }
            .dropFirst() // skip initial value — load() is called by the view's .task
            .sink { [weak self] _ in
                guard let self else { return }
                Task { await self.reload() }
            }
            .store(in: &cancellables)
    }

    /// Nothing at all to show, not even what was saved.
    var isEmpty: Bool {
        HomeFeed(trending: trending, seasonal: seasonal, lastSeason: lastSeason, popular: popular, topRated: topRated).isEmpty
    }

    /// `load`, again and again while there's nothing to show: the app is often opened before the
    /// connection is up, and nobody should have to refresh for that. Ends with the view's task.
    func loadUntilShown() async {
        await Self.keepTrying(pause: pause) {
            await self.load()
            return !self.isEmpty
        }
    }

    static func sleep(seconds: UInt64) async {
        try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
    }

    /// Runs `attempt` until it says it's done, waiting longer each time, up to half a minute.
    static func keepTrying(pause: @MainActor (UInt64) async -> Void = sleep,
                           _ attempt: @MainActor () async -> Bool) async {
        var wait: UInt64 = 2
        while !Task.isCancelled {
            if await attempt() { return }
            await pause(wait)
            wait = min(wait * 2, 30)
        }
    }

    func load() async {
        guard !loaded else { return }
        isLoading = true

        do {
            // One call, not five. Each provider decides how few requests that actually takes
            // (AniList: a single aliased GraphQL query; MAL: five, paced). Going through
            // `call` once also means the whole screen comes from one provider — five separate
            // calls could each fall back independently and leave Home showing a mix.
            let answer = try await fetch()
            let type = ProviderManager.shared.primary?.providerType
            let feed = filled(answer, from: type)
            // AniList can answer with every list missing. Taken for a real one, it left Home blank
            // and was saved over the last good one.
            guard !feed.isEmpty else { throw AniListError.noData }
            apply(feed, from: type)
            if let type {
                cache.save(feed: feed, provider: type)
            }
            loaded = true
            error = nil
        } catch {
            // The view went away mid-load; it loads again when it's back.
            guard !Task.isCancelled else {
                isLoading = false
                return
            }
            self.error = error.localizedDescription
            // A reload that fails (e.g. right after switching providers) leaves whatever is on
            // screen untouched — nothing above clears it on failure, by design, so a background
            // refresh doesn't flash the screen empty. But something on it, HomeView's
            // own error view never shows either (it only appears when `isEmpty`), so
            // the failure was completely silent: switching to a provider that's down looked
            // exactly like the switch did nothing at all.
            #if !os(tvOS)
            if !isEmpty {
                let name = ProviderManager.shared.primary?.providerType.displayName ?? "provider"
                ToastManager.shared.show(message: String(localized: "home.couldnt_load_showing_previous_results \(name)"),
                                          type: .error, duration: 4)
            }
            #endif
        }

        isLoading = false
    }

    func reload() async {
        loaded = false
        error = nil
        // Switching providers swaps to that provider's last-known feed straight away, rather
        // than leaving the old provider's rows up while the new request is in flight — which
        // read as the switch having done nothing.
        seedFromCache()
        await load()
    }

    // MARK: - Private

    private func seedFromCache() {
        guard let type = ProviderManager.shared.primary?.providerType,
              let cached = cache.snapshot(provider: type) else { return }
        apply(cached.feed, from: type)
    }

    /// `feed`, with the rows AniList left out of a partly failed answer kept from the same
    /// provider's last one.
    private func filled(_ feed: HomeFeed, from provider: ProviderType?) -> HomeFeed {
        guard provider == feedProvider else { return feed }
        func row(_ new: [Media], _ old: [Media]) -> [Media] { new.isEmpty ? old : new }
        return HomeFeed(trending: row(feed.trending, trending), seasonal: row(feed.seasonal, seasonal),
                        lastSeason: row(feed.lastSeason, lastSeason), popular: row(feed.popular, popular),
                        topRated: row(feed.topRated, topRated))
    }

    private func apply(_ feed: HomeFeed, from provider: ProviderType?) {
        feedProvider = provider
        trending = feed.trending
        seasonal = feed.seasonal
        lastSeason = feed.lastSeason
        popular = feed.popular
        topRated = feed.topRated
    }
}

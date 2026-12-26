import Combine
import Foundation

@MainActor
final class ProfileViewModel: ObservableObject {
    @Published var user: UserProfile?
    @Published var activity: [UserActivity] = []
    @Published var hasNextActivityPage = false
    private var currentActivityPage = 1

    @Published var notifications: [ProviderNotification] = []
    private var allNotifications: [ProviderNotification] = []
    private var notificationPage = 1
    /// There may be older notifications than the ones loaded.
    @Published private(set) var hasMoreNotifications = false
    @Published var followers: [UserProfile] = []
    @Published var hasNextFollowersPage = false
    private var currentFollowersPage = 1

    @Published var following: [UserProfile] = []
    @Published var hasNextFollowingPage = false
    private var currentFollowingPage = 1

    /// AniList sends 25 favourites with the profile; the rest load as the list is scrolled.
    private var favouriteBatch = 0
    private var hasMoreFavourites = false
    private var isLoadingFavourites = false

    @Published var isTogglingFollow = false

    @Published var activityFeed: ActivityFeed = .mine
    @Published var notificationFilter: AniListNotificationFilter = .all

    @Published var isLoadingProfile = false
    @Published var isLoadingActivity = false
    @Published var isLoadingNotifications = false
    @Published var isLoadingSocial = false
    @Published var error: String?

    /// Showing a saved (stale) copy because a refresh was rate-limited.
    @Published var usingCachedData = false
    /// No cache exists and every retry failed — drives the tap-to-retry state.
    @Published var profileLoadFailed = false

    static let maxProfileRetries = 2

    /// Retry any failure except a genuine offline / cancelled one — the profile query surfaces
    /// rate-limits as a decode failure (the social service ignores the HTTP status), so we can't
    /// classify on error type alone.
    static func shouldRetryFetch(_ error: Error) -> Bool {
        if error is CancellationError { return false }
        return !ProviderManager.isOfflineError(error)
    }

    /// Exponential backoff capped at 8s: 2s, 4s, 8s…
    static func retryDelay(forAttempt attempt: Int) -> TimeInterval {
        min(pow(2, Double(attempt + 1)), 8)
    }

    /// The provider whose cache this profile belongs to — mirrors ProfileView.activeProviderType.
    private var activeProvider: ProviderType {
        let pm = ProviderManager.shared
        return pm.fallbackActive
            ? (pm.fallback?.providerType ?? .anilist)
            : (pm.primary?.providerType ?? .anilist)
    }

    func loadProfile(userId: Int) async {
        let key = activeProvider

        // Cache-first: paint the last-known-good copy instantly so we never start blank.
        if user == nil, let snap = ProfileCacheStore.shared.snapshot(provider: key, userId: userId) {
            user = snap.profile
            if activity.isEmpty { activity = snap.activity }
            if followers.isEmpty { followers = snap.followers }
            if following.isEmpty { following = snap.following }
        }

        isLoadingProfile = true
        profileLoadFailed = false
        defer { isLoadingProfile = false }

        var attempt = 0
        while true {
            do {
                let fetched = try await ProviderManager.shared.call { try await $0.fetchProfile(userId: userId) }
                user = fetched
                favouriteBatch = 0
                hasMoreFavourites = fetched.provider == .anilist && (fetched.favourites?.count ?? 0) >= 25
                usingCachedData = false
                profileLoadFailed = false
                ProfileCacheStore.shared.saveProfile(fetched, provider: key, userId: userId)
                return
            } catch {
                self.error = error.localizedDescription
                if user != nil {
                    // We have something to show — keep it, flag it stale, stop hammering the API.
                    usingCachedData = true
                    return
                }
                if attempt < Self.maxProfileRetries, Self.shouldRetryFetch(error) {
                    try? await Task.sleep(nanoseconds: UInt64(Self.retryDelay(forAttempt: attempt) * 1_000_000_000))
                    attempt += 1
                    continue
                }
                profileLoadFailed = true
                return
            }
        }
    }

    /// The next favourites, when one near the end of those here comes on screen.
    func loadMoreFavourites(after media: Media) async {
        guard hasMoreFavourites, !isLoadingFavourites, let user, let shown = user.favourites,
              shown.suffix(6).contains(where: { $0.id == media.id }) else { return }
        isLoadingFavourites = true
        defer { isLoadingFavourites = false }
        let batch = favouriteBatch
        guard let next = try? await AniListProvider.shared.laterFavourites(userId: user.id, batch: batch),
              // The profile may have been refreshed, or be another one's, by now.
              self.user?.id == user.id, favouriteBatch == batch, self.user?.favourites?.count == shown.count else { return }
        let ids = Set(shown.map(\.id))
        self.user?.favourites = shown + next.media.filter { !ids.contains($0.id) }
        favouriteBatch += 1
        hasMoreFavourites = next.hasMore
    }

    func loadActivity(userId: Int, feed: ActivityFeed? = nil, loadMore: Bool = false) async {
        if let feed {
            if activityFeed != feed { activity = []; currentActivityPage = 1 }
            activityFeed = feed
        }
        // Cache-first hydrate on the initial page when nothing is loaded yet.
        if !loadMore, activity.isEmpty,
           let snap = ProfileCacheStore.shared.snapshot(provider: activeProvider, userId: userId),
           !snap.activity.isEmpty {
            activity = snap.activity
        }
        if loadMore { currentActivityPage += 1 } else { currentActivityPage = 1 }
        isLoadingActivity = true
        defer { isLoadingActivity = false }
        do {
            let result = try await ProviderManager.shared.call {
                try await $0.fetchActivity(filter: self.activityFeed, userId: userId, page: self.currentActivityPage)
            }
            if loadMore { activity.append(contentsOf: result) } else { activity = result }
            hasNextActivityPage = !result.isEmpty
            if !loadMore {
                ProfileCacheStore.shared.saveActivity(activity, provider: activeProvider, userId: userId)
            }
        } catch {
            self.error = error.localizedDescription
            if !activity.isEmpty { usingCachedData = true }
        }
    }

    /// No signed-in provider implements notifications (AniList signed out, MAL only). Distinct
    /// from "loaded successfully and there were none", which the screen used to conflate.
    @Published var notificationsUnsupported = false

    func loadNotifications(filter: AniListNotificationFilter? = nil) async {
        let filterOnly = filter != nil && !allNotifications.isEmpty
        if let filter { notificationFilter = filter }
        if filterOnly {
            notifications = applyNotificationFilter(allNotifications)
            // None of this kind among the ones here: look further back.
            if notifications.isEmpty { await loadMoreNotifications() }
            return
        }
        isLoadingNotifications = true
        defer { isLoadingNotifications = false }
        // Ask a provider that actually implements notifications. Going through
        // `ProviderManager.call` meant a transient AniList error fell back to MAL, which has no
        // notifications endpoint and answered with an empty list — so a failure was displayed
        // as a confident "No Notifications" with nothing to distinguish it from having none.
        guard let provider = ProviderManager.shared.notificationsProvider else {
            notificationsUnsupported = true
            allNotifications = []
            notifications = []
            return
        }
        notificationsUnsupported = false
        do {
            allNotifications = try await provider.fetchNotifications(page: 1)
            notificationPage = 1
            hasMoreNotifications = !allNotifications.isEmpty
            notifications = applyNotificationFilter(allNotifications)
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Older notifications, a page at a time: up to four when the filter in use hides them all, so
    /// a press brings something to see.
    func loadMoreNotifications() async {
        guard hasMoreNotifications, !isLoadingNotifications, let provider = ProviderManager.shared.notificationsProvider else { return }
        isLoadingNotifications = true
        defer { isLoadingNotifications = false }
        let shown = notifications.count
        for _ in 0..<4 {
            guard let older = try? await provider.fetchNotifications(page: notificationPage + 1) else { return }
            notificationPage += 1
            hasMoreNotifications = !older.isEmpty
            // New ones arriving push the pages along, and the last of one comes again on the next.
            let known = Set(allNotifications.map(\.id))
            allNotifications += older.filter { !known.contains($0.id) }
            notifications = applyNotificationFilter(allNotifications)
            if notifications.count > shown || !hasMoreNotifications { return }
        }
    }

    private func applyNotificationFilter(_ all: [ProviderNotification]) -> [ProviderNotification] {
        switch notificationFilter {
        case .all: return all
        case .airing: return all.filter { if case .airing = $0.kind { return true }; return false }
        case .follows: return all.filter { if case .following = $0.kind { return true }; return false }
        case .activity: return all.filter {
            switch $0.kind {
            case .activityMessage, .activityReply, .activityMention, .activityLike: return true
            default: return false
            }
        }
        case .media: return all.filter { if case .mediaChange = $0.kind { return true }; return false }
        }
    }

    func loadSocial(userId: Int, type: SocialType, loadMore: Bool = false) async {
        isLoadingSocial = true
        defer { isLoadingSocial = false }
        // Cache-first hydrate on the initial page when the list is empty.
        if !loadMore {
            if type == .followers, followers.isEmpty,
               let snap = ProfileCacheStore.shared.snapshot(provider: activeProvider, userId: userId),
               !snap.followers.isEmpty {
                followers = snap.followers
            } else if type == .following, following.isEmpty,
               let snap = ProfileCacheStore.shared.snapshot(provider: activeProvider, userId: userId),
               !snap.following.isEmpty {
                following = snap.following
            }
        }
        let page = loadMore ? (type == .followers ? currentFollowersPage + 1 : currentFollowingPage + 1) : 1
        do {
            if type == .followers {
                let result = try await ProviderManager.shared.call {
                    try await $0.fetchFollowers(userId: userId, page: page)
                }
                if loadMore { followers.append(contentsOf: result) } else { followers = result }
                currentFollowersPage = page
                hasNextFollowersPage = !result.isEmpty
                if !loadMore {
                    ProfileCacheStore.shared.saveFollowers(followers, provider: activeProvider, userId: userId)
                }
            } else {
                let result = try await ProviderManager.shared.call {
                    try await $0.fetchFollowing(userId: userId, page: page)
                }
                if loadMore { following.append(contentsOf: result) } else { following = result }
                currentFollowingPage = page
                hasNextFollowingPage = !result.isEmpty
                if !loadMore {
                    ProfileCacheStore.shared.saveFollowing(following, provider: activeProvider, userId: userId)
                }
            }
        } catch {
            self.error = error.localizedDescription
            if !(type == .followers ? followers : following).isEmpty { usingCachedData = true }
        }
    }

    func toggleFollow(userId: Int) async {
        isTogglingFollow = true
        defer { isTogglingFollow = false }
        do {
            let result = try await ProviderManager.shared.call { try await $0.toggleFollow(userId: userId) }
            user?.isFollowing = result
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Returns true when the like was actually applied, so an optimistic UI update can be rolled
    /// back if it wasn't. Without this the caller's override stuck: a rejected like kept showing
    /// as liked until the next reload, with no like on the server.
    @discardableResult
    func toggleLike(activityId: Int, type: LikeableType) async -> Bool {
        do {
            let isLiked = try await ProviderManager.shared.call {
                try await $0.toggleLike(id: activityId, type: type)
            }
            if let index = activity.firstIndex(where: { $0.id == activityId }) {
                activity[index].isLiked = isLiked
                activity[index].likeCount = max(0, activity[index].likeCount + (isLiked ? 1 : -1))
            }
            return true
        } catch ProviderError.unsupported {
            // MAL doesn't support likes — silently ignore
            return false
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    enum SocialType { case followers, following }

    func postStatus(text: String) async {
        do {
            try await ProviderManager.shared.call { try await $0.postStatus(text) }
            let uid = AniListAuthManager.shared.userId ?? MALAuthManager.shared.userId
            if let uid {
                await loadActivity(userId: uid)
            }
        } catch ProviderError.unsupported {
            self.error = String(localized: "shared.posting_status_is_not_supported")
        } catch {
            self.error = error.localizedDescription
        }
    }
}

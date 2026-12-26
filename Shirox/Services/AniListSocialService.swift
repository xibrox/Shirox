import Foundation

@MainActor
final class AniListSocialService {
    static let shared = AniListSocialService()
    private let endpoint = URL(string: "https://graphql.anilist.co")!
    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 15
        return URLSession(configuration: cfg)
    }()

    /// How many times to retry a rate-limited request before giving up.
    private let maxRateLimitRetries = 2

    private func performQuery<T: Decodable>(query: String, variables: [String: Any] = [:], auth: Bool = false) async throws -> T {
        var attempt = 0
        while true {
            // Shared with the content, library and auth call sites — see AniListThrottle.
            await AniListThrottle.shared.waitForTurn()
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if auth, let token = AniListAuthManager.shared.accessToken {
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
            let body: [String: Any] = ["query": query, "variables": variables]
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, response) = try await session.data(for: request)

            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                Logger.shared.log("--- GraphQL Response ---\n\(json)", type: "Network")
            }

            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                if http.statusCode == 429 || http.statusCode == 403 {
                    let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap { Double($0) }
                    await AniListThrottle.shared.reportRateLimited(retryAfter: retryAfter)
                    if attempt < maxRateLimitRetries {
                        Logger.shared.log("[AniList] HTTP \(http.statusCode) rate limited — retrying (attempt \(attempt + 1)/\(maxRateLimitRetries))", type: "Network")
                        attempt += 1
                        continue
                    }
                    throw http.statusCode == 429 ? AniListError.rateLimited : AniListError.httpError(403)
                }
                let message = AniListService.graphQLErrorMessage(in: data)

                // AniList refusing the token — a 400, not a 401. The same token can't succeed
                // on a retry, so report the remedy rather than the status code.
                if AniListService.isTokenRejection(status: http.statusCode, message: message) {
                    Logger.shared.log("[AniList] token refused — keeping session, prompting re-auth", type: "Error")
                    AniListAuthManager.shared.noteTokenRejected()
                    throw AniListError.tokenRejected
                }

                // Prefer AniList's own wording where it gave any, as the content call site does.
                if let message {
                    throw AniListError.serviceMessage(code: http.statusCode, message: message)
                }
                throw AniListError.httpError(http.statusCode)
            }

            await AniListThrottle.shared.reportSuccess()
            AniListAuthManager.shared.noteTokenAccepted()
            return try JSONDecoder().decode(T.self, from: data)
        }
    }

    // MARK: - Title details

    /// A title's trailer and, when signed in, where the people the user follows stand on it —
    /// for the detail page's Details sheet.
    func fetchDetailsExtras(mediaId: Int) async throws -> MediaDetailsExtras {
        struct MediaPart: Decodable { let trailer: MediaDetailsExtras.Trailer? }
        struct PagePart: Decodable { let mediaList: [ListEntry] }
        struct ResponseData: Decodable {
            let Media: MediaPart?
            let Page: PagePart?
        }
        struct Response: Decodable {
            let data: ResponseData
        }
        struct ListEntryUser: Decodable { let id: Int; let name: String; let avatar: AniListUserAvatar? }
        struct ListEntry: Decodable {
            let status: MediaListStatus?
            let score: Double?
            let progress: Int?
            let user: ListEntryUser
        }
        let signedIn = AniListAuthManager.shared.isLoggedIn
        // `isFollowing` is relative to the viewer, so it only means something signed in.
        let following = signedIn ? """
          Page(perPage: 50) {
            mediaList(mediaId: $id, isFollowing: true, sort: UPDATED_TIME_DESC) {
              status score(format: POINT_10_DECIMAL) progress
              user { id name avatar { large } }
            }
          }
        """ : ""
        let q = """
        query($id: Int) {
          Media(id: $id) { trailer { id site thumbnail } }
          \(following)
        }
        """
        let r: Response = try await performQuery(query: q, variables: ["id": mediaId], auth: signedIn)
        return MediaDetailsExtras(
            trailer: r.data.Media?.trailer,
            following: (r.data.Page?.mediaList ?? []).map {
                MediaDetailsExtras.Follower(id: $0.user.id, name: $0.user.name, avatar: $0.user.avatar?.large,
                                            status: $0.status, score: $0.score ?? 0, progress: $0.progress)
            }
        )
    }

    // MARK: - Profile

    func fetchProfile(userId: Int) async throws -> AniListUser {
        struct ResponseData: Decodable { let User: AniListUser }
        struct Response: Decodable {
            let data: ResponseData
        }
        let q = """
        query($id: Int) {
          User(id: $id) {
            id name about
            avatar { large }
            bannerImage
            isFollowing
            statistics {
              anime {
                count episodesWatched meanScore minutesWatched
                statuses { status count }
                formats { format count }
                genres { genre count }
                scores { score count }
              }
            }
            favourites { anime(page: 1) { \(Self.favouriteFields) } }
          }
        }
        """
        let r: Response = try await performQuery(query: q, variables: ["id": userId], auth: true)
        return r.data.User
    }

    private static let favouriteFields = """
    nodes { id title { romaji english native } coverImage { large extraLarge } } pageInfo { hasNextPage }
    """

    /// AniList hands out favourites 25 at a time whatever is asked for, and answers at most eight
    /// pages of them in one request.
    nonisolated static func favouritePages(batch: Int) -> ClosedRange<Int> { (batch * 8 + 2)...(batch * 8 + 9) }

    /// The next favourites after the 25 that came with the profile, up to 200 at a time.
    func fetchLaterFavourites(userId: Int, batch: Int) async throws -> (media: [AniListMedia], hasMore: Bool) {
        struct UserPart: Decodable { let favourites: [String: AniListFavouriteConnection] }
        struct ResponseData: Decodable { let User: UserPart }
        struct Response: Decodable { let data: ResponseData }
        let numbers = Self.favouritePages(batch: batch)
        let pages = numbers.map { "p\($0): anime(page: \($0)) { \(Self.favouriteFields) }" }.joined(separator: "\n")
        let q = "query($id: Int) { User(id: $id) { favourites { \(pages) } } }"
        let r: Response = try await performQuery(query: q, variables: ["id": userId], auth: true)
        let answers = numbers.compactMap { r.data.User.favourites["p\($0)"] }
        return (answers.flatMap { $0.nodes ?? [] }, answers.last?.pageInfo?.hasNextPage == true)
    }

    // MARK: - Activity

    func fetchActivity(feed: ActivityFeed, userId: Int, page: Int = 1) async throws -> (activities: [AniListActivity], hasNextPage: Bool) {
        struct ResponseData: Decodable { let Page: PageData }
        struct Response: Decodable {
            let data: ResponseData
        }
        struct PageData: Decodable {
            let pageInfo: PageInfo
            let activities: [ActivityUnion]
        }
        struct PageInfo: Decodable { let hasNextPage: Bool }
        struct ActivityUnion: Decodable {
            let __typename: String
            let id: Int?
            let text: String?
            let status: String?
            let progress: String?
            let createdAt: Int?
            let user: ActivityUser?
            let media: ActivityMedia?
            let likeCount: Int?
            let replyCount: Int?
            let isLiked: Bool?
        }

        var variables: [String: Any] = ["page": page]
        let filterFragment: String
        switch feed {
        case .mine:
            variables["userId"] = userId
            filterFragment = "userId: $userId, sort: ID_DESC"
        case .following:
            filterFragment = "isFollowing: true, sort: ID_DESC"
        case .global:
            filterFragment = "sort: ID_DESC"
        }
        let varDecl = feed == .mine ? "$userId: Int, $page: Int" : "$page: Int"

        let q = """
        query(\(varDecl)) {
          Page(page: $page, perPage: 25) {
            pageInfo { hasNextPage }
            activities(\(filterFragment)) {
              __typename
              ... on TextActivity { id text createdAt likeCount replyCount isLiked user { id name avatar { large } } }
              ... on ListActivity { id status progress createdAt likeCount replyCount isLiked
                user { id name avatar { large } }
                media { id title { romaji english } coverImage { large } } }
            }
          }
        }
        """
        let r: Response = try await performQuery(query: q, variables: variables, auth: true)
        let activities: [AniListActivity] = r.data.Page.activities.compactMap { raw in
            guard let id = raw.id, let createdAt = raw.createdAt else { return nil }
            switch raw.__typename {
            case "TextActivity":
                return .text(TextActivity(id: id, text: raw.text, createdAt: createdAt,
                    user: raw.user, likeCount: raw.likeCount ?? 0, replyCount: raw.replyCount ?? 0,
                    isLiked: raw.isLiked ?? false))
            case "ListActivity":
                return .list(ListActivity(id: id, status: raw.status, progress: raw.progress,
                    createdAt: createdAt, user: raw.user, media: raw.media,
                    likeCount: raw.likeCount ?? 0, replyCount: raw.replyCount ?? 0,
                    isLiked: raw.isLiked ?? false))
            default: return nil
            }
        }
        return (activities, r.data.Page.pageInfo.hasNextPage)
    }

    func fetchActivityById(id: Int) async throws -> AniListActivity? {
        struct ResponseData: Decodable { let Activity: ActivityUnion? }
        struct Response: Decodable {
            let data: ResponseData
        }
        struct ActivityUnion: Decodable {
            let __typename: String
            let id: Int?
            let text: String?
            let status: String?
            let progress: String?
            let createdAt: Int?
            let user: ActivityUser?
            let media: ActivityMedia?
            let likeCount: Int?
            let replyCount: Int?
            let isLiked: Bool?
        }
        let q = """
        query($id: Int) {
          Activity(id: $id) {
            __typename
            ... on TextActivity { id text createdAt likeCount replyCount isLiked user { id name avatar { large } } }
            ... on ListActivity { id status progress createdAt likeCount replyCount isLiked
              user { id name avatar { large } }
              media { id title { romaji english } coverImage { large } } }
          }
        }
        """
        let r: Response = try await performQuery(query: q, variables: ["id": id], auth: true)
        guard let raw = r.data.Activity, let aid = raw.id, let createdAt = raw.createdAt else { return nil }
        switch raw.__typename {
        case "TextActivity":
            return .text(TextActivity(id: aid, text: raw.text, createdAt: createdAt,
                user: raw.user, likeCount: raw.likeCount ?? 0, replyCount: raw.replyCount ?? 0,
                isLiked: raw.isLiked ?? false))
        case "ListActivity":
            return .list(ListActivity(id: aid, status: raw.status, progress: raw.progress,
                createdAt: createdAt, user: raw.user, media: raw.media,
                likeCount: raw.likeCount ?? 0, replyCount: raw.replyCount ?? 0,
                isLiked: raw.isLiked ?? false))
        default: return nil
        }
    }

    func toggleActivityLike(id: Int) async throws -> (likeCount: Int, isLiked: Bool) {
        struct LikeResult: Decodable { let likeCount: Int?; let isLiked: Bool? }
        struct ResponseData: Decodable { let ToggleLikeV2: LikeResult? }
        struct Response: Decodable {
            let data: ResponseData?
        }
        let q = """
        mutation($id: Int) {
          ToggleLikeV2(id: $id, type: ACTIVITY) {
            ... on TextActivity { likeCount isLiked }
            ... on ListActivity { likeCount isLiked }
          }
        }
        """
        let r: Response = try await performQuery(query: q, variables: ["id": id], auth: true)
        return (r.data?.ToggleLikeV2?.likeCount ?? 0, r.data?.ToggleLikeV2?.isLiked ?? false)
    }

    func toggleReplyLike(id: Int) async throws -> (likeCount: Int, isLiked: Bool) {
        struct LikeResult: Decodable { let likeCount: Int?; let isLiked: Bool? }
        struct ResponseData: Decodable { let ToggleLikeV2: LikeResult? }
        struct Response: Decodable {
            let data: ResponseData?
        }
        let q = """
        mutation($id: Int) {
          ToggleLikeV2(id: $id, type: ACTIVITY_REPLY) {
            ... on ActivityReply { likeCount isLiked }
          }
        }
        """
        let r: Response = try await performQuery(query: q, variables: ["id": id], auth: true)
        return (r.data?.ToggleLikeV2?.likeCount ?? 0, r.data?.ToggleLikeV2?.isLiked ?? false)
    }

    /// The replies come 50 at a time, oldest first.
    func fetchActivityReplies(activityId: Int, page: Int = 1) async throws -> (replies: [ActivityReply], hasNextPage: Bool) {
        struct ResponseData: Decodable { let Page: PageData }
        struct Response: Decodable {
            let data: ResponseData
        }
        struct PageInfo: Decodable { let hasNextPage: Bool? }
        struct PageData: Decodable {
            let pageInfo: PageInfo?
            let activityReplies: [ActivityReply]
        }
        let q = """
        query($id: Int, $page: Int) {
          Page(page: $page, perPage: 50) {
            pageInfo { hasNextPage }
            activityReplies(activityId: $id) {
              id text createdAt likeCount isLiked
              user { id name avatar { large } }
            }
          }
        }
        """
        let r: Response = try await performQuery(query: q, variables: ["id": activityId, "page": page], auth: true)
        return (r.data.Page.activityReplies, r.data.Page.pageInfo?.hasNextPage == true)
    }

    // MARK: - Social

    func fetchFollowers(userId: Int, page: Int = 1) async throws -> (users: [AniListUser], hasNextPage: Bool) {
        struct ResponseData: Decodable { let Page: PageData }
        struct Response: Decodable {
            let data: ResponseData
        }
        struct PageData: Decodable {
            let pageInfo: PageInfo
            let followers: [AniListUser]
        }
        struct PageInfo: Decodable { let hasNextPage: Bool }
        let q = """
        query($userId: Int!, $page: Int) {
          Page(page: $page, perPage: 50) {
            pageInfo { hasNextPage }
            followers(userId: $userId) { id name avatar { large } }
          }
        }
        """
        let r: Response = try await performQuery(query: q, variables: ["userId": userId, "page": page], auth: true)
        return (r.data.Page.followers, r.data.Page.pageInfo.hasNextPage)
    }

    func fetchFollowing(userId: Int, page: Int = 1) async throws -> (users: [AniListUser], hasNextPage: Bool) {
        struct ResponseData: Decodable { let Page: PageData }
        struct Response: Decodable {
            let data: ResponseData
        }
        struct PageData: Decodable {
            let pageInfo: PageInfo
            let following: [AniListUser]
        }
        struct PageInfo: Decodable { let hasNextPage: Bool }
        let q = """
        query($userId: Int!, $page: Int) {
          Page(page: $page, perPage: 50) {
            pageInfo { hasNextPage }
            following(userId: $userId) { id name avatar { large } }
          }
        }
        """
        let r: Response = try await performQuery(query: q, variables: ["userId": userId, "page": page], auth: true)
        return (r.data.Page.following, r.data.Page.pageInfo.hasNextPage)
    }

    // MARK: - Notifications

    func fetchNotifications(filter: AniListNotificationFilter = .all, page: Int = 1) async throws -> [AniListNotification] {
        struct ResponseData: Decodable { let Page: PageData }
        struct Response: Decodable {
            let data: ResponseData
        }
        struct PageData: Decodable { let notifications: [NotificationUnion] }
        struct NotificationUnion: Decodable {
            let __typename: String
            let id: Int?
            let context: String?
            let contexts: [String]?
            let reason: String?
            let episode: Int?
            let activityId: Int?
            let deletedMediaTitle: String?
            let user: ActivityUser?
            let media: ActivityMedia?
            let thread: ActivityThread?
            let createdAt: Int?
        }

        var variables: [String: Any] = ["page": page]
        let varDecl: String
        let filterFragment: String
        if let types = filter.typeList {
            variables["types"] = types
            varDecl = "$page: Int, $types: [NotificationType]"
            filterFragment = "type_in: $types, resetNotificationCount: true"
        } else {
            varDecl = "$page: Int"
            filterFragment = "resetNotificationCount: true"
        }

        let q = """
        query(\(varDecl)) {
          Page(page: $page, perPage: 50) {
            notifications(\(filterFragment)) {
              __typename
              ... on AiringNotification { id episode contexts createdAt media { id title { romaji english } coverImage { large } } }
              ... on FollowingNotification { id context createdAt user { id name avatar { large } } }
              ... on ActivityMessageNotification { id context activityId createdAt user { id name avatar { large } } }
              ... on ActivityReplyNotification { id context activityId createdAt user { id name avatar { large } } }
              ... on ActivityReplySubscribedNotification { id context activityId createdAt user { id name avatar { large } } }
              ... on ActivityMentionNotification { id context activityId createdAt user { id name avatar { large } } }
              ... on ActivityLikeNotification { id context activityId createdAt user { id name avatar { large } } }
              ... on ActivityReplyLikeNotification { id context activityId createdAt user { id name avatar { large } } }
              ... on ThreadCommentMentionNotification { id context createdAt user { id name avatar { large } } thread { id title siteUrl } }
              ... on ThreadCommentReplyNotification { id context createdAt user { id name avatar { large } } thread { id title siteUrl } }
              ... on ThreadCommentSubscribedNotification { id context createdAt user { id name avatar { large } } thread { id title siteUrl } }
              ... on ThreadCommentLikeNotification { id context createdAt user { id name avatar { large } } thread { id title siteUrl } }
              ... on ThreadLikeNotification { id context createdAt user { id name avatar { large } } thread { id title siteUrl } }
              ... on RelatedMediaAdditionNotification { id context createdAt media { id title { romaji english } coverImage { large } } }
              ... on MediaDataChangeNotification { id context reason createdAt media { id title { romaji english } coverImage { large } } }
              ... on MediaMergeNotification { id context reason createdAt media { id title { romaji english } coverImage { large } } }
              ... on MediaDeletionNotification { id deletedMediaTitle context reason createdAt }
            }
          }
        }
        """
        let r: Response = try await performQuery(query: q, variables: variables, auth: true)
        return r.data.Page.notifications.compactMap { raw in
            guard let id = raw.id else { return nil }
            let createdAt = raw.createdAt ?? 0
            switch raw.__typename {
            case "AiringNotification":
                return .airing(AiringNotification(id: id, episode: raw.episode ?? 0,
                    contexts: raw.contexts, media: raw.media, createdAt: createdAt))
            case "FollowingNotification":
                return .following(FollowingNotification(id: id,
                    context: raw.context, user: raw.user, createdAt: createdAt))
            case "ActivityMessageNotification":
                return .activityMessage(ActivityGenericNotification(id: id, context: raw.context, activityId: raw.activityId, user: raw.user, createdAt: createdAt))
            case "ActivityReplyNotification":
                return .activityReply(ActivityGenericNotification(id: id, context: raw.context, activityId: raw.activityId, user: raw.user, createdAt: createdAt))
            case "ActivityReplySubscribedNotification":
                return .activityReplySubscribed(ActivityGenericNotification(id: id, context: raw.context, activityId: raw.activityId, user: raw.user, createdAt: createdAt))
            case "ActivityMentionNotification":
                return .activityMention(ActivityGenericNotification(id: id, context: raw.context, activityId: raw.activityId, user: raw.user, createdAt: createdAt))
            case "ActivityLikeNotification":
                return .activityLike(ActivityGenericNotification(id: id, context: raw.context, activityId: raw.activityId, user: raw.user, createdAt: createdAt))
            case "ActivityReplyLikeNotification":
                return .activityReplyLike(ActivityGenericNotification(id: id, context: raw.context, activityId: raw.activityId, user: raw.user, createdAt: createdAt))
            case "ThreadCommentMentionNotification":
                return .threadCommentMention(ThreadGenericNotification(id: id, context: raw.context, user: raw.user, thread: raw.thread, createdAt: createdAt))
            case "ThreadCommentReplyNotification":
                return .threadCommentReply(ThreadGenericNotification(id: id, context: raw.context, user: raw.user, thread: raw.thread, createdAt: createdAt))
            case "ThreadCommentSubscribedNotification":
                return .threadCommentSubscribed(ThreadGenericNotification(id: id, context: raw.context, user: raw.user, thread: raw.thread, createdAt: createdAt))
            case "ThreadCommentLikeNotification":
                return .threadCommentLike(ThreadGenericNotification(id: id, context: raw.context, user: raw.user, thread: raw.thread, createdAt: createdAt))
            case "ThreadLikeNotification":
                return .threadLike(ThreadGenericNotification(id: id, context: raw.context, user: raw.user, thread: raw.thread, createdAt: createdAt))
            case "RelatedMediaAdditionNotification":
                return .mediaAddition(MediaGenericNotification(id: id,
                    context: raw.context, reason: nil, media: raw.media, createdAt: createdAt))
            case "MediaDataChangeNotification":
                return .mediaDataChange(MediaGenericNotification(id: id,
                    context: raw.context, reason: raw.reason, media: raw.media, createdAt: createdAt))
            case "MediaMergeNotification":
                return .mediaMerge(MediaGenericNotification(id: id,
                    context: raw.context, reason: raw.reason, media: raw.media, createdAt: createdAt))
            case "MediaDeletionNotification":
                return .mediaDeletion(MediaDeletionNotification(id: id,
                    deletedMediaTitle: raw.deletedMediaTitle,
                    context: raw.context, reason: raw.reason, createdAt: createdAt))
            default: return nil
            }
        }
    }

    // MARK: - Mutations

    func postStatus(text: String) async throws {
        struct ResponseData: Decodable { let SaveTextActivity: TextActivity? }
        struct Response: Decodable {
            let data: ResponseData?
        }
        let q = "mutation($text: String) { SaveTextActivity(text: $text) { id } }"
        let _: Response = try await performQuery(query: q, variables: ["text": text], auth: true)
    }

    func toggleFollow(userId: Int) async throws -> Bool {
        struct FollowResult: Decodable { let isFollowing: Bool }
        struct ResponseData: Decodable { let ToggleFollow: FollowResult }
        struct Response: Decodable {
            let data: ResponseData
        }
        let q = "mutation($id: Int) { ToggleFollow(userId: $id) { isFollowing } }"
        let r: Response = try await performQuery(query: q, variables: ["id": userId], auth: true)
        return r.data.ToggleFollow.isFollowing
    }

    func deleteActivity(id: Int) async throws {
        struct Deleted: Decodable { let deleted: Bool? }
        struct ResponseData: Decodable { let DeleteActivity: Deleted? }
        struct Response: Decodable {
            let data: ResponseData?
        }
        let q = "mutation($id: Int) { DeleteActivity(id: $id) { deleted } }"
        let _: Response = try await performQuery(query: q, variables: ["id": id], auth: true)
    }

    func deleteReply(id: Int) async throws {
        struct Deleted: Decodable { let deleted: Bool? }
        struct ResponseData: Decodable { let DeleteActivityReply: Deleted? }
        struct Response: Decodable {
            let data: ResponseData?
        }
        let q = "mutation($id: Int) { DeleteActivityReply(id: $id) { deleted } }"
        let _: Response = try await performQuery(query: q, variables: ["id": id], auth: true)
    }

    func fetchLikes(id: Int, type: LikeableType, page: Int = 1) async throws -> (users: [ActivityUser], hasNextPage: Bool) {
        struct ResponseData: Decodable { let Page: PageData }
        struct Response: Decodable {
            let data: ResponseData
        }
        struct PageData: Decodable {
            let pageInfo: PageInfo
            let likes: [ActivityUser]
        }
        struct PageInfo: Decodable { let hasNextPage: Bool }
        let q = """
        query($id: Int, $type: LikeableType, $page: Int) {
          Page(page: $page, perPage: 50) {
            pageInfo { hasNextPage }
            likes(likeableId: $id, type: $type) { id name avatar { large } }
          }
        }
        """
        let r: Response = try await performQuery(
            query: q, variables: ["id": id, "type": type.rawValue, "page": page], auth: true)
        return (r.data.Page.likes, r.data.Page.pageInfo.hasNextPage)
    }

    func postReply(activityId: Int, text: String) async throws -> ActivityReply {
        struct ResponseData: Decodable { let SaveActivityReply: ActivityReply }
        struct Response: Decodable {
            let data: ResponseData
        }
        let q = """
        mutation($activityId: Int, $text: String) {
          SaveActivityReply(activityId: $activityId, text: $text) {
            id text createdAt likeCount isLiked
            user { id name avatar { large } }
          }
        }
        """
        let r: Response = try await performQuery(query: q,
            variables: ["activityId": activityId, "text": text], auth: true)
        return r.data.SaveActivityReply
    }
}

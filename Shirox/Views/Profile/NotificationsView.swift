import SwiftUI

// MARK: - Loader that fetches an activity by ID then shows ActivityDetailView

struct ActivityFetchView: View {
    let activityId: Int
    @State private var activity: AniListActivity?
    @State private var isLoading = true

    var body: some View {
        Group {
            if isLoading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    .fullScreenState()
                    .navigationTitle("shared.activity")
            } else if let activity {
                // Sets its own title: the full-screen page has none until it scrolls.
                ActivityDetailView(activity: activity)
            } else {
                ContentUnavailableView("profile.activity_not_found", systemImage: "bubble.left.and.bubble.right")
                    .fullScreenState()
                    .navigationTitle("shared.activity")
            }
        }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { await load() }
    }

    private func load() async {
        activity = try? await AniListSocialService.shared.fetchActivityById(id: activityId)
        isLoading = false
    }
}

// MARK: - Main view

struct NotificationsView: View {
    @ObservedObject var vm: ProfileViewModel
    @Environment(\.openURL) private var openURL
    @AppStorage(DetailLayoutSetting.fullScreenKey) private var fullScreenLayout = true
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var usesFullScreen: Bool {
        DetailLayoutSetting.usesNewPages(enabled: fullScreenLayout, horizontalSizeClass: horizontalSizeClass)
    }

    // Pushed onto the Library's navigation stack rather than shown as a sheet: the half-height
    // sheet it used to open in left a filter bar and two or three rows on screen.
    var body: some View {
        Group {
            if !usesFullScreen {
                VStack(spacing: 0) {
                    filterBar
                        .padding(.horizontal)
                        .padding(.vertical, 8)

                    Divider().opacity(0.4)

                    content
                }
                .navigationTitle("profile.notifications")
            } else if vm.notifications.isEmpty && (vm.notificationFilter == .all || vm.notificationsUnsupported) {
                content
                    .fullScreenState()
                    .navigationTitle("")
            } else {
                #if !os(tvOS)
                fullScreenPage
                #endif
            }
        }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task { if vm.notifications.isEmpty { await vm.loadNotifications() } }
    }

    #if !os(tvOS)
    // MARK: - Full-screen layout

    private var fullScreenPage: some View {
        let filters = AniListNotificationFilter.allCases
        let selection = Binding(get: { filters.firstIndex(of: vm.notificationFilter) ?? 0 },
                                set: { index in Task { await vm.loadNotifications(filter: filters[index]) } })
        return FullScreenSocialPage(
            title: String(localized: "profile.notifications"),
            imageURL: newestPicture,
            isBlurred: true,
            share: 0.26,
            onRefresh: { await vm.loadNotifications() },
            heading: { FullScreenSocialTitle(text: String(localized: "profile.notifications")).lineLimit(1) },
            content: { _ in
                LazyVStack(alignment: .leading, spacing: 22) {
                    FullScreenTabs(tabs: filters.indices.map { (id: $0, title: filters[$0].label) }, selection: selection) { EmptyView() }
                    if vm.notifications.isEmpty {
                        Text("profile.no_notifications")
                            .font(.system(size: 22, weight: .heavy))
                            .padding(.horizontal, FullScreenMetrics.margin)
                    }
                    ForEach(vm.notifications) { notif in
                        linked(notif).padding(.horizontal, FullScreenMetrics.margin)
                    }
                    loadMoreButton
                }
            }
        )
    }

    /// The page takes its colour from the newest notification.
    private var newestPicture: String? {
        for notif in vm.notifications {
            switch notif.kind.iconImage {
            case .avatar(let url), .cover(let url): return url
            case nil: continue
            }
        }
        return nil
    }
    #endif

    // MARK: - Filter bar

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(AniListNotificationFilter.allCases) { f in
                    let selected = vm.notificationFilter == f
                    Button {
                        Task { await vm.loadNotifications(filter: f) }
                    } label: {
                        HStack(spacing: 6) {
                            IconView(f.icon).font(.caption)
                            Text(f.label).font(.caption.weight(.semibold))
                        }
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(
                            Capsule().fill(selected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.08))
                        )
                        .overlay(
                            Capsule().strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 1)
                        )
                        .foregroundStyle(selected ? Color.accentColor : .primary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if vm.isLoadingNotifications && vm.notifications.isEmpty {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if vm.notificationsUnsupported {
            ContentUnavailableView(
                "profile.notifications_need_anilist",
                systemImage: "bell.slash",
                description: Text("profile.sign_in_with_anilist_to")
            )
        } else if let error = vm.error, vm.notifications.isEmpty {
            ContentUnavailableView(
                "profile.couldnt_load_notifications",
                systemImage: "exclamationmark.triangle",
                description: Text(error)
            )
        } else if vm.notifications.isEmpty {
            VStack {
                ContentUnavailableView("profile.no_notifications", systemImage: "bell.slash")
                loadMoreButton
            }
        } else {
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(vm.notifications) { notif in
                        linked(notif).padding(.horizontal, 12)
                    }
                    loadMoreButton
                }
                .padding(.vertical, 10)
            }
            .softScrollEdges()
            .circleRefreshable { await vm.loadNotifications() }
        }
    }

    @ViewBuilder
    private var loadMoreButton: some View {
        if vm.hasMoreNotifications {
            Button {
                Task { await vm.loadMoreNotifications() }
            } label: {
                Group {
                    if vm.isLoadingNotifications {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("profile.load_more").font(.subheadline.weight(.medium))
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Row

    @ViewBuilder
    private func linked(_ notif: ProviderNotification) -> some View {
        if isTappable(notif) {
            NavigationLink {
                destinationView(for: notif)
            } label: {
                notificationRow(notif)
            }
            .buttonStyle(.plain)
        } else if let url = notif.kind.externalURL {
            Button { openURL(url) } label: {
                notificationRow(notif)
            }
            .buttonStyle(.plain)
        } else {
            notificationRow(notif)
        }
    }

    @ViewBuilder
    private func notificationIcon(_ notif: ProviderNotification) -> some View {
        let (symbol, color) = iconFor(notif)
        if let iconImage = notif.kind.iconImage {
            switch iconImage {
            case .avatar(let url):
                ZStack(alignment: .bottomTrailing) {
                    CachedAsyncImage(urlString: url)
                        .frame(width: 72, height: 72)
                        .clipShape(Circle())
                    badge(symbol, color)
                }
                .frame(width: 78, height: 78)
            case .cover(let url):
                ZStack(alignment: .bottomTrailing) {
                    CachedAsyncImage(urlString: url)
                        .frame(width: 70, height: 100)
                        .clipShape(RoundedRectangle(cornerRadius: 9))
                    badge(symbol, color)
                }
                .frame(width: 76, height: 106)
            }
        } else {
            IconView(symbol)
                .font(.body.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 60, height: 60)
                .background(Circle().fill(color))
                .frame(width: 76)
        }
    }

    /// The kind of notification, on the picture's corner.
    private func badge(_ symbol: String, _ color: Color) -> some View {
        IconView(symbol)
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 24, height: 24)
            .background(Circle().fill(color))
            .overlay(Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
            .offset(x: 4, y: 4)
    }

    private func notificationRow(_ notif: ProviderNotification) -> some View {
        HStack(alignment: .center, spacing: 14) {
            notificationIcon(notif)

            VStack(alignment: .leading, spacing: 4) {
                bodyText(for: notif)
                    .font(usesFullScreen ? .system(size: 17) : .subheadline)
                    .lineLimit(usesFullScreen ? 4 : 3)
                    .multilineTextAlignment(.leading)
                Text(notif.createdAt.toTimeAgo())
                    .font(usesFullScreen ? .system(size: 14, weight: .medium) : .caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            if isTappable(notif) {
                IconView("chevron.right")
                    .font(.caption2).foregroundStyle(.tertiary)
            } else if notif.kind.externalURL != nil {
                IconView("arrow.up.right")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .padding(usesFullScreen ? 0 : 12)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.secondary.opacity(usesFullScreen ? 0 : 0.07)))
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func bodyText(for notif: ProviderNotification) -> some View {
        switch notif.kind {
        case .airing(let episode, let mediaTitle, _, _):
            Text(verbatim: (mediaTitle ?? String(localized: "common.anime")) + " ").bold() + Text("profile.episode_aired \(episode)")
        case .following(_, let userName, _):
            Text(userName ?? String(localized: "shared.someone")).bold() + Text("profile.followed_you")
        case .activityMessage(_, let userName, let context, _), .activityReply(_, let userName, let context, _),
             .activityMention(_, let userName, let context, _), .activityLike(_, let userName, let context, _):
            sentenceText(NotificationSentence(userName: userName, context: context,
                                              fallbackAction: "interacted with your activity"))
        case .threadComment(let threadTitle, _, let userName, let context, _):
            sentenceText(NotificationSentence(userName: userName, context: context,
                                              fallbackAction: "commented in", objectTitle: threadTitle))
        case .threadLike(let threadTitle, _, let userName, let context, _):
            sentenceText(NotificationSentence(userName: userName, context: context,
                                              fallbackAction: "liked your post in", objectTitle: threadTitle))
        case .mediaChange(let title, let context, _, _):
            if let title, !title.isEmpty {
                Text(title).bold() + Text(context ?? " was recently added to the site.")
            } else {
                Text(context ?? String(localized: "profile.a_title_was_updated"))
            }
        case .unknown(let context):
            Text(context ?? String(localized: "profile.notification")).foregroundStyle(.secondary)
        }
    }

    private func sentenceText(_ sentence: NotificationSentence) -> Text {
        let opening = Text(sentence.subject).bold() + Text(" \(sentence.action)")
        guard let object = sentence.object else { return opening }
        return opening + Text(" ") + Text(object).bold()
    }

    private func isTappable(_ notif: ProviderNotification) -> Bool {
        switch notif.kind {
        case .airing(_, _, let mediaId, _):
            return mediaId != 0
        case .activityMessage(let id, _, _, _), .activityReply(let id, _, _, _),
             .activityMention(let id, _, _, _), .activityLike(let id, _, _, _):
            return id != nil
        case .mediaChange(_, _, _, let mediaId):
            return mediaId != nil
        default:
            return false
        }
    }

    @ViewBuilder
    private func destinationView(for notif: ProviderNotification) -> some View {
        switch notif.kind {
        case .airing(_, _, let mediaId, _):
            AniListDetailView(mediaId: mediaId, preloadedMedia: nil)
        case .activityMessage(let activityId, _, _, _), .activityReply(let activityId, _, _, _),
             .activityMention(let activityId, _, _, _), .activityLike(let activityId, _, _, _):
            if let id = activityId { ActivityFetchView(activityId: id) }
        case .mediaChange(_, _, _, let mediaId):
            if let id = mediaId { AniListDetailView(mediaId: id, preloadedMedia: nil) }
        default:
            EmptyView()
        }
    }

    private func iconFor(_ notif: ProviderNotification) -> (String, Color) {
        switch notif.kind {
        case .airing: return ("tv", .blue)
        case .following: return ("person.badge.plus", .green)
        case .activityMessage: return ("envelope", .purple)
        case .activityReply, .activityMention: return ("bubble.left", .orange)
        case .activityLike: return ("heart.fill", .pink)
        case .threadComment: return ("text.bubble", .indigo)
        case .threadLike: return ("heart.fill", .pink)
        case .mediaChange: return ("arrow.triangle.2.circlepath", .gray)
        case .unknown: return ("bell", .gray)
        }
    }
}

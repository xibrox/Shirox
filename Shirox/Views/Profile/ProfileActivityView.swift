import SwiftUI

struct ProfileActivityView: View {
    @ObservedObject var vm: ProfileViewModel
    let userId: Int
    var topContent: AnyView?
    /// On the full-screen page: plain rows that scroll with it instead of a list of cards.
    var isFullScreen = false
    @State private var selectedActivity: UserActivity?
    @State private var showCompose = false
    /// The compose button its sheet grows out of.
    @Namespace private var composeZoom

    @ObservedObject private var providerManager = ProviderManager.shared
    @ObservedObject private var malAuth = MALAuthManager.shared
    @ObservedObject private var anilistAuth = AniListAuthManager.shared

    private var isMAL: Bool { providerManager.primary?.providerType == .mal }
    private var isOwnProfile: Bool {
        isMAL ? userId == malAuth.userId : userId == anilistAuth.userId
    }

    // Local overrides so like/reply count updates are instant
    @State private var likeOverrides: [Int: (count: Int, liked: Bool)] = [:]
    @State private var replyCountOverrides: [Int: Int] = [:]
    @State private var togglingIds: Set<Int> = []
    @State private var activityToDelete: UserActivity?

    // Profile navigation
    @State private var targetUserId: Int?
    @State private var targetUsername: String?
    @State private var targetMediaId: Int?

    // MAL history has no cover art in the feed payload; fetch posters lazily per row.
    @State private var malPosters: [Int: String] = [:]

    private func likeCount(for item: UserActivity) -> Int {
        likeOverrides[item.id]?.count ?? item.likeCount
    }
    private func isLiked(for item: UserActivity) -> Bool {
        likeOverrides[item.id]?.liked ?? item.isLiked
    }
    private func replyCount(for item: UserActivity) -> Int {
        replyCountOverrides[item.id] ?? item.replyCount
    }

    var body: some View {
        VStack(spacing: 0) {
            #if !os(tvOS)
            if isFullScreen {
                fullScreenContent
            } else {
                listContent
            }
            #else
            listContent
            #endif
        }
        .task {
            if vm.activity.isEmpty {
                let initialFeed: ActivityFeed = (!isMAL && isOwnProfile) ? .following : .mine
                await vm.loadActivity(userId: userId, feed: initialFeed)
            }
        }
        .adaptiveSheet(item: $selectedActivity) { activity in
            NavigationStack {
                ActivityFetchView(activityId: activity.id)
            }
        }
        .adaptiveSheet(isPresented: $showCompose) {
            ComposeStatusView(profileVM: vm)
                .zoomingOut(of: "compose", in: composeZoom)
        }
        .adaptiveSheet(item: $targetUserId) { uid in
            ProfileView(userId: uid, username: targetUsername ?? String(localized: "common.profile"), avatarURL: nil)
        }
        .adaptiveSheet(item: $targetMediaId) { mid in
            AniListDetailView(mediaId: mid)
        }
        .overlay(alignment: .bottomTrailing) {
            if !isMAL && isOwnProfile && !isFullScreen {
                Button { showCompose = true } label: {
                    IconView("square.and.pencil")
                        .font(.title3.weight(.semibold))
                        #if os(iOS)
                        .foregroundStyle(Color(UIColor.systemBackground))
                        #elseif os(tvOS)
                        // tvOS has no system background color to invert the button's fill with,
                        // so the icon keeps its default color.
                        #else
                        .foregroundStyle(Color(NSColor.windowBackgroundColor))
                        #endif
                        .frame(width: 52, height: 52)
                        .background(Circle().fill(Color.primary))
                        .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
                }
                .zoomSource("compose", in: composeZoom, cornerRadius: 26)
                .padding(20)
            }
        }
        .alert("profile.delete_activity", isPresented: Binding(
            get: { activityToDelete != nil },
            set: { if !$0 { activityToDelete = nil } }
        )) {
            Button("common.delete", role: .destructive) {
                if let item = activityToDelete {
                    Task { await performDelete(item) }
                }
            }
            Button("common.cancel", role: .cancel) { activityToDelete = nil }
        } message: {
            Text("profile.this_cannot_be_undone")
        }
    }

    private var feeds: [ActivityFeed] {
        ActivityFeed.allCases.filter { feed in
            if isMAL { return feed == .mine }
            if !isOwnProfile { return feed != .following }
            return true
        }
    }

    @ViewBuilder
    private var listContent: some View {
        feedPicker
            .padding(.horizontal)
            .padding(.vertical, 8)

        Divider().opacity(0.4)

        content
    }

    #if !os(tvOS)
    private var fullScreenContent: some View {
        LazyVStack(alignment: .leading, spacing: 26) {
            HStack(spacing: 6) {
                if feeds.count > 1 {
                    FullScreenSubTabs(options: feeds.map { (id: $0, title: $0.label) }, selection: vm.activityFeed) { feed in
                        Task { await vm.loadActivity(userId: userId, feed: feed) }
                    }
                }
                if !isMAL && isOwnProfile {
                    FullScreenOptionButton(icon: "square.and.pencil", label: String(localized: "profile.new_status")) { showCompose = true }
                        .zoomSource("compose", in: composeZoom, cornerRadius: 22)
                }
            }
            if vm.isLoadingActivity && vm.activity.isEmpty {
                ProgressView().frame(maxWidth: .infinity, minHeight: 180)
            } else if vm.activity.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("profile.no_activity").font(.system(size: 22, weight: .heavy))
                    Text(emptyText).font(.system(size: 15, weight: .medium)).foregroundStyle(.white.opacity(0.75))
                }
                .padding(.top, 8)
            } else {
                ForEach(vm.activity) { activityCard($0) }
                if vm.hasNextActivityPage { loadMoreButton }
            }
        }
        .padding(.horizontal, FullScreenMetrics.margin)
    }
    #endif

    private var feedPicker: some View {
        HStack(spacing: 6) {
            ForEach(feeds) { feed in
                let selected = vm.activityFeed == feed
                Button {
                    Task { await vm.loadActivity(userId: userId, feed: feed) }
                } label: {
                    HStack(spacing: 6) {
                        IconView(feed.icon).font(.caption)
                        Text(feed.label).font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(
                        Capsule().fill(selected ? Color.primary.opacity(0.12) : Color.secondary.opacity(0.08))
                    )
                    .overlay(
                        Capsule().strokeBorder(selected ? Color.primary.opacity(0.3) : Color.clear, lineWidth: 1)
                    )
                    .foregroundStyle(selected ? Color.primary : .secondary)
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
    }

    @ViewBuilder
    private var content: some View {
        if vm.isLoadingActivity && vm.activity.isEmpty {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if vm.activity.isEmpty {
            ContentUnavailableView {
                Label("profile.no_activity", icon: "bubble.left.and.text.bubble.right")
            } description: {
                Text(emptyText)
            }
        } else {
            List {
                if let topContent {
                    topContent
                        .listRowInsets(EdgeInsets())
                        #if !os(tvOS)
                        .listRowSeparator(.hidden)
                        #endif
                        .listRowBackground(Color.clear)
                }
                ForEach(vm.activity) { item in
                    activityCard(item)
                        #if !os(tvOS)
                        .listRowSeparator(.hidden)
                        #endif
                        .listRowInsets(EdgeInsets(top: 5, leading: 12, bottom: 5, trailing: 12))
                        .listRowBackground(Color.clear)
                }

                if vm.hasNextActivityPage {
                    loadMoreButton
                    .padding(.vertical, 10)
                    #if !os(tvOS)
                    .listRowSeparator(.hidden)
                    #endif
                    .listRowBackground(Color.clear)
                }
            }
            .softScrollEdges()
            .listStyle(.plain)
            .circleRefreshable { await vm.loadActivity(userId: userId) }
        }
    }

    private var loadMoreButton: some View {
        Button {
            Task { await vm.loadActivity(userId: userId, loadMore: true) }
        } label: {
            HStack {
                Spacer()
                if vm.isLoadingActivity {
                    ProgressView().controlSize(.small)
                } else {
                    Text("profile.load_more").font(.subheadline.weight(.medium))
                }
                Spacer()
            }
        }
    }

    private var emptyText: String {
        switch vm.activityFeed {
        case .mine: return String(localized: "profile.no_activity_found")
        case .following: return String(localized: "profile.no_recent_activity_from_people")
        case .global: return String(localized: "profile.no_global_activity_available")
        }
    }

    @ViewBuilder
    private func activityCard(_ item: UserActivity) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header row — MAL "activity" is the user's own watch history with no
            // associated poster, so show only the timestamp (no "Unknown" user).
            HStack(spacing: 10) {
                if isMAL {
                    Text(item.createdAt.toTimeAgo()).font(.caption2).foregroundStyle(.secondary)
                } else {
                    if let url = item.user?.avatar?.large {
                        CachedAsyncImage(urlString: url)
                            .frame(width: 36, height: 36).clipShape(Circle())
                            .onTapGesture {
                                targetUsername = item.user?.name
                                targetUserId = item.user?.id
                            }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.user?.name ?? String(localized: "shared.unknown"))
                            .font(.subheadline.weight(.semibold))
                            .onTapGesture {
                                targetUsername = item.user?.name
                                targetUserId = item.user?.id
                            }
                        Text(item.createdAt.toTimeAgo()).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }

            // Content
            Group {
                switch item.kind {
                case .text(let text):
                    MarkdownText(text: text, font: .callout)
                        .lineLimit(6)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                case .list(let status, let progress, let media):
                    Button {
                        targetMediaId = media?.id
                    } label: {
                        HStack(alignment: .top, spacing: 10) {
                            let poster = media?.coverImage?.large ?? media.flatMap { malPosters[$0.id] }
                            if let img = poster {
                                CachedAsyncImage(urlString: img)
                                    .frame(width: isFullScreen ? 76 : 48, height: isFullScreen ? 108 : 66)
                                    .clipShape(RoundedRectangle(cornerRadius: isFullScreen ? 10 : 6))
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                CardTitle(media?.displayTitle ?? "")
                                    .font(isFullScreen ? .system(size: 19, weight: .bold) : .subheadline.weight(.semibold))
                                    .multilineTextAlignment(.leading)
                                Text(verbatim: "\(status.capitalized) \(progress ?? "")")
                                    .font(isFullScreen ? .system(size: 15, weight: .medium) : .caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { if !isMAL { selectedActivity = item } }

            // Action row — likes/replies are AniList-only; MAL history has none.
            if !isMAL {
                HStack(spacing: 16) {
                    // Like button
                    Button {
                        Task { await toggleLike(item) }
                    } label: {
                        HStack(spacing: 4) {
                            IconView(isLiked(for: item) ? "heart.fill" : "heart")
                                .foregroundStyle(isLiked(for: item) ? .pink : .secondary)
                            Text("\(likeCount(for: item))")
                                .foregroundStyle(isLiked(for: item) ? .pink : .secondary)
                        }
                        .font(.caption)
                    }
                    .buttonStyle(.plain)
                    .disabled(togglingIds.contains(item.id))

                    // Comments
                    Button { selectedActivity = item } label: {
                        HStack(spacing: 4) {
                            IconView("bubble.left")
                            Text("\(replyCount(for: item))")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)

                    Spacer()
                }
            }
        }
        .padding(isFullScreen ? 0 : 12)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.secondary.opacity(isFullScreen ? 0 : 0.08))
        )
        .task(id: item.id) {
            // Lazily fetch the MAL poster for this row (history feed carries no art).
            guard isMAL, case .list(_, _, let media) = item.kind,
                  let m = media, m.coverImage?.large == nil, malPosters[m.id] == nil else { return }
            if let url = try? await MALDiscoveryService.shared.posterURL(malId: m.id) {
                malPosters[m.id] = url
            }
        }
        .contextMenu {
            if !isMAL && item.user?.id == anilistAuth.userId {
                Button(role: .destructive) {
                    activityToDelete = item
                } label: {
                    Label("common.delete", icon: "trash")
                }
            }
            
            Button {
                selectedActivity = item // This will open detail which has likes sheet
            } label: {
                Label("profile.view_likes", icon: "heart.text.square")
            }
        }
    }

    private func performDelete(_ item: UserActivity) async {
        let backup = vm.activity
        withAnimation { vm.activity.removeAll { $0.id == item.id } }
        activityToDelete = nil
        do {
            try await AniListSocialService.shared.deleteActivity(id: item.id)
        } catch {
            // The optimistic removal is rolled back, but the activity silently reappearing
            // reads as a UI glitch rather than a failed delete.
            Logger.shared.log("[Social] Delete activity failed: \(error.localizedDescription)", type: "Error")
            withAnimation { vm.activity = backup }
            #if os(iOS)
            ToastManager.shared.show(message: String(localized: "profile.couldnt_delete_activity"), type: .error)
            #endif
        }
    }

    private func toggleLike(_ item: UserActivity) async {
        togglingIds.insert(item.id)
        let cur = likeOverrides[item.id] ?? (item.likeCount, item.isLiked)
        withAnimation {
            likeOverrides[item.id] = (cur.liked ? max(0, cur.count - 1) : cur.count + 1, !cur.liked)
        }
        // The override always wins for display, so a failed like would otherwise stay on screen
        // as liked forever. Put it back the way the detail view does.
        if await !vm.toggleLike(activityId: item.id, type: .activity) {
            withAnimation { likeOverrides[item.id] = cur }
        }
        togglingIds.remove(item.id)
    }
}

extension Int: @retroactive Identifiable {
    public var id: Int { self }
}

import SwiftUI

private struct ReplyLikeTarget: Identifiable { let id: Int }

struct ActivityDetailView: View {
    @State private var activity: AniListActivity
    /// Called when a reply is successfully posted, so parent can update its count
    var onReplyPosted: (() -> Void)?
    /// Called when like state changes, so parent can sync the card
    var onLikeChanged: ((Int, Bool) -> Void)?
    /// Called when the activity is deleted, so parent can remove it from the list
    var onDeleted: (() -> Void)?

    @State private var replies: [ActivityReply] = []
    /// The page of replies to ask for next; nil once they're all here.
    @State private var nextReplyPage: Int?
    @State private var repliesFailed = false
    @State private var isLoadingReplies = true
    @State private var replyText = ""
    @State private var isPosting = false

    // Local mutable like state for the main activity
    @State private var likeCount: Int
    @State private var isLiked: Bool
    @State private var isTogglingLike = false

    // Per-reply like overrides keyed by reply id
    @State private var replyLikes: [Int: (count: Int, liked: Bool)] = [:]
    @State private var togglingReplyIds: Set<Int> = []

    // Delete state
    @State private var confirmDeleteActivity = false
    @State private var replyToDelete: ActivityReply?

    // Likes sheets
    @State private var showActivityLikes = false
    /// The likes sheet grows out of whichever opened it: the avatars or the count.
    @Namespace private var likesZoom
    @State private var likesZoomID = "likesPreview"
    @State private var showLikesForReply: ReplyLikeTarget?

    @Environment(\.dismiss) private var dismiss
    @AppStorage(DetailLayoutSetting.fullScreenKey) private var fullScreenLayout = true
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var usesFullScreen: Bool {
        DetailLayoutSetting.usesNewPages(enabled: fullScreenLayout, horizontalSizeClass: horizontalSizeClass)
    }

    // Navigation
    @State private var targetUserId: Int?
    @State private var targetUsername: String?
    @State private var targetMediaId: Int?
    
    // Likes preview
    @State private var likePreviewUsers: [ActivityUser] = []

    private var currentUserId: Int? { AniListAuthManager.shared.userId }

    init(activity: AniListActivity,
         onReplyPosted: (() -> Void)? = nil,
         onLikeChanged: ((Int, Bool) -> Void)? = nil,
         onDeleted: (() -> Void)? = nil) {
        _activity = State(initialValue: activity)
        self.onReplyPosted = onReplyPosted
        self.onLikeChanged = onLikeChanged
        self.onDeleted = onDeleted
        _likeCount = State(initialValue: activity.likeCount)
        _isLiked = State(initialValue: activity.isLiked)
    }

    var body: some View {
        Group {
            if usesFullScreen {
                #if !os(tvOS)
                fullScreenPage
                #endif
            } else {
                plainPage
            }
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("common.done") { dismiss() }
            }
        }
        .task {
            await loadAll()
        }
        .adaptiveSheet(item: $targetUserId) { uid in
            ProfileView(userId: uid, username: targetUsername ?? String(localized: "common.profile"), avatarURL: nil)
        }
        .adaptiveSheet(item: $targetMediaId) { mid in
            AniListDetailView(mediaId: mid)
        }
        #if !os(iOS)
        .macSheetFrame()
        #endif
        .alert("profile.delete_activity", isPresented: $confirmDeleteActivity) {
            Button("common.delete", role: .destructive) {
                Task { await performDeleteActivity() }
            }
            Button("common.cancel", role: .cancel) {}
        } message: {
            Text("profile.this_cannot_be_undone")
        }
        .alert("profile.delete_reply_confirm", isPresented: Binding(
            get: { replyToDelete != nil },
            set: { if !$0 { replyToDelete = nil } }
        )) {
            Button("common.delete", role: .destructive) {
                if let reply = replyToDelete {
                    Task { await performDeleteReply(reply) }
                }
            }
            Button("common.cancel", role: .cancel) { replyToDelete = nil }
        } message: {
            Text("profile.this_cannot_be_undone")
        }
        .adaptiveSheet(isPresented: $showActivityLikes) {
            LikesSheetView(id: activity.id, type: .activity)
                #if os(iOS)
                .adaptivePresentationDetents([.medium, .large])

                #else

                .macSheetFrame()

                #endif
                .zoomingOut(of: likesZoomID, in: likesZoom)
        }
        .adaptiveSheet(item: $showLikesForReply) { target in
            LikesSheetView(id: target.id, type: .activityReply)
                #if os(iOS)
                .adaptivePresentationDetents([.medium, .large])

                #else

                .macSheetFrame()

                #endif
        }
    }

    private var plainPage: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    activityHeader
                        .padding(14)

                    Divider().padding(.horizontal, 14)

                    repliesSection
                        .padding(.horizontal, 14)
                        .padding(.top, 12)
                }
            }
            .softScrollEdges()
            
            replyComposer
                .padding(14)
                .padding(.bottom, 12)
        }
        .navigationTitle("shared.activity")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    #if !os(tvOS)
    // MARK: - Full-screen layout

    private var fullScreenPage: some View {
        let name = activity.user?.name ?? String(localized: "shared.unknown")
        var media: ActivityMedia?
        if case .list(let entry) = activity { media = entry.media }
        let cover = media?.coverImage?.best
        return FullScreenSocialPage(
            title: media?.displayTitle ?? name,
            imageURL: cover ?? activity.user?.avatar?.large,
            isBlurred: cover == nil,
            share: cover == nil ? 0.34 : 0.56,
            onRefresh: { await loadAll() },
            heading: {
                if case .list(let entry) = activity {
                    Button { targetMediaId = entry.media?.id } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            FullScreenSocialTitle(text: entry.media?.displayTitle ?? "")
                                .lineLimit(3)
                            StatusLine(text: "\(entry.status?.capitalized ?? "") \(entry.progress ?? "")")
                        }
                        .multilineTextAlignment(.leading)
                        .contentShape(Rectangle())
                    }
                    .pressable(scale: 0.98)
                } else {
                    Button { openAuthor() } label: {
                        VStack(alignment: .leading, spacing: 12) {
                            CachedAsyncImage(urlString: activity.user?.avatar?.large ?? "")
                                .frame(width: 72, height: 72)
                                .clipShape(Circle())
                            FullScreenSocialTitle(text: name).lineLimit(1)
                        }
                        .contentShape(Rectangle())
                    }
                    .pressable(scale: 0.98)
                }
            },
            content: { _ in
                VStack(alignment: .leading, spacing: 20) {
                    if case .text(let status) = activity {
                        MarkdownText(text: status.text ?? "", font: .system(size: 17))
                            .contextMenu { deleteActivityButton }
                        Text(activity.createdAt.toTimeAgo())
                            .font(.system(size: 14, weight: .medium)).foregroundStyle(.secondary)
                    } else {
                        Button { openAuthor() } label: { author(name) }.buttonStyle(.plain)
                    }
                    HStack(spacing: 20) {
                        likeButton
                        if !likePreviewUsers.isEmpty { likesPreviewRow }
                    }
                    VStack(alignment: .leading, spacing: 18) {
                        Text("profile.comments")
                            .font(.system(size: 22, weight: .heavy))
                            .tracking(-0.4)
                            .accessibilityAddTraits(.isHeader)
                        if isLoadingReplies {
                            ProgressView().frame(maxWidth: .infinity)
                        } else if replies.isEmpty {
                            Text("profile.no_comments_yet")
                                .font(.system(size: 15, weight: .medium)).foregroundStyle(.white.opacity(0.75))
                        } else {
                            LazyVStack(alignment: .leading, spacing: 18) {
                                ForEach(replies) { replyRow($0) }
                                moreReplies
                            }
                        }
                    }
                    .padding(.top, 8)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, FullScreenMetrics.margin)
            }
        )
        .safeAreaInset(edge: .bottom, spacing: 0) {
            composerField
                .padding(.leading, 18)
                .padding(.trailing, 8)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .environment(\.colorScheme, .dark)
        }
    }

    private func openAuthor() {
        targetUsername = activity.user?.name
        targetUserId = activity.user?.id
    }

    private func author(_ name: String) -> some View {
        HStack(spacing: 12) {
            CachedAsyncImage(urlString: activity.user?.avatar?.large ?? "")
                .frame(width: 44, height: 44)
                .clipShape(Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 17, weight: .bold))
                Text(activity.createdAt.toTimeAgo())
                    .font(.system(size: 14, weight: .medium)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .contextMenu { deleteActivityButton }
    }

    /// What was done with the title, in its artwork's colour.
    private struct StatusLine: View {
        let text: String
        @Environment(\.artworkTint) private var tint

        var body: some View {
            Text(verbatim: text)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(tint?.accent ?? .white)
        }
    }
    #endif

    @ViewBuilder
    private var deleteActivityButton: some View {
        if activity.user?.id == currentUserId {
            Button(role: .destructive) {
                confirmDeleteActivity = true
            } label: {
                Label("common.delete", icon: "trash")
            }
        }
    }

    // MARK: - Activity Header

    private var activityHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                if let url = activity.user?.avatar?.large {
                    CachedAsyncImage(urlString: url)
                        .frame(width: 40, height: 40).clipShape(Circle())
                        .onTapGesture {
                            targetUsername = activity.user?.name
                            targetUserId = activity.user?.id
                        }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(activity.user?.name ?? String(localized: "shared.unknown"))
                        .font(.subheadline.weight(.semibold))
                        .onTapGesture {
                            targetUsername = activity.user?.name
                            targetUserId = activity.user?.id
                        }
                    Text(activity.createdAt.toTimeAgo()).font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
            }

            switch activity {
            case .text(let a):
                MarkdownText(text: a.text ?? "", font: .body)
            case .list(let a):
                Button {
                    targetMediaId = a.media?.id
                } label: {
                    HStack(alignment: .top, spacing: 12) {
                        if let img = a.media?.coverImage?.large {
                            CachedAsyncImage(urlString: img)
                                .frame(width: 52, height: 72)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(a.media?.displayTitle ?? "").font(.subheadline.weight(.semibold))
                                .multilineTextAlignment(.leading)
                            Text(verbatim: "\(a.status?.capitalized ?? "") \(a.progress ?? "")")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
            
            if !likePreviewUsers.isEmpty {
                likesPreviewRow
            }

            HStack(spacing: 20) {
                likeButton
                HStack(spacing: 5) {
                    IconView("bubble.left")
                    Text("\(replies.isEmpty || nextReplyPage != nil ? activity.replyCount : replies.count)")
                }
                .font(.subheadline).foregroundStyle(.secondary)
            }
            .padding(.top, 2)
        }
        .contextMenu { deleteActivityButton }
    }

    private var likesPreviewRow: some View {
        Button {
            likesZoomID = "likesPreview"
            showActivityLikes = true
        } label: {
            HStack(spacing: -8) {
                ForEach(likePreviewUsers.prefix(5)) { user in
                    CachedAsyncImage(urlString: user.avatar?.large ?? "")
                        .frame(width: 24, height: 24)
                        .clipShape(Circle())
                        #if os(iOS)
                        .overlay(Circle().stroke(Color(UIColor.systemBackground), lineWidth: 1.5))
                        #elseif os(tvOS)
                        // tvOS has no system background color for the ring, so the avatar goes without one.
                        #else
                        .overlay(Circle().stroke(Color(NSColor.windowBackgroundColor), lineWidth: 1.5))
                        #endif
                }
                
                if likeCount > 5 {
                    Text("+\(likeCount - 5)")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 12)
                } else if likeCount > 0 && !likePreviewUsers.isEmpty {
                    Text("profile.liked_this")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.leading, 12)
                }
            }
        }
        .buttonStyle(.plain)
        .zoomSource("likesPreview", in: likesZoom, cornerRadius: 12)
    }

    private var likeButton: some View {
        HStack(spacing: 5) {
            Button {
                Task { await toggleActivityLike() }
            } label: {
                IconView(isLiked ? "heart.fill" : "heart")
                    .foregroundStyle(isLiked ? .pink : .secondary)
            }
            .buttonStyle(.plain)
            .disabled(isTogglingLike)

            Button {
                likesZoomID = "likeCount"
                showActivityLikes = true
            } label: {
                Text("\(likeCount)")
                    .foregroundStyle(isLiked ? .pink : .secondary)
            }
            .buttonStyle(.plain)
            .zoomSource("likeCount", in: likesZoom, cornerRadius: 8)
        }
        .font(.subheadline)
    }

    // MARK: - Replies

    private var repliesSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("profile.comments")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.bottom, 4)

            if isLoadingReplies {
                ProgressView().frame(maxWidth: .infinity, alignment: .center).padding(.vertical, 20)
            } else if replies.isEmpty {
                Text("profile.no_comments_yet").font(.subheadline).foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .center).padding(.vertical, 20)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(replies) { reply in
                        replyRow(reply)
                        if reply.id != replies.last?.id {
                            Divider().padding(.leading, 50)
                        }
                    }
                    moreReplies
                }
            }
        }
    }

    /// Under the replies while there are more: loads the next ones as it comes on screen.
    @ViewBuilder private var moreReplies: some View {
        if let page = nextReplyPage {
            Group {
                if repliesFailed {
                    Button("common.retry") { Task { await loadReplies(page: page) } }
                } else {
                    ProgressView()
                        .onAppear { Task { await loadReplies(page: page) } }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            // One of its own per page, so it's asked again when it stays on screen.
            .id("more-\(page)")
        }
    }

    private func replyRow(_ reply: ActivityReply) -> some View {
        let liked = replyLikes[reply.id]?.liked ?? reply.isLiked
        let count = replyLikes[reply.id]?.count ?? reply.likeCount
        let isToggling = togglingReplyIds.contains(reply.id)

        return HStack(alignment: .top, spacing: 10) {
            if let url = reply.user?.avatar?.large {
                CachedAsyncImage(urlString: url)
                    .frame(width: 32, height: 32).clipShape(Circle())
                    .onTapGesture {
                        targetUsername = reply.user?.name
                        targetUserId = reply.user?.id
                    }
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(reply.user?.name ?? String(localized: "shared.unknown"))
                        .font(.caption.weight(.semibold))
                        .onTapGesture {
                            targetUsername = reply.user?.name
                            targetUserId = reply.user?.id
                        }
                    Spacer()
                    Text(reply.createdAt.toTimeAgo()).font(.caption2).foregroundStyle(.secondary)
                }
                MarkdownText(text: reply.text ?? "", font: .callout)
                HStack(spacing: 4) {
                    Button {
                        Task { await toggleReplyLike(reply: reply) }
                    } label: {
                        IconView(liked ? "heart.fill" : "heart")
                            .foregroundStyle(liked ? .pink : .secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(isToggling)

                    Button {
                        showLikesForReply = ReplyLikeTarget(id: reply.id)
                    } label: {
                        Text("\(count)")
                            .foregroundStyle(liked ? .pink : .secondary)
                    }
                    .buttonStyle(.plain)
                }
                .font(.caption)
            }
        }
        .padding(.vertical, 10)
        .contextMenu {
            if reply.user?.id == currentUserId {
                Button(role: .destructive) {
                    replyToDelete = reply
                } label: {
                    Label("profile.delete_reply", icon: "trash")
                }
            }
        }
    }

    // MARK: - Composer

    private var replyComposer: some View {
        VStack(spacing: 8) {
            Divider()
            composerField
        }
    }

    private var composerField: some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("profile.add_a_comment", text: $replyText)
                .font(.callout)
                .lineLimit(5)
                .padding(.vertical, 6)

            Button {
                Task { await postReply() }
            } label: {
                if isPosting {
                    ProgressView().scaleEffect(0.8).frame(width: 32, height: 32)
                } else {
                    IconView("paperplane.fill")
                        .font(.title3)
                        .foregroundStyle(replyText.trimmingCharacters(in: .whitespaces).isEmpty
                            ? .secondary : Color.accentColor)
                        .frame(width: 32, height: 32)
                }
            }
            .disabled(replyText.trimmingCharacters(in: .whitespaces).isEmpty || isPosting)
        }
    }

    // MARK: - Actions

    private func loadAll() async {
        async let replies: () = loadReplies()
        async let likes: () = loadLikePreview()
        async let full: () = loadFullActivity()
        _ = await (replies, likes, full)
    }

    private func loadFullActivity() async {
        if let full = try? await AniListSocialService.shared.fetchActivityById(id: activity.id) {
            activity = full
        }
    }

    private func loadReplies() async {
        isLoadingReplies = true
        let first = try? await AniListSocialService.shared.fetchActivityReplies(activityId: activity.id)
        replies = first?.replies ?? []
        nextReplyPage = first?.hasNextPage == true ? 2 : nil
        repliesFailed = false
        isLoadingReplies = false
    }

    private func loadReplies(page: Int) async {
        repliesFailed = false
        do {
            let next = try await AniListSocialService.shared.fetchActivityReplies(activityId: activity.id, page: page)
            guard nextReplyPage == page else { return }
            // One just posted is at the end already; it moves to its place when its page comes.
            let ids = Set(next.replies.map(\.id))
            replies = replies.filter { !ids.contains($0.id) } + next.replies
            nextReplyPage = next.hasNextPage ? page + 1 : nil
        } catch {
            repliesFailed = true
        }
    }

    private func loadLikePreview() async {
        if let result = try? await AniListSocialService.shared.fetchLikes(id: activity.id, type: .activity) {
            likePreviewUsers = result.users
        }
    }

    private func postReply() async {
        let text = replyText.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        isPosting = true
        if let reply = try? await AniListSocialService.shared.postReply(activityId: activity.id, text: text) {
            withAnimation { replies.append(reply) }
            replyText = ""
            onReplyPosted?()
        }
        isPosting = false
    }

    private func toggleActivityLike() async {
        isTogglingLike = true
        let prev = (likeCount, isLiked)
        withAnimation {
            likeCount = isLiked ? likeCount - 1 : likeCount + 1
            isLiked.toggle()
        }
        if let (count, liked) = try? await AniListSocialService.shared.toggleActivityLike(id: activity.id) {
            withAnimation {
                likeCount = count
                isLiked = liked
            }
            onLikeChanged?(count, liked)
        } else {
            withAnimation { (likeCount, isLiked) = prev }
        }
        isTogglingLike = false
    }

    private func toggleReplyLike(reply: ActivityReply) async {
        togglingReplyIds.insert(reply.id)
        let cur = replyLikes[reply.id] ?? (reply.likeCount, reply.isLiked)
        withAnimation {
            replyLikes[reply.id] = (cur.liked ? cur.count - 1 : cur.count + 1, !cur.liked)
        }
        if let (count, liked) = try? await AniListSocialService.shared.toggleReplyLike(id: reply.id) {
            withAnimation { replyLikes[reply.id] = (count, liked) }
        } else {
            withAnimation { replyLikes[reply.id] = cur }
        }
        togglingReplyIds.remove(reply.id)
    }

    private func performDeleteActivity() async {
        do {
            try await AniListSocialService.shared.deleteActivity(id: activity.id)
            onDeleted?()
            dismiss()
        } catch {
            // Swallowing this made a failed delete look like a no-op: the sheet stayed put and
            // the user just tapped Delete again. The reply path already restores + reports.
            Logger.shared.log("[Social] Delete activity failed: \(error.localizedDescription)", type: "Error")
            #if os(iOS)
            ToastManager.shared.show(message: String(localized: "profile.couldnt_delete_activity"), type: .error)
            #endif
        }
    }

    private func performDeleteReply(_ reply: ActivityReply) async {
        let backup = replies
        withAnimation { replies.removeAll { $0.id == reply.id } }
        replyToDelete = nil
        do {
            try await AniListSocialService.shared.deleteReply(id: reply.id)
        } catch {
            // The optimistic removal is rolled back, but without a message the reply just
            // reappears with no explanation.
            Logger.shared.log("[Social] Delete reply failed: \(error.localizedDescription)", type: "Error")
            withAnimation { replies = backup }
            #if os(iOS)
            ToastManager.shared.show(message: String(localized: "profile.couldnt_delete_reply"), type: .error)
            #endif
        }
    }
}

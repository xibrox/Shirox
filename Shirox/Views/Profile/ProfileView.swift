import SwiftUI

enum ProfileTab: CaseIterable {
    case activity, favourites, stats, social

    var title: String {
        switch self {
        case .activity:   return String(localized: "shared.activity")
        case .favourites: return String(localized: "profile.favourites")
        case .stats:      return String(localized: "profile.stats")
        case .social:     return String(localized: "profile.social")
        }
    }

    var icon: String {
        switch self {
        case .activity:   return "bubble.left.and.bubble.right"
        case .favourites: return "heart"
        case .stats:      return "chart.bar"
        case .social:     return "person.2"
        }
    }
}

struct ProfileView: View {
    let userId: Int
    let username: String
    let avatarURL: String?
    /// Pushed onto the Library's navigation stack (your own profile) rather than shown in a
    /// sheet of its own: no stack or Done button of its own then.
    var isPushed = false

    @StateObject private var vm = ProfileViewModel()
    @State private var selectedTab: ProfileTab = .activity
    @State private var showLogoutConfirm = false
    @State private var staleBannerDismissed = false
    @Environment(\.dismiss) private var dismiss
    @AppStorage(DetailLayoutSetting.fullScreenKey) private var fullScreenLayout = true
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var usesFullScreen: Bool {
        DetailLayoutSetting.usesNewPages(enabled: fullScreenLayout, horizontalSizeClass: horizontalSizeClass)
    }

    @ObservedObject private var anilistAuth = AniListAuthManager.shared
    @ObservedObject private var malAuth = MALAuthManager.shared
    @ObservedObject private var providerManager = ProviderManager.shared

    private var activeProviderType: ProviderType {
        providerManager.fallbackActive
            ? (providerManager.fallback?.providerType ?? .anilist)
            : (providerManager.primary?.providerType ?? .anilist)
    }

    /// AniList or MyAnimeList, for the lines that name the service.
    private var providerName: String {
        activeProviderType == .mal ? ProviderType.mal.displayName : ProviderType.anilist.displayName
    }

    private var isOwnProfile: Bool {
        activeProviderType == .mal
            ? userId == malAuth.userId
            : userId == anilistAuth.userId
    }

    /// Tabs available for the active provider. MAL has no favourites data source,
    /// so that tab is omitted under MAL.
    private var availableTabs: [ProfileTab] {
        activeProviderType == .mal
            ? ProfileTab.allCases.filter { $0 != .favourites }
            : ProfileTab.allCases
    }

    private var scrollableHeader: AnyView {
        AnyView(
            VStack(spacing: 0) {
                profileHeader
                    .padding(.bottom, 16)
                tabBar
                    .padding(.horizontal)
                    .padding(.bottom, 6)
                Divider().opacity(0.4)
            }
        )
    }

    var body: some View {
        if isPushed {
            page
        } else {
            NavigationStack { page }
        }
    }

    private var page: some View {
        ZStack {
            if vm.user == nil && vm.profileLoadFailed {
                if usesFullScreen {
                    ContentUnavailableView {
                        Label("profile.couldnt_load_right_now", icon: "wifi.exclamationmark")
                    } description: {
                        Text("profile.may_be_busy_give_it \(providerName)")
                    } actions: {
                        Button("common.retry") { Task { await vm.loadProfile(userId: userId) } }
                    }
                    .fullScreenState()
                } else {
                    retryState
                }
            } else if vm.user == nil && vm.isLoadingProfile {
                loadingState
                    .fullScreenState()
            } else if usesFullScreen {
                #if !os(tvOS)
                fullScreenPage
                #endif
            } else {
                VStack(spacing: 0) {
                    if vm.usingCachedData && !staleBannerDismissed {
                        staleBanner
                    }
                    tabContent
                }
            }
        }
        .onChangeOf(vm.usingCachedData) { isStale in
            if !isStale { staleBannerDismissed = false }
        }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: isPushed ? .primaryAction : .cancellationAction) {
                if isOwnProfile {
                    Button(role: .destructive) { showLogoutConfirm = true } label: {
                        IconView("rectangle.portrait.and.arrow.right")
                            .foregroundStyle(.red)
                    }
                    .accessibilityLabel("profile.log_out")
                }
            }
            // An `if` around the item needs iOS 16; one inside it doesn't.
            ToolbarItem(placement: .confirmationAction) {
                if !isPushed {
                    Button("common.done") { dismiss() }
                }
            }
        }
        .task {
            await vm.loadProfile(userId: userId)
            if !isOwnProfile {
                await vm.loadActivity(userId: userId, feed: .mine)
            }
        }
        .onChangeOf(activeProviderType) { _ in
            if !availableTabs.contains(selectedTab) { selectedTab = .activity }
        }
        #if !os(iOS)
        .macSheetFrame()
        #endif
        .confirmationDialog(String(localized: "profile.log_out_of \(providerName)"), isPresented: $showLogoutConfirm, titleVisibility: .visible) {
            Button("profile.log_out", role: .destructive) {
                if activeProviderType == .mal {
                    MALAuthManager.shared.logout()
                } else {
                    AniListAuthManager.shared.logout()
                }
                dismiss()
            }
            Button("common.cancel", role: .cancel) { }
        }
    }

    #if !os(tvOS)
    // MARK: - Full-screen layout

    private var fullScreenPage: some View {
        let tabs = availableTabs
        let selection = Binding(get: { tabs.firstIndex(of: selectedTab) ?? 0 }, set: { selectedTab = tabs[$0] })
        let picture = vm.user?.avatarURL ?? avatarURL
        return FullScreenSocialPage(
            title: vm.user?.name ?? username,
            imageURL: vm.user?.bannerImage ?? picture,
            isBlurred: vm.user?.bannerImage == nil,
            maxContentWidth: selectedTab == .favourites ? .infinity : 860,
            onRefresh: { await refresh() },
            heading: {
                VStack(alignment: .leading, spacing: 12) {
                    if let picture {
                        CachedAsyncImage(urlString: picture)
                            .frame(width: 84, height: 84)
                            .clipShape(Circle())
                            .accessibilityHidden(true)
                    }
                    HStack(spacing: 16) {
                        FullScreenSocialTitle(text: vm.user?.name ?? username).lineLimit(1)
                        Spacer(minLength: 0)
                        if !isOwnProfile && activeProviderType == .anilist && anilistAuth.isLoggedIn { followButton }
                    }
                }
            },
            content: { width in
                VStack(alignment: .leading, spacing: 6) {
                    if let about = vm.user?.about, !about.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        MarkdownText(text: about, font: .subheadline)
                            .foregroundStyle(.white.opacity(0.8))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, FullScreenMetrics.margin)
                            .padding(.bottom, 8)
                    }
                    FullScreenTabs(tabs: tabs.indices.map { (id: $0, title: tabs[$0].title) }, selection: selection) { EmptyView() }
                    if vm.usingCachedData && !staleBannerDismissed { staleBanner }
                    switch selectedTab {
                    case .activity:
                        ProfileActivityView(vm: vm, userId: userId, isFullScreen: true)
                    case .favourites:
                        ProfileFavouritesView(favourites: vm.user?.favourites, wallWidth: width) { media in
                            Task { await vm.loadMoreFavourites(after: media) }
                        }
                            .padding(.top, 8)
                    case .stats:
                        ProfileStatsView(
                            stats: vm.user?.statistics?.anime,
                            scoreFormat: activeProviderType == .anilist ? anilistAuth.scoreFormat : .point10,
                            isFullScreen: true
                        )
                    case .social:
                        ProfileSocialView(vm: vm, userId: userId, isFullScreen: true)
                    }
                }
            }
        )
    }

    private func refresh() async {
        await vm.loadProfile(userId: userId)
        switch selectedTab {
        case .activity:
            await vm.loadActivity(userId: userId)
        case .social:
            await vm.loadSocial(userId: userId, type: .followers)
            if activeProviderType != .mal { await vm.loadSocial(userId: userId, type: .following) }
        case .favourites, .stats:
            break
        }
    }
    #endif

    @ViewBuilder
    private var tabContent: some View {
        switch selectedTab {
        case .activity:
            ProfileActivityView(vm: vm, userId: userId, topContent: scrollableHeader)
        case .favourites:
            ScrollView {
                scrollableHeader
                ProfileFavouritesView(favourites: vm.user?.favourites) { media in
                    Task { await vm.loadMoreFavourites(after: media) }
                }
            }
            .softScrollEdges()
        case .stats:
            ScrollView {
                scrollableHeader
                ProfileStatsView(
                    stats: vm.user?.statistics?.anime,
                    scoreFormat: activeProviderType == .anilist ? anilistAuth.scoreFormat : .point10
                )
            }
            .softScrollEdges()
        case .social:
            ProfileSocialView(vm: vm, userId: userId, topContent: scrollableHeader)
        }
    }

    private var loadingState: some View {
        VStack(spacing: 14) {
            ProgressView()
            Text("profile.hang_tight_loading_your_profile")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var retryState: some View {
        VStack(spacing: 14) {
            IconView("wifi.exclamationmark")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text("profile.couldnt_load_right_now")
                .font(.headline)
            Text("profile.may_be_busy_give_it \(providerName)")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button {
                Task { await vm.loadProfile(userId: userId) }
            } label: {
                Text("common.retry")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 18).padding(.vertical, 8)
                    .background(Color.accentColor)
                    .foregroundStyle(.white)
                    .clipShape(Capsule())
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var staleBanner: some View {
        HStack(spacing: 8) {
            IconView("arrow.clockwise.circle")
                .font(.footnote)
            Text("profile.showing_saved_profile_rate_limited \(providerName)")
                .font(.caption)
                .lineLimit(2)
            Spacer(minLength: 8)
            Button {
                withAnimation { staleBannerDismissed = true }
            } label: {
                IconView("xmark").font(.caption2)
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(Color.secondary.opacity(0.12))
    }

    private var profileHeader: some View {
        let avatarSize: CGFloat = 90
        let bannerHeight: CGFloat = 150
        let overlap = avatarSize / 2  // avatar sits half on the banner, half below it

        return VStack(alignment: .leading, spacing: 0) {
            // Banner, over a clear box: a wide picture on its own made the whole header wider
            // than the screen.
            Color.clear.overlay {
                if let banner = vm.user?.bannerImage {
                    CachedAsyncImage(urlString: banner).scaledToFill()
                } else {
                    LinearGradient(
                        colors: [Color.accentColor.opacity(0.35), Color.accentColor.opacity(0.10)],
                        startPoint: .top, endPoint: .bottom
                    )
                }
            }
            .frame(height: bannerHeight)
            .clipped()

            // Only the avatar straddles the banner edge (half on / half below).
            // The name + follow button stay fully below the banner line, beside
            // the avatar's lower half. Pulling the avatar up with negative top
            // padding makes the row exactly `overlap` tall, so nothing else can
            // creep up into the banner.
            HStack(spacing: 12) {
                profileAvatar(size: avatarSize)
                    .padding(.top, -overlap)

                Text(vm.user?.name ?? username)
                    .font(.title3.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)

                Spacer(minLength: 8)

                // Follow Button (AniList only)
                if !isOwnProfile && activeProviderType == .anilist && anilistAuth.isLoggedIn {
                    followButton
                }
            }
            .padding(.horizontal, 16)

            if let about = vm.user?.about, !about.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                MarkdownText(text: about, font: .footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.top, 10)
            }
        }
    }

    @ViewBuilder
    private func profileAvatar(size: CGFloat) -> some View {
        Group {
            if let url = vm.user?.avatarURL ?? avatarURL {
                CachedAsyncImage(urlString: url)
                    .frame(width: size, height: size)
                    .clipShape(Circle())
            } else {
                Circle()
                    .fill(Color.secondary.opacity(0.25))
                    .frame(width: size, height: size)
                    .overlay(
                        IconView("person.fill")
                            .font(.system(size: size * 0.45))
                            .foregroundStyle(.secondary)
                    )
            }
        }
        #if os(iOS)
        .overlay(Circle().strokeBorder(Color(UIColor.systemBackground), lineWidth: 4))
        #elseif os(tvOS)
        // tvOS has no system background color for the ring, so the avatar goes without one.
        #else
        .overlay(Circle().strokeBorder(Color(NSColor.windowBackgroundColor), lineWidth: 4))
        #endif
        .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
    }

    private var followButton: some View {
        Button {
            Task { await vm.toggleFollow(userId: userId) }
        } label: {
            Group {
                if vm.isTogglingFollow {
                    ProgressView().tint(.white).scaleEffect(0.75)
                } else {
                    Text(vm.user?.isFollowing == true ? String(localized: "common.following") : String(localized: "profile.follow"))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minWidth: 90)
            .background(vm.user?.isFollowing == true ? Color.primary.opacity(0.1) : Color.accentColor)
            .foregroundStyle(vm.user?.isFollowing == true ? Color.primary : Color.white)
            .clipShape(Capsule())
        }
        .disabled(vm.isTogglingFollow)
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(1)
    }

    private func statChip(value: String, label: String) -> some View {
        HStack(spacing: 3) {
            Text(value).font(.caption.weight(.bold)).foregroundStyle(.primary)
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Capsule().fill(Color.secondary.opacity(0.12)))
    }

    private var tabBar: some View {
        HStack(spacing: 0) {
            ForEach(availableTabs, id: \.self) { tab in
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { selectedTab = tab }
                } label: {
                    VStack(spacing: 6) {
                        HStack(spacing: 5) {
                            IconView(tab.icon).font(.caption)
                            Text(tab.title).font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(selectedTab == tab ? Color.primary : .secondary)
                        Rectangle()
                            .fill(selectedTab == tab ? Color.primary : Color.clear)
                            .frame(height: 2)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
            }
        }
    }
}

import SwiftUI

struct ProfileSocialView: View {
    @ObservedObject var vm: ProfileViewModel
    let userId: Int
    var topContent: AnyView?
    /// On the full-screen page: rows that scroll with it instead of a list.
    var isFullScreen = false

    @ObservedObject private var providerManager = ProviderManager.shared
    @State private var selectedSocial: ProfileViewModel.SocialType = .followers
    @State private var targetUserId: Int?
    @State private var targetUsername: String?

    private var isMAL: Bool { providerManager.primary?.providerType == .mal }

    private var users: [UserProfile] { selectedSocial == .followers ? vm.followers : vm.following }
    private var hasNext: Bool { selectedSocial == .followers ? vm.hasNextFollowersPage : vm.hasNextFollowingPage }

    private var emptyText: String {
        if isMAL { return String(localized: "profile.no_friends_yet") }
        return selectedSocial == .followers ? String(localized: "profile.no_followers_yet") : String(localized: "profile.not_following_anyone_yet")
    }

    var body: some View {
        Group {
            #if !os(tvOS)
            if isFullScreen { fullScreenContent } else { list }
            #else
            list
            #endif
        }
        .task { await vm.loadSocial(userId: userId, type: selectedSocial) }
        .adaptiveSheet(item: $targetUserId) { uid in
            ProfileView(userId: uid, username: targetUsername ?? String(localized: "common.profile"), avatarURL: nil)
        }
    }

    #if !os(tvOS)
    private var fullScreenContent: some View {
        LazyVStack(alignment: .leading, spacing: 18) {
            if !isMAL {
                FullScreenSubTabs(options: [(id: ProfileViewModel.SocialType.followers, title: String(localized: "profile.followers")),
                                            (id: .following, title: String(localized: "common.following"))],
                                  selection: selectedSocial) { type in
                    selectedSocial = type
                    Task { await vm.loadSocial(userId: userId, type: type) }
                }
            }
            if vm.isLoadingSocial && users.isEmpty {
                ProgressView().frame(maxWidth: .infinity, minHeight: 180)
            } else if users.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("profile.no_users").font(.system(size: 22, weight: .heavy))
                    Text(emptyText).font(.system(size: 15, weight: .medium)).foregroundStyle(.white.opacity(0.75))
                }
                .padding(.top, 8)
            } else {
                ForEach(users) { userRow($0) }
                if hasNext { loadMoreButton }
            }
        }
        .padding(.horizontal, FullScreenMetrics.margin)
    }
    #endif

    private func userRow(_ user: UserProfile) -> some View {
        Button {
            guard !isMAL else { return }
            targetUsername = user.name
            targetUserId = user.id
        } label: {
            HStack(spacing: 12) {
                CachedAsyncImage(urlString: user.avatarURL ?? "")
                    .frame(width: isFullScreen ? 56 : 44, height: isFullScreen ? 56 : 44)
                    .clipShape(Circle())
                Text(user.name)
                    .font(isFullScreen ? .system(size: 19, weight: .bold) : .subheadline.weight(.semibold))
                Spacer()
                if !isMAL {
                    IconView("chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isMAL)
    }

    private var loadMoreButton: some View {
        Button {
            Task { await vm.loadSocial(userId: userId, type: selectedSocial, loadMore: true) }
        } label: {
            HStack {
                Spacer()
                if vm.isLoadingSocial {
                    ProgressView().controlSize(.small)
                } else {
                    Text("profile.load_more").font(.subheadline.weight(.medium))
                }
                Spacer()
            }
        }
    }

    private var list: some View {
        List {
            if let topContent {
                topContent
                    .listRowInsets(EdgeInsets())
                    #if !os(tvOS)
                    .listRowSeparator(.hidden)
                    #endif
                    .listRowBackground(Color.clear)
            }

            if !isMAL {
                Picker("profile.social", selection: $selectedSocial) {
                    Text("profile.followers").tag(ProfileViewModel.SocialType.followers)
                    Text("common.following").tag(ProfileViewModel.SocialType.following)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 4)
                .padding(.vertical, 8)
                #if !os(tvOS)
                .listRowSeparator(.hidden)
                #endif
                .listRowBackground(Color.clear)
                .onChangeOf(selectedSocial) { newValue in
                    Task { await vm.loadSocial(userId: userId, type: newValue) }
                }
            }

            if vm.isLoadingSocial && users.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    #if !os(tvOS)
                    .listRowSeparator(.hidden)
                    #endif
                    .listRowBackground(Color.clear)
            } else if users.isEmpty {
                ContentUnavailableView {
                    Label("profile.no_users", icon: "person.2")
                } description: {
                    Text(emptyText)
                }
                #if !os(tvOS)
                .listRowSeparator(.hidden)
                #endif
                .listRowBackground(Color.clear)
            } else {
                ForEach(users) { user in
                    userRow(user)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                }

                if hasNext {
                    loadMoreButton
                    .padding(.vertical, 10)
                    .listRowBackground(Color.clear)
                }
            }
        }
        .softScrollEdges()
        .listStyle(.plain)
        .circleRefreshable { await vm.loadSocial(userId: userId, type: selectedSocial) }
    }
}

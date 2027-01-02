import AVKit
import SwiftUI

#if !os(tvOS)
private struct DownloadEpisodeItem: Identifiable {
    let id = UUID()
    let episodeNumber: Int
}
#endif

struct AniListDetailView: View {
    let mediaId: Int
    let preloadedMedia: Media?
    var resumeEpisodeNumber: Int?
    var resumeWatchedSeconds: Double?
    /// Presses Watch by itself once the page knows which episode is next.
    var startsWatching = false

    @StateObject private var vm = AniListDetailViewModel()
    @EnvironmentObject private var moduleManager: ModuleManager
    @ObservedObject private var continueWatching = ContinueWatchingManager.shared
    @ObservedObject private var auth = AniListAuthManager.shared
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @ObservedObject private var malAuth = MALAuthManager.shared
    @State private var showResetConfirmation = false
    @State private var autoPlayOnLoad = false
    @AppStorage(SyncTargets.key) private var syncTargetsRaw = ""
    /// AniList ↔ MyAnimeList mirroring — now one pair within `SyncTargets`.
    private var dualSync: Bool { SyncTargets.mirrors(.anilist, .mal, in: SyncTargets.decode(syncTargetsRaw)) }
    @State private var showLibraryEdit = false
    @State private var existingEntry: LibraryEntry?
    @State private var existingMALEntry: LibraryEntry?
    @State private var showMALEdit = false
    @State private var linkedIDs: TrackingIDs?
    /// The title's Simkl id from Simkl's id search, when no link or library entry gave one.
    @State private var lookedUpSimklID: Int?
    @State private var showTrackingLinks = false
    /// The buttons the edit, tracking-links and download sheets grow out of.
    @Namespace private var sheetZoom
    @State private var showAniListEdit = false
    @State private var existingAniListCrossEntry: LibraryEntry?
    @State private var isLoadingEntry = false
    @ObservedObject private var simklAuth = SimklAuthManager.shared
    /// The Details sheet: following, full synopsis, trailer.
    @State private var showDetailsSheet = false
    #if !os(tvOS)
    /// The title being edited on Simkl.
    @State private var simklEdit: SimklEditTarget?
    #endif
    #if !os(tvOS)
    @State private var pendingDownloadEpisodeNumber: DownloadEpisodeItem?
    @State private var isSelectionMode = false
    /// Which of the two download buttons the batch sheet grows out of.
    @State private var batchDownloadZoomID = "batchDownload"
    @State private var selectedEpisodeNumbers: Set<Int> = []
    @State private var showBatchDownloadPicker = false
    #endif
    @State private var selectedRangeIndex = 0

    /// The selected 100-episode window, clamped to what this show actually has.
    /// `selectedRangeIndex` is seeded in onAppear from a Continue Watching episode number before
    /// the episode count is known, so it can point past the end (absolute numbering, a different
    /// source). An out-of-range index made `start > end` and rendered NO episodes at all — and the
    /// range menu only appears above 100 episodes, so there was no way to get back.
    private func clampedRange(totalEpisodes: Int) -> ClosedRange<Int>? {
        guard totalEpisodes > 0 else { return nil }
        let maxRange = (totalEpisodes - 1) / 100
        let rangeIdx = min(max(selectedRangeIndex, 0), maxRange)
        let start = rangeIdx * 100 + 1
        let end = min((rangeIdx + 1) * 100, totalEpisodes)
        return start <= end ? start...end : nil
    }
    @State private var isReversed = false
    @State private var selectedTab = 0
    @State private var sequelMediaId: Int?
    @State private var watchOrder: [TVDBMappingService.AniraMediaEntry] = []
    @State private var leadingInset: CGFloat = 0
    @AppStorage(DetailLayoutSetting.cinematicKey) private var cinematicLayout = true
    @AppStorage(DetailLayoutSetting.fullScreenKey) private var fullScreenLayout = true
    @AppStorage(DetailLayoutSetting.fullScreenWideKey) private var fullScreenWide = false

    /// The full-window artwork layout, on an iPad or a Mac.
    private var usesCinematicLayout: Bool {
        DetailLayoutSetting.usesCinematic(enabled: cinematicLayout && !fullScreenWide, horizontalSizeClass: horizontalSizeClass)
    }

    private var usesFullScreen: Bool {
        DetailLayoutSetting.usesFullScreen(enabled: fullScreenLayout, wide: fullScreenWide, horizontalSizeClass: horizontalSizeClass)
    }

    private var platformBackground: Color {
        #if os(iOS)
        Color(UIColor.systemBackground)
        #elseif os(tvOS)
        Color.clear
        #else
        Color(NSColor.windowBackgroundColor)
        #endif
    }

    init(mediaId: Int, preloadedMedia: Media? = nil, resumeEpisodeNumber: Int? = nil, resumeWatchedSeconds: Double? = nil,
         startsWatching: Bool = false) {
        self.startsWatching = startsWatching
        self.mediaId = mediaId
        self.preloadedMedia = preloadedMedia
        self.resumeEpisodeNumber = resumeEpisodeNumber
        self.resumeWatchedSeconds = resumeWatchedSeconds
    }

    private var activeProvider: any MediaProvider {
        vm.media?.provider == .mal ? MALProvider.shared : AniListProvider.shared
    }

    private var malMediaId: Int? {
        guard let media = vm.media, media.provider == .anilist else { return nil }
        return linkedIDs?.mal ?? media.idMal
    }

    /// The AniList id for a MAL-provider media (from the reverse mapping cache).
    private var anilistMediaId: Int? {
        guard let media = vm.media, media.provider == .mal else { return nil }
        return linkedIDs?.anilist ?? IDMappingService.shared.cachedAnilistId(forMALId: media.id)
    }

    /// This page's id on each tracker, with the user's tracking links applied.
    private var pageAniListID: Int? { vm.media?.provider == .mal ? anilistMediaId : vm.media?.id }
    private var pageMALID: Int? { vm.media?.provider == .mal ? vm.media?.id : malMediaId }
    private var pageSimklID: Int? {
        linkedIDs?.simkl
            ?? SimklLibraryService.shared.cachedEntry(malId: pageMALID, anilistId: pageAniListID)
                .flatMap(SimklLibraryService.simklID(of:))
            ?? lookedUpSimklID
            ?? SimklCatalog.cachedAnimeSimklID(mal: pageMALID, anilist: pageAniListID)
    }

    #if !os(tvOS)
    private var simklEditTarget: SimklEditTarget? {
        guard let media = vm.media else { return nil }
        return SimklEditTarget(media: media, mal: pageMALID, anilist: pageAniListID, simkl: pageSimklID)
    }

    @ViewBuilder private var simklEditButton: some View {
        if simklAuth.isLoggedIn, let target = simklEditTarget {
            Button { simklEdit = target } label: { Label("detail.edit_on_simkl", icon: "pencil") }
        }
    }
    #endif

    /// The other services' ids for this page, with the user's tracking links applied.
    private func reloadLinkedIDs() async {
        guard let media = vm.media else { return }
        linkedIDs = media.provider == .mal
            ? await TrackingLinkResolver.resolve(
                aniListID: IDMappingService.shared.cachedAnilistId(forMALId: media.id),
                malID: media.id, moduleKey: nil)
            : await TrackingLinkResolver.resolve(aniListID: media.id, malID: media.idMal, moduleKey: nil)
        if pageSimklID == nil {
            lookedUpSimklID = await SimklCatalog.animeSimklID(mal: pageMALID, anilist: pageAniListID)
        }
    }

    /// True when viewing a MAL item while AniList is signed in and its AniList id
    /// is known — enables the reverse "Edit on AniList" cross-add.
    private var isReverseDualAvailable: Bool {
        vm.media?.provider == .mal && auth.isLoggedIn && anilistMediaId != nil
    }

    private var isDualAvailable: Bool {
        auth.isLoggedIn && malAuth.isLoggedIn && malMediaId != nil
    }

    @ViewBuilder private var loadedContent: some View {
        if let media = vm.media {
            #if !os(tvOS)
            if usesCinematicLayout {
                cinematicContent(media: media)
                    // Out here, not on the dark page, so the sheet keeps the app's own look.
                    .adaptiveSheet(isPresented: $showDetailsSheet) {
                        MediaDetailsSheet(aniListID: pageAniListID, synopsis: media.plainDescription ?? "")
                    }
            } else if usesFullScreen {
                fullScreenContent(media: media)
            } else {
                content(media: media)
            }
            #else
            content(media: media)
            #endif
        } else if vm.isLoading {
            #if !os(tvOS)
            if usesFullScreen {
                FullScreenDetailSkeleton()
            } else if usesCinematicLayout {
                CinematicDetailSkeleton(leadingInset: leadingInset)
            } else {
                loadingSkeletonView
            }
            #else
            loadingSkeletonView
            #endif
        } else if let error = vm.error {
            ContentUnavailableView(
                "common.couldnt_load",
                systemImage: "wifi.slash",
                description: Text(error)
            )
            .fullScreenState()
        }
    }

    private var navBase: AnyView {
        AnyView(loadedContent
        .onAppear {
            #if os(iOS)
            PlayerPresenter.shared.resetToAppOrientation()
            #endif
            isReversed = EpisodeSortManager.shared.isReversed(for: "anilist_\(mediaId)")
        }
        .onChangeOf(isReversed) { newValue in
            EpisodeSortManager.shared.setReversed(newValue, for: "anilist_\(mediaId)")
        }
        .frame(maxWidth: .infinity)
        .appTint())
    }

    private var navTitled: AnyView {
        AnyView(navBase
        #if os(iOS)
        // The full-screen page needs to know how wide the sidebar is.
        .ignoresSafeArea(edges: DetailLayoutSetting.usesCinematic(enabled: usesFullScreen, horizontalSizeClass: horizontalSizeClass) ? [] : [.top, .leading])
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackgroundHidden()
        #endif
        .scrollAwareNavTitle(vm.media?.title.displayTitle ?? ""))
    }

    #if !os(tvOS)
    @ViewBuilder private var editToolbarButton: some View {
        if isReverseDualAvailable {
            Menu {
                Button {
                    Task {
                        isLoadingEntry = true
                        existingEntry = try? await activeProvider.fetchEntry(mediaId: mediaId)
                        isLoadingEntry = false
                        showLibraryEdit = true
                    }
                } label: { Label("detail.edit_on_myanimelist", icon: "pencil") }
                Button {
                    Task {
                        isLoadingEntry = true
                        if let aniId = anilistMediaId {
                            existingAniListCrossEntry = try? await AniListProvider.shared.fetchEntry(mediaId: aniId)
                        }
                        isLoadingEntry = false
                        showAniListEdit = true
                    }
                } label: { Label("detail.edit_on_anilist", icon: "pencil") }
                simklEditButton
                Button { showTrackingLinks = true } label: {
                    Label("detail.tracking_links", icon: "link")
                }
            } label: {
                if isLoadingEntry {
                    ProgressView().scaleEffect(0.8)
                } else {
                    IconView("pencil.circle")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(.primary)
                }
            }
            .disabled(isLoadingEntry)
        } else if isDualAvailable && !dualSync {
            Menu {
                Button {
                    Task {
                        isLoadingEntry = true
                        existingEntry = try? await AniListProvider.shared.fetchEntry(mediaId: mediaId)
                        isLoadingEntry = false
                        showLibraryEdit = true
                    }
                } label: { Label("detail.edit_on_anilist", icon: "pencil") }
                Button {
                    Task {
                        isLoadingEntry = true
                        if let idMal = malMediaId {
                            existingMALEntry = try? await MALProvider.shared.fetchEntry(mediaId: idMal)
                        }
                        isLoadingEntry = false
                        showMALEdit = true
                    }
                } label: { Label("detail.edit_on_myanimelist", icon: "pencil") }
                simklEditButton
                Button { showTrackingLinks = true } label: {
                    Label("detail.tracking_links", icon: "link")
                }
            } label: {
                if isLoadingEntry {
                    ProgressView().scaleEffect(0.8)
                } else {
                    IconView("pencil.circle")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(.primary)
                }
            }
            .disabled(isLoadingEntry)
        } else if auth.isLoggedIn || malAuth.isLoggedIn {
            Menu {
                Button {
                    Task {
                        isLoadingEntry = true
                        existingEntry = try? await activeProvider.fetchEntry(mediaId: mediaId)
                        if isDualAvailable && dualSync, let idMal = malMediaId {
                            existingMALEntry = try? await MALProvider.shared.fetchEntry(mediaId: idMal)
                        }
                        isLoadingEntry = false
                        showLibraryEdit = true
                    }
                } label: { Label("detail.edit_library_entry", icon: "pencil") }
                simklEditButton
                Button { showTrackingLinks = true } label: {
                    Label("detail.tracking_links", icon: "link")
                }
            } label: {
                if isLoadingEntry {
                    ProgressView().scaleEffect(0.8)
                } else {
                    IconView("pencil.circle")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(.primary)
                }
            }
            .disabled(isLoadingEntry)
        } else if simklAuth.isLoggedIn {
            Menu {
                simklEditButton
                Button { showTrackingLinks = true } label: {
                    Label("detail.tracking_links", icon: "link")
                }
            } label: {
                IconView("pencil.circle")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.primary)
            }
        }
    }
    #endif

    private var navContent: AnyView {
        AnyView(navTitled
        .overlay(alignment: .bottomTrailing) {
            Group {
                #if !os(tvOS)
                // The full-screen page has Download right above its row of episodes.
                if isSelectionMode && !usesFullScreen {
                    FloatingDownloadButton(count: selectedEpisodeNumbers.count) {
                        batchDownloadZoomID = "batchDownloadFloating"
                        showBatchDownloadPicker = true
                    }
                    // No corner clip: it would cut the count badge sitting off the circle's edge.
                    .zoomSource("batchDownloadFloating", in: sheetZoom)
                    .transition(.scale.combined(with: .opacity))
                } else {
                    // On a Mac, Save sits in the window's toolbar; the cinematic page has it
                    // beside Play.
                    #if os(iOS)
                    if !usesCinematicLayout && !usesFullScreen {
                        BookmarkButton(media: vm.media)
                    }
                    #endif
                }
                #elseif !os(macOS)
                BookmarkButton(media: vm.media)
                #endif
            }
            #if os(iOS)
            // Placed like Home's calendar button: centred over the tab bar's search button.
            .padding(.trailing, 26)
            .padding(.bottom, 12)
            #else
            .padding(.trailing, 16)
            .padding(.bottom, 24)
            #endif
            #if !os(tvOS)
            .animation(.spring(response: 0.35, dampingFraction: 0.8), value: isSelectionMode)
            #endif
        }
        #if os(iOS)
        .toolbarZoomSource("edit", in: sheetZoom, placement: .topBarTrailing) { editToolbarButton }
        .toolbar {
            // The site of the module this show was last watched with, and its trackers' pages.
            ToolbarItem(placement: .topBarTrailing) {
                if let media = vm.media {
                    let cw = continueWatchingItem(for: media)
                    ModuleWebsiteButton(href: cw?.detailHref, moduleId: cw?.moduleId,
                                        trackers: TrackerWebLinks.links(anilist: pageAniListID, mal: pageMALID,
                                                                        simkl: pageSimklID),
                                        mediaId: media.id)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if usesFullScreen { BookmarkButton(media: vm.media, style: .toolbar) }
            }
        }
        .modifier(DarkBars(isActive: usesFullScreen && (vm.media != nil || vm.isLoading)))
        .adaptiveSheet(item: $simklEdit) { target in
            SimklAnimeEditSheet(target: target)
                .zoomingOut(of: "edit", in: sheetZoom)
        }
        #elseif os(macOS)
        .modifier(DarkBars(isActive: usesFullScreen))
        // On a Mac these sit in the window's toolbar: a button floating over the episode list
        // covered the play buttons under the pointer.
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if let media = vm.media {
                    let cw = continueWatchingItem(for: media)
                    ModuleWebsiteButton(href: cw?.detailHref, moduleId: cw?.moduleId,
                                        trackers: TrackerWebLinks.links(anilist: pageAniListID, mal: pageMALID,
                                                                        simkl: pageSimklID),
                                        mediaId: media.id)
                }
                editToolbarButton
                BookmarkButton(media: vm.media, style: .toolbar)
            }
        }
        .adaptiveSheet(item: $simklEdit) { target in
            SimklAnimeEditSheet(target: target)
        }
        #endif
        .navigationDestinationCompat(item: $sequelMediaId) { id in
            AniListDetailView(mediaId: id)
        })
    }

    var body: some View {
        navContent
        .observeSafeAreaLeading($leadingInset)
        .task(id: vm.media?.id) { await reloadLinkedIDs() }
        .task(id: mediaId) {
            watchOrder = await TVDBMappingService.shared.fetchWatchOrder(id: mediaId)
        }
        .task {
            #if !os(tvOS)
            if moduleManager.activeModule?.hasChapters == true,
               let anime = AnimeModulePreference.pick(active: moduleManager.activeModule, modules: moduleManager.modules) {
                _ = await moduleManager.selectAndAwaitReady(anime)
            }
            #endif
            vm.resumeWatchedSeconds = resumeWatchedSeconds
            await vm.load(id: mediaId, preloaded: preloadedMedia)
            
            if let resumeNum = resumeEpisodeNumber {
                selectedRangeIndex = (resumeNum - 1) / 100
            } else if let media = vm.media {
                let searchTitle = media.title.searchTitle
                let displayTitle = media.title.displayTitle
                let mediaId = media.id
                let currentEp = continueWatching.items.first(where: { CW in
                    CW.aniListID == mediaId || CW.mediaTitle == searchTitle || CW.mediaTitle == displayTitle
                })?.episodeNumber ?? 1
                selectedRangeIndex = (currentEp - 1) / 100
            }
            if auth.isLoggedIn || malAuth.isLoggedIn {
                existingEntry = try? await activeProvider.fetchEntry(mediaId: mediaId)
            }
            // Once: the page appears again when the player closes. Left meanwhile, it stays quiet.
            if startsWatching, !autoPlayOnLoad, !Task.isCancelled, let media = vm.media, (media.airedOrAnnouncedEpisodes ?? 0) > 0 {
                autoPlayOnLoad = true
                watch(media)
            }
            if malAuth.isLoggedIn, let idMal = vm.media?.idMal, vm.media?.provider == .anilist {
                existingMALEntry = try? await MALProvider.shared.fetchEntry(mediaId: idMal)
            }
            if auth.isLoggedIn, vm.media?.provider == .mal, let malId = vm.media?.id {
                _ = await IDMappingService.shared.anilistId(forMALId: malId)
                if let aniId = anilistMediaId {
                    existingAniListCrossEntry = try? await AniListProvider.shared.fetchEntry(mediaId: aniId)
                }
            }

            if let media = vm.media {
                let avail = media.nextAiringEpisode.map { $0.episode - 1 } ?? 0
                if avail > 0 {
                    ContinueWatchingManager.shared.notifyNewEpisodesAvailable(
                        aniListID: media.id,
                        moduleId: nil,
                        mediaTitle: media.title.displayTitle,
                        availableEpisodes: avail,
                        imageUrl: media.coverImage.best,
                        totalEpisodes: media.episodes,
                        isAiring: media.status == "RELEASING",
                        detailHref: nil
                    )
                }
            }
        }
        .onChangeOf(vm.media?.id) { _ in
            guard !autoPlayOnLoad, let resumeEpNum = resumeEpisodeNumber else { return }
            guard vm.media?.episodes != nil else { return }
            autoPlayOnLoad = true
            vm.watchEpisode(resumeEpNum)
        }
        .adaptiveSheet(isPresented: $vm.showStreamPicker, onDismiss: {
            if let stream = vm.pendingModuleStream {
                vm.pendingModuleStream = nil
                let s = stream
                let href = vm.pendingModuleStreamEpisodeHref
                vm.pendingModuleStreamEpisodeHref = nil
                let actualHref = vm.pendingModuleStreamActualHref
                vm.pendingModuleStreamActualHref = nil
                let avail = vm.pendingModuleStreamAvailableCount
                vm.pendingModuleStreamAvailableCount = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + streamSelectionDelay) { vm.selectStream(s, searchResultHref: href, episodeActualHref: actualHref, availableEpisodes: avail, onSequelAdvanced: { nav in if case .aniListID(let id) = nav { sequelMediaId = id } }) }
            } else if !vm.showFinalStreamPicker {
                vm.dismissModulePicker()
            }
        }, content: {
            if let media = vm.media, let ep = vm.selectedEpisodeNumber {
                ModuleStreamPickerView(
                    mediaId: media.id,
                    animeTitle: media.title.searchTitle,
                    episodeNumber: ep,
                    seanimeMedia: SeanimeSearchMedia(media: media),
                    picksByHand: vm.picksByHand,
                    onDismiss: { vm.showStreamPicker = false },
                    onStreamsLoaded: { streams, selectedStream, showHref, availableCount, episodeHref in
                        vm.onStreamsLoaded(streams, selectedStream: selectedStream, episodeHref: showHref, availableCount: availableCount, actualEpisodeHref: episodeHref)
                    }
                )
                .environmentObject(moduleManager)
            }
        })
        .adaptiveSheet(isPresented: $vm.showFinalStreamPicker, onDismiss: {
            if let stream = vm.pendingFinalStream {
                vm.pendingFinalStream = nil
                let s = stream
                let href = vm.pendingFinalStreamEpisodeHref
                vm.pendingFinalStreamEpisodeHref = nil
                let actualHref = vm.pendingFinalStreamActualHref
                vm.pendingFinalStreamActualHref = nil
                let avail = vm.pendingFinalStreamAvailableCount
                vm.pendingFinalStreamAvailableCount = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + streamSelectionDelay) { vm.selectStream(s, searchResultHref: href, episodeActualHref: actualHref, availableEpisodes: avail, onSequelAdvanced: { nav in if case .aniListID(let id) = nav { sequelMediaId = id } }) }
            } else {
                vm.dismissFinalPicker()
            }
        }, content: {
            AniListStreamResultSheet(
                episodeNumber: vm.selectedEpisodeNumber ?? 0,
                streams: vm.pendingStreams,
                onDismiss: { vm.showFinalStreamPicker = false },
                onSelect: { stream in
                    vm.pendingFinalStream = stream
                    vm.showFinalStreamPicker = false
                }
            )
        })
        #if !os(tvOS)
        .adaptiveSheet(item: $pendingDownloadEpisodeNumber) { item in
            if let media = vm.media {
                ModuleStreamPickerView(
                    mediaId: media.id,
                    animeTitle: media.title.searchTitle,
                    episodeNumber: item.episodeNumber,
                    seanimeMedia: SeanimeSearchMedia(media: media),
                    isDownload: true,
                    onDismiss: { pendingDownloadEpisodeNumber = nil },
                    onStreamsLoaded: { streams, selected, showHref, _, _ in
                        guard let stream = selected ?? streams.first else { return }
                        // The module's page of the show: a download from here goes on from that
                        // (see `DetailView.onlineNextLoader`).
                        vm.pendingDownloadEpisode = (EpisodeLink(number: Double(item.episodeNumber), href: showHref ?? ""), item.episodeNumber)
                        vm.pendingDownloadMedia = media
                        vm.pendingDownloadModule = moduleManager.activeModule
                        vm.downloadWithSelectedStream(stream)
                    }
                )
                .environmentObject(moduleManager)
            }
        }
        .adaptiveSheet(isPresented: $showBatchDownloadPicker) {
            if let media = vm.media {
                BatchDownloadModulePickerView(
                    mediaId: media.id,
                    animeTitle: media.title.searchTitle,
                    episodeNumbers: Array(selectedEpisodeNumbers).sorted(),
                    imageUrl: media.coverImage.best ?? "",
                    onDismiss: {
                        showBatchDownloadPicker = false
                        isSelectionMode = false
                        selectedEpisodeNumbers.removeAll()
                    }
                )
                .environmentObject(moduleManager)
                .zoomingOut(of: batchDownloadZoomID, in: sheetZoom)
            }
        }
        #endif
        .adaptiveSheet(isPresented: $showTrackingLinks) {
            if let media = vm.media {
                TrackingLinksView(
                    page: media.provider == .mal
                        ? .mal(id: media.id, title: media.title.displayTitle, aniListID: anilistMediaId)
                        : .anilist(id: media.id, title: media.title.displayTitle, idMal: media.idMal),
                    initialSide: media.provider == .mal ? .anilist : .mal,
                    onChange: { Task { await reloadLinkedIDs() } })
                .zoomingOut(of: "edit", in: sheetZoom, fromToolbar: true)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AniListEntryExtrasChange.notification)) { note in
            guard let change = note.object as? AniListEntryExtrasChange else { return }
            existingEntry = change.apply(to: existingEntry)
            existingAniListCrossEntry = change.apply(to: existingAniListCrossEntry)
        }
        .adaptiveSheet(isPresented: $showLibraryEdit) {
            if let media = vm.media {
                let shouldSyncMAL = isDualAvailable && dualSync
                LibraryEntryEditSheet(
                    entry: existingEntry,
                    media: media,
                    onSave: { status, progress, score in
                        handleLibraryEdit(media: media, status: status, progress: progress, score: score, alsoUpdateMAL: shouldSyncMAL)
                    },
                    onDelete: existingEntry != nil ? {
                        guard let entryId = existingEntry?.id else { return }
                        let provider = activeProvider
                        existingEntry = nil
                        Task { try? await provider.deleteEntry(entryId: entryId) }
                        if shouldSyncMAL, let idMal = malMediaId {
                            existingMALEntry = nil
                            Task { try? await MALProvider.shared.deleteEntry(entryId: idMal) }
                        }
                        let editedOn: LibrarySide = provider.providerType == .mal ? .mal : .anilist
                        Task {
                            await SimklEditMirror.delete(
                                malId: editedOn == .mal ? media.id : malMediaId,
                                anilistId: editedOn == .anilist ? media.id : anilistMediaId,
                                simklId: linkedIDs?.simkl, editedOn: editedOn)
                        }
                    } : nil
                )
                #if os(iOS)
                .adaptivePresentationDetents([.medium, .large])

                #else

                .macSheetFrame()

                #endif
                .zoomingOut(of: "edit", in: sheetZoom, fromToolbar: true)
            }
        }
        .adaptiveSheet(isPresented: $showMALEdit) {
            if let media = vm.media, let idMal = malMediaId {
                let malMedia = Media(
                    id: idMal, idMal: idMal, provider: .mal,
                    title: media.title, coverImage: media.coverImage,
                    bannerImage: nil, description: nil, episodes: media.episodes,
                    status: nil, averageScore: nil, genres: nil,
                    season: nil, seasonYear: nil, nextAiringEpisode: nil,
                    relations: nil, type: nil, format: nil
                )
                LibraryEntryEditSheet(
                    entry: existingMALEntry,
                    media: malMedia,
                    onSave: { status, progress, score in
                        if var updated = existingMALEntry {
                            updated.status = status
                            updated.progress = progress
                            updated.score = score
                            existingMALEntry = updated
                        }
                        Task {
                            try? await MALProvider.shared.updateEntry(mediaId: idMal, status: status, progress: progress, score: score)
                            await SimklEditMirror.edit(
                                malId: idMal, anilistId: media.provider == .anilist ? media.id : anilistMediaId,
                                simklId: linkedIDs?.simkl, editedOn: .mal, status: status, progress: progress, score: score,
                                format: .point10, title: media.title.displayTitle)
                        }
                    },
                    onDelete: existingMALEntry != nil ? {
                        existingMALEntry = nil
                        Task {
                            try? await MALProvider.shared.deleteEntry(entryId: idMal)
                            await SimklEditMirror.delete(
                                malId: idMal, anilistId: media.provider == .anilist ? media.id : anilistMediaId,
                                simklId: linkedIDs?.simkl, editedOn: .mal)
                        }
                    } : nil
                )
                #if os(iOS)
                .adaptivePresentationDetents([.medium, .large])
                #else
                .macSheetFrame()
                #endif
                .zoomingOut(of: "edit", in: sheetZoom, fromToolbar: true)
            }
        }
        .adaptiveSheet(isPresented: $showAniListEdit) {
            if let media = vm.media, let aniId = anilistMediaId {
                let aniMedia = Media(
                    id: aniId, idMal: media.id, provider: .anilist,
                    title: media.title, coverImage: media.coverImage,
                    bannerImage: nil, description: nil, episodes: media.episodes,
                    status: nil, averageScore: nil, genres: nil,
                    season: nil, seasonYear: nil, nextAiringEpisode: nil,
                    relations: nil, type: nil, format: nil
                )
                LibraryEntryEditSheet(
                    entry: existingAniListCrossEntry,
                    media: aniMedia,
                    onSave: { status, progress, score in
                        if var updated = existingAniListCrossEntry {
                            updated.status = status
                            updated.progress = progress
                            updated.score = score
                            existingAniListCrossEntry = updated
                        }
                        Task { try? await AniListProvider.shared.updateEntry(mediaId: aniId, status: status, progress: progress, score: score) }
                    },
                    onDelete: existingAniListCrossEntry != nil ? {
                        guard let entryId = existingAniListCrossEntry?.id else { return }
                        existingAniListCrossEntry = nil
                        Task { try? await AniListProvider.shared.deleteEntry(entryId: entryId) }
                    } : nil
                )
                #if os(iOS)
                .adaptivePresentationDetents([.medium, .large])
                #else
                .macSheetFrame()
                #endif
                .zoomingOut(of: "edit", in: sheetZoom, fromToolbar: true)
            }
        }
    }

    private func handleLibraryEdit(media: Media, status: MediaListStatus, progress: Int, score: Double, alsoUpdateMAL: Bool = false) {
        if var updated = existingEntry {
            updated.status = status
            updated.progress = progress
            updated.score = score
            existingEntry = updated
        }
        if status == .completed {
            ContinueWatchingManager.shared.markCompleted(
                aniListID: media.id, mediaTitle: media.title.searchTitle, episodes: max(progress, media.episodes ?? 0)
            )
        } else if progress > 0 {
            ContinueWatchingManager.shared.markWatched(
                upThrough: progress,
                aniListID: media.id,
                moduleId: nil,
                mediaTitle: media.title.displayTitle,
                imageUrl: media.coverImage.best,
                totalEpisodes: media.episodes,
                availableEpisodes: nil,
                detailHref: nil
            )
        }
        let provider = activeProvider
        Task {
            try? await provider.updateEntry(mediaId: media.id, status: status, progress: progress, score: score)
            if alsoUpdateMAL, let idMal = malMediaId {
                if var updated = existingMALEntry {
                    updated.status = status
                    updated.progress = progress
                    updated.score = score
                    existingMALEntry = updated
                }
                try? await MALProvider.shared.updateEntry(mediaId: idMal, status: status, progress: progress, score: score)
            }
            let editedOn: LibrarySide = provider.providerType == .mal ? .mal : .anilist
            await SimklEditMirror.edit(
                malId: editedOn == .mal ? media.id : malMediaId,
                anilistId: editedOn == .anilist ? media.id : anilistMediaId,
                simklId: linkedIDs?.simkl,
                editedOn: editedOn, status: status, progress: progress, score: score,
                format: editedOn == .anilist ? AniListAuthManager.shared.scoreFormat : .point10,
                title: media.title.displayTitle)
        }
    }

    // MARK: - Loading skeleton
    @ViewBuilder
    private var loadingSkeletonView: some View {
        #if os(iOS)
        let isIPad = UIDevice.current.userInterfaceIdiom == .pad
        #else
        let isIPad = false
        #endif
        let baseHeight: CGFloat = isIPad ? 500 : 420

        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .bottom) {
                    Rectangle()
                        .fill(Color.secondary.opacity(0.35))
                        .frame(height: baseHeight)
                        .shimmer()

                    CurvedGradientShadow(height: 350, color: platformBackground, style: .subtle)

                    HStack(alignment: .bottom, spacing: 14) {
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color.secondary.opacity(0.35))
                            .frame(width: 110, height: 165)
                            .shadow(color: .black.opacity(0.3), radius: 14, y: 6)

                        VStack(alignment: .leading, spacing: 8) {
                            RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.4)).frame(height: 20).frame(maxWidth: 180)
                            HStack(spacing: 8) {
                                Capsule().fill(Color.secondary.opacity(0.35)).frame(width: 54, height: 18)
                                Capsule().fill(Color.secondary.opacity(0.35)).frame(width: 66, height: 18)
                                Capsule().fill(Color.secondary.opacity(0.35)).frame(width: 40, height: 18)
                            }
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.leading, leadingInset)
                    .padding(.bottom, 20)
                    .shimmer()
                }
                .frame(height: baseHeight)

                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        ForEach([70, 82, 52, 65, 56] as [CGFloat], id: \.self) { w in
                            Capsule().fill(Color.secondary.opacity(0.35)).frame(width: w, height: 24)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .shimmer()

                    VStack(alignment: .leading, spacing: 10) {
                        RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.35)).frame(width: 88, height: 20)
                        RoundedRectangle(cornerRadius: 3).fill(Color.secondary.opacity(0.35)).frame(height: 13).frame(maxWidth: .infinity)
                        RoundedRectangle(cornerRadius: 3).fill(Color.secondary.opacity(0.35)).frame(height: 13).frame(maxWidth: .infinity)
                        RoundedRectangle(cornerRadius: 3).fill(Color.secondary.opacity(0.35)).frame(height: 13).frame(maxWidth: 240)
                        RoundedRectangle(cornerRadius: 3).fill(Color.secondary.opacity(0.3)).frame(height: 13).frame(maxWidth: 160)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 16)
                    .shimmer()

                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 8) {
                            RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.35)).frame(width: 96, height: 20)
                            Capsule().fill(Color.secondary.opacity(0.35)).frame(width: 28, height: 20)
                            Spacer()
                            Circle().fill(Color.secondary.opacity(0.3)).frame(width: 42, height: 42)
                        }
                        .padding(.bottom, 12)

                        ForEach(0..<8, id: \.self) { _ in
                            HStack(spacing: 14) {
                                RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.35)).frame(width: 100, height: 56)
                                VStack(alignment: .leading, spacing: 7) {
                                    RoundedRectangle(cornerRadius: 3).fill(Color.secondary.opacity(0.35)).frame(height: 13).frame(maxWidth: 190)
                                    RoundedRectangle(cornerRadius: 3).fill(Color.secondary.opacity(0.3)).frame(height: 11).frame(maxWidth: 110)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 10)
                            Divider()
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 20)
                    .shimmer()
                }
                .padding(.leading, leadingInset)
            }
            .padding(.bottom, 30)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .softScrollEdges([.bottom, .leading, .trailing])
        .hideScrollEdgeEffect(.top)
        .ignoresSafeArea(edges: [.top, .leading])
        .frame(maxWidth: .infinity)
    }

    // MARK: - Content
    @ViewBuilder
    private func content(media: Media) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                heroSection(media: media)
                    .frame(maxWidth: .infinity)

                VStack(alignment: .leading, spacing: 0) {
                    metadataSection(media: media)
                        .frame(maxWidth: .infinity)
                    if let desc = media.plainDescription, !desc.isEmpty {
                        SynopsisSection(text: desc, onMore: { showDetailsSheet = true })
                            .padding(.top, 16)
                            .adaptiveSheet(isPresented: $showDetailsSheet) {
                                MediaDetailsSheet(aniListID: pageAniListID, synopsis: desc)
                            }
                    }

                    #if !os(tvOS)
                    HStack(spacing: 10) {
                        watchButton(media: media)

                        if !isSingleEpisode(media) {
                        Button {
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                                selectedTab = selectedTab == 0 ? 1 : 0
                            }
                        } label: {
                            IconView(selectedTab == 0 ? "person.3.fill" : "list.bullet")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(selectedTab == 1 ? platformBackground : .primary)
                                .frame(width: 46, height: 46)
                                .background(
                                    selectedTab == 1
                                        ? Color.primary
                                        : Color.clear,
                                    in: Circle()
                                )
                                .background(.ultraThinMaterial, in: Circle())
                                .overlay(
                                    Circle()
                                        .strokeBorder(Color.primary.opacity(0.15), lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                        .help(selectedTab == 0 ? String(localized: "detail.show_related_titles") : String(localized: "detail.show_episodes"))

                        // Picks episodes to download.
                        #if !os(tvOS)
                        if (media.episodes ?? 0) > 0 || media.status == "RELEASING" {
                            Button {
                                // A film has nothing to pick from.
                                if isSingleEpisode(media) {
                                    pendingDownloadEpisodeNumber = DownloadEpisodeItem(episodeNumber: 1)
                                    return
                                }
                                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                                    isSelectionMode.toggle()
                                    if !isSelectionMode { selectedEpisodeNumbers.removeAll() }
                                }
                            } label: {
                                IconView(isSelectionMode ? "arrow.down.circle.fill" : "arrow.down.circle")
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundStyle(isSelectionMode ? platformBackground : .primary)
                                    .frame(width: 46, height: 46)
                                    .background(
                                        isSelectionMode
                                            ? Color.primary
                                            : Color.clear,
                                        in: Circle()
                                    )
                                    .background(.ultraThinMaterial, in: Circle())
                                    .overlay(
                                        Circle()
                                            .strokeBorder(Color.primary.opacity(0.15), lineWidth: 1)
                                    )
                            }
                            .pressable()
                        }
                        #endif
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 16)
                    .padding(.bottom, 8)
                    #if os(macOS)
                    // A phone-width button stretched across a window reads as a bar, not a button.
                    .frame(maxWidth: 520, alignment: .leading)
                    #endif
                    #endif

                    #if os(tvOS)
                    tabSelector
                        .padding(.top, 8)
                    #endif
                    
                    if selectedTab == 0 && !isSingleEpisode(media) {
                        episodesSection(media: media)
                            .frame(maxWidth: .infinity)
                    } else {
                        VStack(alignment: .leading, spacing: 20) {
                            WatchOrderSection(entries: watchOrder)

                            if let relations = media.relations?.edges, !relations.isEmpty {
                                relationsSection(relations: relations)
                                    .frame(maxWidth: .infinity)
                            } else if watchOrder.isEmpty {
                                VStack(spacing: 20) {
                                    IconView("link.badge.plus")
                                        .font(.system(size: 48))
                                        .foregroundStyle(.secondary.opacity(0.5))
                                    Text("detail.no_relations_found")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 60)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .padding(.leading, leadingInset)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .softScrollEdges([.bottom, .leading, .trailing])
        .hideScrollEdgeEffect(.top)
        .coordinateSpace(name: "heroScroll")
        .ignoresSafeArea(edges: [.top, .leading])
        .frame(maxWidth: .infinity)
    }

    private func continueWatchingItem(for media: Media) -> ContinueWatchingItem? {
        continueWatching.items
            .filter { $0.aniListID == media.id }
            .sorted { $0.lastWatchedAt > $1.lastWatchedAt }
            .first
    }

    /// The file on the device before a stream, as on the module's page. False when there is none.
    private func playDownload(of ep: Int, media: Media) -> Bool {
        #if os(tvOS)
        return false
        #else
        guard let downloaded = DownloadManager.shared.items.first(where: {
            $0.aniListID == media.id && $0.episodeNumber == ep && $0.state == .completed
        }) else { return false }
        DetailView.playDownloaded(downloaded)
        return true
        #endif
    }

    private func tapEpisode(_ ep: Int, media: Media) {
        if playDownload(of: ep, media: media) { return }
        let cwItem = continueWatching.items.first {
            $0.aniListID == media.id && $0.episodeNumber == ep && !$0.streamUrl.isEmpty
        }
        if let item = cwItem {
            resumeWatching(item: item)
        } else {
            vm.watchEpisode(ep)
        }
    }

    /// A film or one-off special: no one-row episode list, just the Watch button — as a Simkl
    /// movie's page has. Its menu covers what the row's did.
    private func isSingleEpisode(_ media: Media) -> Bool {
        media.airedOrAnnouncedEpisodes == 1 && media.status != "RELEASING"
    }

    /// The episode Watch plays, with where it stopped if it was started.
    private func nextToWatch(_ media: Media) -> (episode: Int, item: ContinueWatchingItem?) {
        let item = continueWatchingItem(for: media)
        let total = media.airedOrAnnouncedEpisodes ?? 0
        let next = item?.episodeNumber ?? (existingEntry?.progress ?? 0) + 1
        return (next > total && total > 0 ? 1 : next, item)
    }

    private func watch(_ media: Media) {
        let (episode, item) = nextToWatch(media)
        if playDownload(of: episode, media: media) { return }
        if let item {
            resumeWatching(item: item)
        } else {
            vm.watchEpisode(episode)
        }
    }

    @ViewBuilder
    /// - Parameter cinematic: a white capsule sized to its label, as the cinematic page has,
    ///   instead of a frosted one as wide as the row.
    private func watchButton(media: Media, cinematic: Bool = false) -> some View {
        let (nextEp, item) = nextToWatch(media)
        let total = media.airedOrAnnouncedEpisodes ?? 0
        let continuing = item.map { !$0.streamUrl.isEmpty } ?? false
        let label = isSingleEpisode(media)
            ? (media.format == "MOVIE"
                ? (continuing ? String(localized: "detail.continue_movie") : String(localized: "detail.watch_movie"))
                : (continuing ? String(localized: "shared.continue") : String(localized: "home.watch")))
            : continuing ? String(localized: "detail.continue_ep \(nextEp)") : String(localized: "detail.watch_ep \(nextEp)")
        let hasProgress = continueWatching.items.contains { $0.aniListID == media.id && $0.episodeNumber == nextEp }

        Button { watch(media) } label: {
            HStack(spacing: 10) {
                IconView("play.fill")
                    .font(.system(size: 13, weight: .bold))
                Text(label)
                    .font(.system(size: 15, weight: .bold))
            }
            .padding(.horizontal, cinematic ? 26 : 0)
            .frame(maxWidth: cinematic ? nil : .infinity)
            .watchCapsule(cinematic: cinematic)
        }
        .pressable()
        .disabled(total == 0)
        .contextMenu {
            if total > 0 {
                Button { vm.watchEpisode(nextEp, byHand: true) } label: {
                    Label("detail.change_stream", icon: "arrow.triangle.2.circlepath")
                }
                #if !os(tvOS)
                Button { pendingDownloadEpisodeNumber = DownloadEpisodeItem(episodeNumber: nextEp) } label: {
                    Label("detail.download_episode", icon: "arrow.down.circle")
                }
                #endif
                if hasProgress {
                    Divider()
                    Button(role: .destructive) {
                        ContinueWatchingManager.shared.resetEpisodeProgress(
                            aniListID: media.id, moduleId: nil, mediaTitle: media.title.searchTitle,
                            episodeNumber: nextEp)
                    } label: {
                        Label("detail.reset_progress", icon: "arrow.counterclockwise")
                    }
                }
            }
        }
    }

    private func resumeWatching(item: ContinueWatchingItem) {
        if item.streamUrl.isEmpty {
            vm.watchEpisode(item.episodeNumber)
            return
        }
        guard let stream = item.savedStream else { return }

        if let mid = item.moduleId, let module = moduleManager.modules.first(where: { $0.id == mid }) {
            moduleManager.selectModule(module)
        }

        let availableEpsCount: Int = {
            if let airing = vm.media?.nextAiringEpisode {
                return airing.episode - 1
            }
            return vm.media?.episodes ?? 0
        }()
        let availableEpisodes = availableEpsCount > 0 ? availableEpsCount : nil

        let context = PlayerContext(
            mediaTitle: item.mediaTitle,
            episodeNumber: item.episodeNumber,
            episodeTitle: item.episodeTitle,
            imageUrl: item.imageUrl,
            aniListID: item.aniListID,
            malID: vm.media?.idMal,
            moduleId: item.moduleId,
            totalEpisodes: vm.media?.episodes ?? item.totalEpisodes,
            availableEpisodes: availableEpisodes ?? item.availableEpisodes,
            isAiring: vm.media.map { $0.status == "RELEASING" } ?? item.isAiring,
            resumeFrom: item.watchedSeconds,
            detailHref: item.detailHref,
            episodeHref: item.episodeHref,
            streamTitle: item.streamTitle,
            workingDetailHref: item.detailHref,
            thumbnailUrl: item.thumbnailUrl
        )

        // Anchor on the saved episode href so multi-season flat lists advance to the right
        // season; fall back to number for items saved before episodeHref was recorded.
        var currentHref = item.episodeHref
        let onWatchNext: WatchNextLoader? = { currentEpNum in
            guard let module = ModuleManager.shared.activeModule, let href = item.detailHref else { return nil }
            let runner = ModuleJSRunner()
            try await runner.load(module: module)
            let episodes = try await runner.fetchEpisodes(url: href)
            guard !episodes.isEmpty else { return nil }
            guard let nextEp = EpisodeNavigator.next(afterHref: currentHref, orNumber: currentEpNum, in: episodes) else { return nil }
            let streams = try await runner.fetchStreams(episodeUrl: nextEp.href).sorted { $0.title < $1.title }
            guard !streams.isEmpty else { return nil }
            currentHref = nextEp.href
            // The context launched with a season-relative number; report back in the same
            // units so the display and the AniList/MAL write both stay on this season.
            let seasonOffset = await SeasonChainMapper.shared.resolveOffset(
                anchorAniListID: item.aniListID, anchorMALID: vm.media?.idMal) ?? 0
            let nextIndex = episodes.firstIndex { $0.href == nextEp.href } ?? 0
            let relative = EpisodeNavigator.seasonRelativeNumber(
                moduleNumber: Int(nextEp.number),
                index: nextIndex,
                in: episodes,
                seasonOffset: seasonOffset)
            return (streams: streams, episodeNumber: relative, episodeHref: nextEp.href)
        }

        let onExpired: StreamRefetchLoader? = { episodeNumber, episodeHref in
            guard let moduleId = item.moduleId,
                  let module = ModuleManager.shared.modules.first(where: { $0.id == moduleId }),
                  let href = item.detailHref
            else { return [] }
            let runner = ModuleJSRunner()
            try await runner.load(module: module)
            let episodes = try await runner.fetchEpisodes(url: href)
            // Anchor on the current episode's href (number repeats on flat multi-season lists),
            // so a post-advance refetch resolves the episode actually on screen.
            guard let ep = EpisodeNavigator.resolve(href: episodeHref, orNumber: episodeNumber, in: episodes) else { return [] }
            return try await runner.fetchStreams(episodeUrl: ep.href).sorted { $0.title < $1.title }
        }

        let storedStreams = item.allStreams?.compactMap { $0.asStreamResult } ?? []

        let onSequelNeeded: SequelLoader? = {
            guard
                let sequelNode = vm.media?.relations?.edges.first(where: { $0.relationType == "SEQUEL" && $0.node.type == "ANIME" })?.node,
                let module = ModuleManager.shared.activeModule
            else { return nil }
            let sequelTitle = sequelNode.title.displayTitle
            let sequelID = sequelNode.id
            return {
                let runner = ModuleJSRunner()
                try await runner.load(module: module)
                let items = try await SequelResolver.searchResults(title: sequelTitle, module: module, runner: runner)
                return (items: items, mediaID: sequelID)
            }
        }()

        PlayerPresenter.shared.presentPlayer(stream: stream, streams: storedStreams, context: context, onWatchNext: onWatchNext, onStreamExpired: onExpired, onSequelNeeded: onSequelNeeded, onSequelAdvanced: { nav in if case .aniListID(let id) = nav { sequelMediaId = id } })
    }

    // MARK: - Hero
    @ViewBuilder
    private func heroSection(media: Media) -> some View {
        #if os(iOS)
        let isIPad = UIDevice.current.userInterfaceIdiom == .pad
        #else
        let isIPad = false
        #endif
        let baseHeight: CGFloat = isIPad ? 500 : 420

        ZStack(alignment: .bottom) {
            GeometryReader { proxy in
                let scrollY = proxy.frame(in: .named("heroScroll")).minY
                // Stretch from the first point of the pull, by the whole distance: the content
                // moves down by `scrollY`, so anything less leaves a gap above the artwork.
                let isPullingDown = scrollY > 0
                let stretchAmount = isPullingDown ? scrollY : 0
                let scale = isPullingDown ? (1.0 + (stretchAmount / max(baseHeight, 1))) : 1.0

                TVDBPosterImage(media: media, type: .fanart)
                    .frame(width: proxy.size.width, height: baseHeight)
                    .clipped()
                    .scaleEffect(isPullingDown ? scale : 1.0, anchor: .bottom)
            }
            .frame(height: baseHeight)

            CurvedGradientShadow(height: 350, color: platformBackground, style: .subtle)

            HStack(alignment: .bottom, spacing: 14) {
                TVDBPosterImage(media: media)
                    .frame(width: 110, height: 165)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .glassChrome(RoundedRectangle(cornerRadius: 12), enabled: true, off: Color.clear)
                    .shadow(color: .black.opacity(0.5), radius: 14, y: 6)
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))
                    .expandablePoster {
                        TVDBPosterImage(media: media, contentMode: .fit)
                    }

                VStack(alignment: .leading, spacing: 8) {
                    Text(media.title.displayTitle)
                        .font(.title3.weight(.bold))
                        .lineLimit(3)
                        .heroTitleAnchor(in: "heroScroll")
                        .copyTitleContextMenu(media.title.displayTitle)

                    HStack(spacing: 8) {
                        if let score = media.averageScore {
                            HStack(spacing: 4) {
                                IconView("star.fill")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.primary)
                                Text("\(score)%")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.primary)
                            }
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Color.primary.opacity(0.1), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5))
                        }

                        if let status = media.statusDisplay {
                            Text(status)
                                .font(.caption2).fontWeight(.semibold)
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(Color.primary.opacity(0.1), in: Capsule())
                                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5))
                        }

                        if let year = media.seasonYear {
                            Text(String(year))
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(Color.primary.opacity(0.1), in: Capsule())
                                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5))
                        }
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.leading, leadingInset)
            .padding(.bottom, 20)
        }
    }

    // MARK: - Metadata
    @ViewBuilder
    private func metadataSection(media: Media) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let genres = media.genres, !genres.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(genres.prefix(6), id: \.self) { genre in
                            Text(genre)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .background(Color.primary.opacity(0.1), in: Capsule())
                                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5))
                        }
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
    }

    // MARK: - Episodes
    @ViewBuilder
    private func episodesSection(media: Media) -> some View {
        let totalEpisodes = episodeTotal(for: media)

        VStack(alignment: .leading, spacing: 12) {
            // Header with Episodes count and action buttons (sort, reset)
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text("common.episodes")
                            .font(.title3.weight(.bold))
                        #if !os(tvOS)
                        if !isSelectionMode {
                            Text("\(totalEpisodes)")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(platformBackground)
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(Color.primary, in: Capsule())
                        }
                        #else
                        Text("\(totalEpisodes)")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(platformBackground)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Color.primary, in: Capsule())
                        #endif
                    }
                }
                Spacer()
                
                // Sort Toggle
                Button {
                    isReversed.toggle()
                } label: {
                    IconView("arrow.up")
                        .font(.system(size: 16, weight: .bold))
                        .rotationEffect(.degrees(isReversed ? 180 : 0))
                        .animation(.spring(response: 0.35, dampingFraction: 0.7), value: isReversed)
                        .foregroundStyle(.primary)
                        .frame(width: 42, height: 42)
                        .background(.ultraThinMaterial, in: Circle())
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
                }
                .pressable()
                .help(isReversed ? String(localized: "detail.newest_episodes_first_show_oldest") : String(localized: "detail.oldest_episodes_first_show_newest"))
                .padding(.trailing, 4)

                // Reset progress button (only when not in selection mode)
                #if !os(tvOS)
                if !isSelectionMode {
                    if continueWatching.hasProgress(aniListID: media.id, moduleId: nil, mediaTitle: "") {
                        Button {
                            showResetConfirmation = true
                        } label: {
                            IconView("arrow.counterclockwise")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(.primary)
                                .frame(width: 42, height: 42)
                                .background(.ultraThinMaterial, in: Circle())
                                .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
                        }
                        .pressable()
                    }
                }
                #else
                if continueWatching.hasProgress(aniListID: media.id, moduleId: nil, mediaTitle: "") {
                    Button {
                        showResetConfirmation = true
                    } label: {
                        IconView("arrow.counterclockwise")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 42, height: 42)
                            .background(.ultraThinMaterial, in: Circle())
                            .overlay(Circle().strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
                    }
                    .pressable()
                }
                #endif
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            
            // Range Menu
            if totalEpisodes > 100 {
                HStack {
                    episodeRangeMenu(totalEpisodes: totalEpisodes)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
            }

            // Selection Bar (when selection mode is active)
            #if !os(tvOS)
            if isSelectionMode {
                selectionBar(totalEpisodes: totalEpisodes)
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            #endif

            if moduleManager.modules.isEmpty {
                HStack(spacing: 10) {
                    IconView("puzzlepiece.extension")
                        .foregroundStyle(.secondary)
                    Text("detail.install_a_module_in_the")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            } else if totalEpisodes > 0 {
                if let window = clampedRange(totalEpisodes: totalEpisodes) {
                    let range = Array(window)
                    let sortedRange = isReversed ? range.reversed() : range
                    
                    LazyVStack(spacing: 8) {
                        ForEach(sortedRange, id: \.self) { ep in
                            episodeItem(ep, media: media, totalEpisodes: totalEpisodes)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 16)
                } else {
                    Text("detail.no_episodes_in_this_range")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                }
            } else {
                Text("detail.episode_count_not_available")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 16)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 32)
        .alert("detail.reset_progress", isPresented: $showResetConfirmation) {
            Button("common.reset", role: .destructive) {
                ContinueWatchingManager.shared.resetProgress(
                    aniListID: media.id, moduleId: nil, mediaTitle: "")
            }
            Button("common.cancel", role: .cancel) {}
        } message: {
            Text("detail.this_will_clear_all_watched \(media.title.displayTitle)")
        }
    }

    /// Episodes to list: what's aired or announced, or further if the user has already watched
    /// further (a source numbering past AniList's count).
    private func episodeTotal(for media: Media) -> Int {
        let metadataTotal = media.airedOrAnnouncedEpisodes ?? 0
        let historyEp = continueWatching.items.first(where: { CW in
            CW.aniListID == media.id || CW.mediaTitle == media.title.searchTitle || CW.mediaTitle == media.title.displayTitle
        })?.episodeNumber ?? 0
        return max(metadataTotal, resumeEpisodeNumber ?? 0, historyEp)
    }

    /// Picks which hundred episodes to list, for a show with more than a hundred.
    @ViewBuilder
    private func episodeRangeMenu(totalEpisodes: Int) -> some View {
        let rangeCount = Int(ceil(Double(totalEpisodes) / 100.0))
        Menu {
            ForEach(0..<rangeCount, id: \.self) { index in
                let start = index * 100 + 1
                let end = min((index + 1) * 100, totalEpisodes)
                
                Button {
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) {
                        selectedRangeIndex = index
                    }
                } label: {
                    Text("\(start)-\(end)")
                    if selectedRangeIndex == index {
                        IconView("checkmark")
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                IconView("list.number")
                    .font(.subheadline)
                // Same clamp as the list, so the button never advertises a range
                // different from the episodes actually shown.
                let window = clampedRange(totalEpisodes: totalEpisodes)
                Text("\(window?.lowerBound ?? 1)-\(window?.upperBound ?? totalEpisodes)")
                    .font(.subheadline.weight(.medium))
                IconView("chevron.down")
                    .font(.caption)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(Color.primary.opacity(0.2), lineWidth: 1)
            )
        }
        .foregroundStyle(.primary)
        .pressable()
    }

    #if !os(tvOS)
    /// Select All and the Download button, while episodes are being picked for download.
    @ViewBuilder
    private func selectionBar(totalEpisodes: Int) -> some View {
        HStack {
            if let window = clampedRange(totalEpisodes: totalEpisodes) {
                let rangeEpisodes = Array(window)
                let selectableEpisodes = rangeEpisodes.filter { ep in
                    let state = DownloadManager.shared.items.first { 
                        $0.aniListID == mediaId && $0.episodeNumber == ep 
                    }?.state
                    return state != .completed && state != .downloading && state != .pending
                }
            
                let allInCurrentRangeSelected = !selectableEpisodes.isEmpty && selectableEpisodes.allSatisfy { selectedEpisodeNumbers.contains($0) }

                // "All", not "Range", to match the identical control on DetailView and
                // MangaDetailView — every one of them acts on the visible range.
                Button(allInCurrentRangeSelected ? String(localized: "detail.deselect_all") : String(localized: "detail.select_all")) {
                    if allInCurrentRangeSelected {
                        selectableEpisodes.forEach { selectedEpisodeNumbers.remove($0) }
                    } else {
                        selectableEpisodes.forEach { selectedEpisodeNumbers.insert($0) }
                    }
                }
                .buttonStyle(.plain)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.1), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5))
            }
        
            Spacer()
        
            if !selectedEpisodeNumbers.isEmpty {
                Button {
                    batchDownloadZoomID = "batchDownload"
                    showBatchDownloadPicker = true
                } label: {
                    Label("detail.download \(selectedEpisodeNumbers.count)", icon: "arrow.down.circle.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(platformBackground)
                }
                .buttonStyle(.borderedProminent)
                .appTint()
                .controlSize(.small)
                .clipShape(Capsule())
                .zoomSource("batchDownload", in: sheetZoom, cornerRadius: 16)
            }
        }
    }
    #endif

    /// One episode, as a list row or a card.
    @ViewBuilder
    private func episodeItem(_ ep: Int, media: Media, totalEpisodes: Int,
                             style: ThumbnailEpisodeRow.Style = .row) -> some View {
        #if !os(tvOS)
        let sel = isSelectionMode
        let selected = selectedEpisodeNumbers.contains(ep)
        AniListEpisodeRowContainer(
            ep: ep,
            mediaId: media.id,
            provider: media.provider,
            mediaTitle: media.title.searchTitle,
            coverImage: media.coverImage.thumb,
            totalEpisodes: totalEpisodes,
            aniListProgress: existingEntry?.progress,
            aniListStatus: existingEntry?.status,
            isAiring: media.status == "RELEASING",
            onTap: sel ? {
                // Prevent selecting if already downloaded or in progress
                let state = DownloadManager.shared.items.first {
                    $0.aniListID == mediaId && $0.episodeNumber == ep
                }?.state

                if state == .completed || state == .downloading || state == .pending {
                    return
                }

                if selectedEpisodeNumbers.contains(ep) {
                    selectedEpisodeNumbers.remove(ep)
                } else {
                    selectedEpisodeNumbers.insert(ep)
                }
            } : { tapEpisode(ep, media: media) },
            onDownload: sel ? nil : {
                pendingDownloadEpisodeNumber = DownloadEpisodeItem(episodeNumber: ep)
            },
            onTryOtherStream: { vm.watchEpisode(ep, byHand: true) },
            isSelectionMode: sel,
            isSelected: selected,
            style: style
        )
        #else
        AniListEpisodeRowContainer(
            ep: ep,
            mediaId: media.id,
            provider: media.provider,
            mediaTitle: media.title.searchTitle,
            coverImage: media.coverImage.thumb,
            totalEpisodes: totalEpisodes,
            aniListProgress: existingEntry?.progress,
            aniListStatus: existingEntry?.status,
            isAiring: media.status == "RELEASING",
            onTap: { tapEpisode(ep, media: media) },
            onTryOtherStream: { vm.watchEpisode(ep, byHand: true) },
            style: style
        )
        #endif
    }

    // MARK: - Tabs
    @ViewBuilder
    private var tabSelector: some View {
        Picker("detail.section", selection: $selectedTab) {
            Text("common.episodes").tag(0)
            Text("detail.relations").tag(1)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        #if os(macOS)
        .fixedSize()
        #endif
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    // MARK: - Relations
    @ViewBuilder
    private func relationsSection(relations: [MediaRelationEdge]) -> some View {
        let animeRelations = relations.filter { $0.node.type != "MANGA" }
        if animeRelations.isEmpty {
            VStack(spacing: 20) {
                IconView("film")
                    .font(.system(size: 48))
                    .foregroundStyle(.secondary.opacity(0.5))
                Text("detail.no_anime_relations")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 60)
        } else {
            let columnCount: Int = {
                #if os(iOS)
                return horizontalSizeClass == .regular ? 4 : 2
                #else
                return 4
                #endif
            }()
            #if os(macOS)
            let columns = PosterGrid.columns
            #else
            let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: columnCount)
            #endif

            VStack(alignment: .leading, spacing: 16) {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(animeRelations) { edge in
                        CardLink {
                            AniListDetailView(mediaId: edge.node.id, preloadedMedia: edge.node)
                        } card: {
                            RelationCard(edge: edge)
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
            .padding(.bottom, 24)
            .padding(.top, 8)
        }
    }

    #if !os(tvOS)
    // MARK: - Cinematic layout

    /// The iPad and Mac page: the artwork fills the window, the title block sits over it, and
    /// episodes and related titles follow in rows that scroll sideways.
    @ViewBuilder
    private func cinematicContent(media: Media) -> some View {
        CinematicDetailPage(media: media, leadingInset: leadingInset) {
            cinematicHero(media: media)
        } rows: {
            if !isSingleEpisode(media) {
                cinematicEpisodes(media: media)
            }
            WatchOrderSection(entries: watchOrder, margin: CinematicMetrics.margin, titleFont: .title2.weight(.bold))
            cinematicRelations(media: media)
        }
        .alert("detail.reset_progress", isPresented: $showResetConfirmation) {
            Button("common.reset", role: .destructive) {
                ContinueWatchingManager.shared.resetProgress(
                    aniListID: media.id, moduleId: nil, mediaTitle: "")
            }
            Button("common.cancel", role: .cancel) {}
        } message: {
            Text("detail.this_will_clear_all_watched \(media.title.displayTitle)")
        }
    }

    @ViewBuilder
    private func cinematicHero(media: Media) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            TVDBTitleLogoView(media: media, maxHeight: 150, maxWidth: 460, alignment: .leading,
                              fallbackFont: .largeTitle.weight(.heavy))
                .frame(maxWidth: 460, alignment: .leading)
                // The logo takes no touches of its own; this gives the title's menu something to hold.
                .background(Color.black.opacity(0.001))
                .copyTitleContextMenu(media.title.displayTitle)
                .heroTitleAnchor(in: "heroScroll")

            CinematicMetaLine(media: media)

            HStack(spacing: 12) {
                watchButton(media: media, cinematic: true)
                #if os(iOS)
                // A Mac has Save in the window's toolbar.
                BookmarkButton(media: media, style: .round)
                #endif
                if !isSingleEpisode(media) && ((media.episodes ?? 0) > 0 || media.status == "RELEASING") {
                    CinematicCircleButton(
                        systemImage: isSelectionMode ? "xmark" : "arrow.down",
                        isOn: isSelectionMode,
                        help: isSelectionMode ? String(localized: "detail.stop_picking_episodes") : String(localized: "detail.pick_episodes_to_download")
                    ) {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                            isSelectionMode.toggle()
                            if !isSelectionMode { selectedEpisodeNumbers.removeAll() }
                        }
                    }
                } else if isSingleEpisode(media) {
                    CinematicCircleButton(systemImage: "arrow.down", help: String(localized: "library.download")) {
                        pendingDownloadEpisodeNumber = DownloadEpisodeItem(episodeNumber: 1)
                    }
                }
                if continueWatching.hasProgress(aniListID: media.id, moduleId: nil, mediaTitle: "") {
                    CinematicCircleButton(systemImage: "arrow.counterclockwise", help: String(localized: "detail.reset_progress")) {
                        showResetConfirmation = true
                    }
                }
            }

            if let genres = media.genres, !genres.isEmpty {
                HStack(spacing: 8) {
                    ForEach(genres.prefix(5), id: \.self) { CinematicChip(text: $0) }
                }
            }

            if let desc = media.plainDescription, !desc.isEmpty {
                Text(SynopsisSection.preview(of: desc))
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(3)
                    .lineSpacing(2)
                    .frame(maxWidth: 560, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { showDetailsSheet = true }
                    .copyDescriptionContextMenu(desc)
                    .help("detail.show_full_details")
            }
        }
        .padding(.horizontal, CinematicMetrics.margin)
        // Clear of the navigation bar when the window is short.
        .padding(.top, 100)
    }

    /// The episode the Play button would start, for the episode row to open on.
    private func upNextEpisode(media: Media, totalEpisodes: Int) -> Int {
        let next = continueWatchingItem(for: media)?.episodeNumber ?? (existingEntry?.progress ?? 0) + 1
        return next > totalEpisodes ? 1 : next
    }

    @ViewBuilder
    private func cinematicEpisodes(media: Media) -> some View {
        let totalEpisodes = episodeTotal(for: media)

        VStack(alignment: .leading, spacing: 14) {
            CinematicSectionHeader(title: String(localized: "common.episodes")) {
                if totalEpisodes > 100 {
                    episodeRangeMenu(totalEpisodes: totalEpisodes)
                }
                CinematicCircleButton(
                    systemImage: isReversed ? "arrow.down" : "arrow.up",
                    help: isReversed ? String(localized: "detail.newest_episodes_first_show_oldest") : String(localized: "detail.oldest_episodes_first_show_newest")
                ) { isReversed.toggle() }
            }

            episodeShelf(media: media, totalEpisodes: totalEpisodes, cardWidth: CinematicMetrics.episodeCardWidth)
        }
    }

    /// The episodes as a row of cards opening on the one up next, under the bar for picking downloads.
    @ViewBuilder
    private func episodeShelf(media: Media, totalEpisodes: Int, cardWidth: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if isSelectionMode {
                selectionBar(totalEpisodes: totalEpisodes)
                    .padding(.horizontal, CinematicMetrics.margin)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            if moduleManager.modules.isEmpty {
                Label("detail.install_a_module_in_the", icon: "puzzlepiece.extension")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, CinematicMetrics.margin)
            } else if totalEpisodes > 0, let window = clampedRange(totalEpisodes: totalEpisodes) {
                let range = Array(window)
                let sorted = isReversed ? Array(range.reversed()) : range
                let upNext = upNextEpisode(media: media, totalEpisodes: totalEpisodes)
                CinematicShelf(items: sorted.map { EpisodeNumberItem(id: $0) },
                               initialIndex: sorted.firstIndex(of: upNext)) { item in
                    episodeItem(item.id, media: media, totalEpisodes: totalEpisodes, style: .card)
                        .frame(width: cardWidth)
                }
                // A new range starts the row over; another order keeps its place.
                .id(window.lowerBound)
            } else {
                Text("detail.episode_count_not_available")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, CinematicMetrics.margin)
            }
        }
    }

    @ViewBuilder
    private func cinematicRelations(media: Media) -> some View {
        let edges = (media.relations?.edges ?? []).filter { $0.node.type != "MANGA" }
        if !edges.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                CinematicSectionHeader(title: String(localized: "detail.relations"))
                CinematicShelf(items: edges) { edge in
                    CardLink {
                        AniListDetailView(mediaId: edge.node.id, preloadedMedia: edge.node)
                    } card: {
                        RelationCard(edge: edge)
                    }
                    .frame(width: CinematicMetrics.relationCardWidth)
                }
            }
        }
    }

    // MARK: - Full-screen layout

    /// The full-screen page: artwork, title and Watch on the first screen, with the episodes, related
    /// titles and details as tabs under them.
    private func fullScreenContent(media: Media) -> some View {
        let hasEpisodes = !isSingleEpisode(media)
        let synopsis = media.plainDescription ?? ""
        // A film has no episode list, so its first tab is the related titles.
        let tab = Binding(get: { !hasEpisodes && selectedTab == 0 ? 1 : selectedTab }, set: { selectedTab = $0 })
        let tabs = [(id: 0, title: String(localized: "common.episodes")),
                    (id: 1, title: String(localized: "detail.relations")),
                    (id: 2, title: String(localized: "library.details"))]
        let showDetails = { withAnimation(.easeInOut(duration: 0.22)) { selectedTab = 2 } }
        return FullScreenDetail(
            title: media.title.displayTitle,
            facts: [media.averageScore.map { "\($0)%" }, media.statusDisplay, media.seasonYear.map(String.init)].compactMap { $0 },
            synopsis: synopsis,
            imageURL: media.coverImage.extraLarge ?? media.coverImage.large ?? "",
            tvdbID: media.usesTVDBArtwork ? (media.id, media.provider) : nil,
            media: media,
            space: "heroScroll",
            onMore: showDetails
        ) {
            HStack(spacing: 12) {
                watchButton(media: media)
                if hasEpisodes && ((media.episodes ?? 0) > 0 || media.status == "RELEASING") {
                    CinematicCircleButton(
                        systemImage: isSelectionMode ? "xmark" : "arrow.down",
                        isOn: isSelectionMode,
                        help: isSelectionMode ? String(localized: "detail.stop_picking_episodes") : String(localized: "detail.pick_episodes_to_download")
                    ) {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                            isSelectionMode.toggle()
                            if isSelectionMode { selectedTab = 0 } else { selectedEpisodeNumbers.removeAll() }
                        }
                    }
                } else if isSingleEpisode(media) {
                    // A film has nothing to pick from.
                    CinematicCircleButton(systemImage: "arrow.down", help: String(localized: "library.download")) {
                        pendingDownloadEpisodeNumber = DownloadEpisodeItem(episodeNumber: 1)
                    }
                }
            }
        } content: {
            FullScreenTabs(tabs: hasEpisodes ? tabs : Array(tabs.dropFirst()), selection: tab) {
                if tab.wrappedValue == 0 { episodeOptions(media: media) }
            }
            switch tab.wrappedValue {
            case 0:
                let total = episodeTotal(for: media)
                if total > 100 {
                    episodeRangeMenu(totalEpisodes: total)
                        .padding(.horizontal, FullScreenMetrics.margin)
                }
                episodeShelf(media: media, totalEpisodes: total, cardWidth: FullScreenMetrics.episodeCardWidth)
            case 1:
                VStack(alignment: .leading, spacing: 20) {
                    WatchOrderSection(entries: watchOrder)
                    if watchOrder.isEmpty || media.relations?.edges.contains(where: { $0.node.type != "MANGA" }) == true {
                        relationsSection(relations: media.relations?.edges ?? [])
                    }
                }
                .padding(.horizontal, FullScreenMetrics.margin - 16)
            default:
                VStack(alignment: .leading, spacing: 24) {
                    FullScreenGenres(genres: media.genres ?? [])
                    MediaDetailsContent(aniListID: pageAniListID, synopsis: synopsis)
                }
                .padding(.horizontal, FullScreenMetrics.margin)
            }
        }
        .alert("detail.reset_progress", isPresented: $showResetConfirmation) {
            Button("common.reset", role: .destructive) {
                ContinueWatchingManager.shared.resetProgress(
                    aniListID: media.id, moduleId: nil, mediaTitle: "")
            }
            Button("common.cancel", role: .cancel) {}
        } message: {
            Text("detail.this_will_clear_all_watched \(media.title.displayTitle)")
        }
    }

    /// The order of the episodes, and starting the show over.
    @ViewBuilder
    private func episodeOptions(media: Media) -> some View {
        if continueWatching.hasProgress(aniListID: media.id, moduleId: nil, mediaTitle: "") {
            FullScreenOptionButton(icon: "arrow.counterclockwise", label: String(localized: "detail.reset_progress")) { showResetConfirmation = true }
        }
        FullScreenOptionButton(icon: "arrow.up", label: isReversed ? String(localized: "detail.newest_episodes_first_show_oldest")
                                                                   : String(localized: "detail.oldest_episodes_first_show_newest"),
                               turned: isReversed) { isReversed.toggle() }
    }
    #endif
}

// MARK: - Synopsis
struct SynopsisSection: View {
    let text: String

    /// The text with its blank lines taken out: AniList's `<br>` runs became empty lines that
    /// used up the four the preview has, leaving a gap where the synopsis should go on.
    static func preview(of text: String) -> String {
        text.replacingOccurrences(of: #"\s*\n\s*"#, with: "\n", options: .regularExpression)
    }
    /// Opens the full details instead of expanding the text in place.
    var onMore: (() -> Void)?
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("detail.synopsis")
                    .font(.title3.weight(.bold))
            }
            .padding(.horizontal, 16)

            Text(expanded ? text : Self.preview(of: text))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(expanded ? nil : 4)
                .lineSpacing(2)
                .padding(.horizontal, 16)
                .fixedSize(horizontal: false, vertical: true)
                .onTapGesture {
                    if let onMore { onMore(); return }
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                        expanded.toggle()
                    }
                }
                .copyDescriptionContextMenu(text)

            if let onMore {
                Button(action: onMore) {
                    Text("detail.view_more")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
            }
        }
    }
}

// MARK: - Episode Row Container
private struct AniListEpisodeRowContainer: View {
    let ep: Int
    let mediaId: Int
    let provider: ProviderType
    let mediaTitle: String
    let coverImage: String?
    let totalEpisodes: Int?
    let aniListProgress: Int?
    let aniListStatus: MediaListStatus?
    var isAiring: Bool?
    let onTap: () -> Void
    var onDownload: (() -> Void)?
    var onTryOtherStream: (() -> Void)?
    var isSelectionMode: Bool = false
    var isSelected: Bool = false
    var style: ThumbnailEpisodeRow.Style = .row
    @ObservedObject private var continueWatching = ContinueWatchingManager.shared

    #if !os(tvOS)
    @ObservedObject private var downloadManager = DownloadManager.shared
    #endif

    @State private var aniMapEpisode: AniMapEpisode?
    @State private var fallbackThumbnail: String?
    @State private var pendingDowngrade: RemoteDowngrade?

    private var markContext: MarkContext {
        MarkContext(
            aniListID: mediaId,
            malID: IDMappingService.shared.cachedMalId(forAnilistId: mediaId),
            moduleId: nil,
            mediaTitle: mediaTitle,
            imageUrl: coverImage,
            totalEpisodes: totalEpisodes,
            availableEpisodes: nil,
            detailHref: nil,
            isAiring: isAiring,
            currentAniListProgress: aniListProgress,
            currentMALProgress: nil,
            currentAniListStatus: aniListStatus
        )
    }

    private var downloadState: DownloadState? {
        #if !os(tvOS)
            downloadManager.items.first {
                $0.aniListID == mediaId && $0.episodeNumber == ep 
            }?.state
        #else
            return nil
        #endif
    }

    #if !os(tvOS)
    private var finishedDownload: DownloadItem? {
        downloadManager.items.first { $0.aniListID == mediaId && $0.episodeNumber == ep && $0.state == .completed }
    }
    #endif

    private var downloadedFile: URL? {
        #if os(tvOS)
        nil
        #else
        finishedDownload.flatMap(downloadManager.fileURL(for:))
        #endif
    }

    private var deleteDownloadAction: (() -> Void)? {
        #if os(tvOS)
        nil
        #else
        finishedDownload.map { item in { DownloadManager.shared.remove(item) } }
        #endif
    }

    private var progress: Double? {
        if continueWatching.isWatched(aniListID: mediaId, moduleId: nil,
                                      mediaTitle: mediaTitle, episodeNumber: ep) {
            return 1.0
        }
        guard let item = continueWatching.items
            .first(where: { $0.aniListID == mediaId && $0.episodeNumber == ep }),
              item.totalSeconds > 0
        else { return nil }
        return min(item.watchedSeconds / item.totalSeconds, 1.0)
    }

    var body: some View {
        ThumbnailEpisodeRow(
            number: ep,
            thumbnail: aniMapEpisode?.thumbnail ?? fallbackThumbnail,
            title: aniMapEpisode?.title,
            fillerType: aniMapEpisode?.filler_type,
            airdate: aniMapEpisode?.airdate,
            episodeDescription: aniMapEpisode?.description,
            progress: progress,
            onTap: onTap,
            onMarkWatched: {
                Task {
                    let result = await ContinueWatchingManager.shared.markEpisode(
                        ep, asWatched: true, context: markContext)
                    if case .needsConfirmation(let d) = result { pendingDowngrade = d }
                }
            },
            onMarkUnwatched: {
                Task {
                    let result = await ContinueWatchingManager.shared.markEpisode(
                        ep, asWatched: false, context: markContext)
                    if case .needsConfirmation(let d) = result { pendingDowngrade = d }
                }
            },
            onResetProgress: {
                ContinueWatchingManager.shared.resetEpisodeProgress(
                    aniListID: mediaId, moduleId: nil, mediaTitle: mediaTitle, episodeNumber: ep)
            },
            onDownload: onDownload,
            onDeleteDownload: deleteDownloadAction,
            downloadedFile: downloadedFile,
            onTryOtherStream: onTryOtherStream,
            isSelectionMode: isSelectionMode,
            isSelected: isSelected,
            downloadState: downloadState,
            style: style
        )
        .alert(
            String(localized: "detail.update_tracking_progress"),
            isPresented: Binding(get: { pendingDowngrade != nil }, set: { if !$0 { pendingDowngrade = nil } }),
            presenting: pendingDowngrade
        ) { d in
            Button("detail.update_everywhere_ep \(d.newProgress)") {
                Task { await d.confirm(); pendingDowngrade = nil }
            }
            Button("detail.this_device_only") { d.localOnly(); pendingDowngrade = nil }
            Button("common.cancel", role: .cancel) { pendingDowngrade = nil }
        } message: { d in
            let parts = [
                d.anilistFrom.map { String(localized: "detail.anilist \($0) \(d.newProgress)") },
                d.malFrom.map { String(localized: "detail.mal \($0) \(d.newProgress)") }
            ].compactMap { $0 }
            Text(parts.joined(separator: "\n"))
        }
        .task {
            aniMapEpisode = await TVDBMappingService.shared.getEpisode(for: mediaId, episodeNumber: ep, provider: provider)
            if aniMapEpisode?.thumbnail == nil {
                let artwork = await TVDBMappingService.shared.getArtwork(for: mediaId, provider: provider)
                fallbackThumbnail = artwork.fanart ?? artwork.poster
            }
        }
    }
}

// MARK: - Final Stream Result Modal

struct AniListStreamResultSheet: View {
    let episodeNumber: Int
    let streams: [StreamResult]
    let onDismiss: () -> Void
    let onSelect: (StreamResult) -> Void

    var body: some View {
        NavigationStack {
            Group {
                if streams.isEmpty {
                    ContentUnavailableView(
                        "common.no_streams_found",
                        systemImage: "antenna.radiowaves.left.and.right.slash",
                        description: Text("detail.no_playable_streams_were_found")
                    )
                } else {
                    List(streams) { stream in
                        Button {
                            onSelect(stream)
                        } label: {
                            HStack(spacing: 12) {
                                IconView("play.circle.fill")
                                    .font(.system(size: 32))
                                    .foregroundStyle(.primary)
                                StreamRowText(stream: stream)
                                Spacer()
                            }
                            .contentShape(Rectangle())
                            .padding(.vertical, 6)
                        }
                        .buttonStyle(.plain)
                    }
                    .softScrollEdges()
                }
            }
            .navigationTitle("common.episode \(episodeNumber)")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("common.cancel") { onDismiss() }
                }
            }
            .appTint()
        }
    }
}

// MARK: - Relation Card

struct RelationCard: View {
    let edge: MediaRelationEdge

    var body: some View {
        Color.clear
            .aspectRatio(2 / 3, contentMode: .fit)
            .overlay(
                ZStack {
                    TVDBPosterImage(media: edge.node)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()

                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0.5),
                            .init(color: .black.opacity(0.92), location: 1)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .hiddenWithCardTitles()
                }
            )
            .overlay(alignment: .bottomLeading) {
                CardTitle(edge.node.title.displayTitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                    .hiddenWithCardTitles()
            }
            .overlay(alignment: .topLeading) {
                Text(edge.formattedRelation)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.ultraThinMaterial, in: Capsule())
                    .background(Color.black.opacity(0.4), in: Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.2), lineWidth: 0.5))
                    .padding(8)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
            // The .fill poster overflows the card; clipping hides it but not from hit testing,
            // so without this a card swallows taps meant for its neighbour.
            .contentShape(RoundedRectangle(cornerRadius: 12))
            .shadow(color: .black.opacity(0.35), radius: 8, x: 0, y: 4)
            .fullTitleContextMenu(edge.node.title.displayTitle)
    }
}

// MARK: - AniList Matching Search View

struct AniListMatchingSearchView: View {
    let initialTitle: String
    var isLinked: Bool = false
    let onSelect: (Media?) -> Void
    /// Optional custom search (e.g. manga). Defaults to the provider's anime search.
    var searchOverride: ((String) async throws -> [Media])?

    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""
    @State private var results: [Media] = []
    @State private var isLoading = false
    @State private var searchTask: Task<Void, Never>?
    
    var body: some View {
        #if os(iOS)
        NavigationStack {
            content
        }
        #else
        content
        #endif
    }
    
    @ViewBuilder
    private var content: some View {
        ZStack {
            #if os(macOS)
            Color(NSColor.windowBackgroundColor).ignoresSafeArea()
            #elseif os(tvOS)
            Color.clear
            #else
            Color(UIColor.systemBackground).ignoresSafeArea()
            #endif
            
            VStack(spacing: 0) {
                // Search Bar
                HStack {
                    IconView("magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("detail.search_anilist", text: $searchText)
                        .textFieldStyle(.plain)
                        .onChangeOf(searchText) { performSearch() }
                    
                    if !searchText.isEmpty {
                        Button { searchText = "" } label: {
                            IconView("xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(12)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.1), lineWidth: 0.5))
                .padding()
                
                if isLinked {
                    Button {
                        onSelect(nil)
                        dismiss()
                    } label: {
                        HStack {
                            IconView("minus.circle")
                            Text("detail.unlink_current_series")
                            Spacer()
                        }
                        .foregroundStyle(.red)
                        .padding(12)
                        .background(.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal)
                    .padding(.bottom, 12)
                }
                
                if isLoading {
                    Spacer()
                    ProgressView()
                    Spacer()
                } else if results.isEmpty && !searchText.isEmpty {
                    Spacer()
                    ContentUnavailableView("common.no_results", systemImage: "magnifyingglass", description: Text("detail.try_a_different_title_or"))
                    Spacer()
                } else {
                    List(results) { media in
                        Button {
                            onSelect(media)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                AsyncImage(url: URL(string: media.coverImage.large ?? "")) { phase in
                                    if let image = phase.image {
                                        image.resizable().scaledToFill()
                                    } else {
                                        Rectangle().fill(Color.secondary.opacity(0.15))
                                    }
                                }
                                .frame(width: 50, height: 75)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                
                                VStack(alignment: .leading, spacing: 4) {
                                    CardTitle(media.title.displayTitle)
                                        .font(.subheadline.weight(.bold))
                                    
                                    if let score = media.averageScore {
                                        Label("\(score)%", icon: "star.fill")
                                            .font(.caption)
                                            .foregroundStyle(.yellow)
                                    }
                                    
                                    if let genres = media.genres?.prefix(2) {
                                        Text(genres.joined(separator: ", "))
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                IconView("link")
                                    .font(.caption)
                                    .foregroundStyle(.primary)
                            }
                        }
                        .buttonStyle(.plain)
                        .fullTitleContextMenu(media.title.displayTitle)
                        .listRowBackground(Color.clear)
                        .padding(.vertical, 4)
                    }
                    .softScrollEdges()
                    .listStyle(.plain)
                }
            }
        }
        .navigationTitle("detail.link_anilist_series")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("common.cancel") { dismiss() }
            }
        }
        #if os(iOS)
        .adaptivePresentationDetents([.medium, .large])

        #else

        .macSheetFrame()

        #endif
        #endif
        .onAppear {
            searchText = initialTitle
            performSearch()
        }
    }
    
    private func performSearch() {
        searchTask?.cancel()
        guard !searchText.isEmpty else {
            results = []
            return
        }
        
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 500_000_000) // Debounce
            guard !Task.isCancelled else { return }
            
            isLoading = true
            do {
                if let searchOverride {
                    results = try await searchOverride(searchText)
                } else {
                    results = try await ProviderManager.shared.call { try await $0.search(searchText) }
                }
            } catch {
                print("[MappingSearch] Search failed: \(error)")
            }
            isLoading = false
        }
    }
}

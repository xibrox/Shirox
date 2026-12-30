import Combine
import SwiftUI

/// One episode's scheduled broadcast, or a movie's release, in the app's own media type so the row
/// can use the same artwork rules as everywhere else — Data Saver included.
struct AiringEpisode: Identifiable {
    let media: Media
    /// Nil when the source gives a broadcast slot rather than a numbered episode — MyAnimeList
    /// publishes a weekly time, not "episode 7 airs at…" — and for a movie.
    var episode: Int?
    let airingAt: Date
    /// The last of several episodes released together — a season dropped at once.
    var lastEpisode: Int?
    /// A Simkl show's season.
    var season: Int?
    /// A movie's release: Simkl gives the day, not a time worth showing.
    var isRelease = false
    /// Simkl's popularity rank, 1 the most watched — what a busy day is cut down by.
    var rank: Int?
    /// What "My library" matches against: the media's own id, or Simkl's on a Simkl schedule.
    var libraryID: Int?
    /// Where it's from, "JP"; only AniList says.
    var country: String?

    /// Out already.
    var hasAired: Bool { airingAt <= Date() }

    /// The caption, and for an episode that's out how long ago it came.
    var bandCaption: String { hasAired && !isRelease ? "\(caption) · \(countdown)" : caption }

    /// The one a day opens with: the next to come, or on a day that's over the last that did.
    static func lead(of day: [AiringEpisode]) -> AiringEpisode? { day.first { !$0.hasAired } ?? day.last }

    /// Unique per broadcast, not per show — a series can air twice in one week.
    var id: String {
        "\(media.uniqueId)-\(season ?? 0)-\(episode.map(String.init) ?? "")-\(airingAt.timeIntervalSince1970)"
    }

    /// Soonest first, and at the same time — a movie's release day, a network's evening slot —
    /// the most watched first.
    static func soonestFirst(_ a: AiringEpisode, _ b: AiringEpisode) -> Bool {
        if a.airingAt != b.airingAt { return a.airingAt < b.airingAt }
        switch (a.rank, b.rank) {
        case let (x?, y?): return x < y
        case (.some, nil): return true
        default: return false
        }
    }

    /// What's airing, under the title.
    var caption: String {
        if isRelease { return String(localized: "home.release") }
        guard let episode else { return String(localized: "home.next_episode") }
        let episodes = lastEpisode.map { String(localized: "home.episodes \(episode) \($0)") } ?? String(localized: "common.episode \(episode)")
        return season.map { String(localized: "home.season \($0) \(episodes)") } ?? episodes
    }

    /// How long until it airs, in the system's words: "in 3 hours".
    var countdown: String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: airingAt, relativeTo: Date())
    }
}

/// Simkl's calendar as the Upcoming schedule — no networking, so it's testable.
enum SimklUpcoming {
    /// A day keeps its most watched this many, plus whatever's in the library: Simkl's TV calendar
    /// lists two to three hundred airings a day, most of them local shows from all over the world.
    static let busyDayLength = 40

    /// The airings in `[start, end)`, as rows. A movie counts from the start of its day, since its
    /// time is only Simkl's placeholder. A show's episodes released together are one row.
    static func schedule(_ items: [SimklDiscoverItem], kind: MediaKind, from start: Date, to end: Date,
                         tracker: ProviderType, anilistForMAL: [Int: Int],
                         calendar: Calendar = .current) -> [AiringEpisode] {
        let isRelease = kind == .movie
        let earliest = isRelease ? calendar.startOfDay(for: start) : start
        var rows: [AiringEpisode] = []
        var index: [String: Int] = [:]
        for item in items {
            guard let airsAt = item.airsAt, airsAt >= earliest, airsAt < end,
                  let media = SimklDiscoverMedia.media(item, kind: kind, tracker: tracker, anilistForMAL: anilistForMAL)
            else { continue }
            let key = "\(item.ids.simkl)-\(item.season ?? 0)-\(airsAt.timeIntervalSince1970)"
            if let existing = index[key] {
                // Another episode of the same drop: one row for all of them.
                guard let episode = item.episode, let shown = rows[existing].episode else { continue }
                let first = min(shown, episode)
                let last = max(rows[existing].lastEpisode ?? shown, episode)
                rows[existing].episode = first
                rows[existing].lastEpisode = last > first ? last : nil
                continue
            }
            index[key] = rows.count
            rows.append(AiringEpisode(media: media, episode: isRelease ? nil : item.episode, airingAt: airsAt,
                                      season: isRelease ? nil : item.season, isRelease: isRelease,
                                      rank: item.rank, libraryID: item.ids.simkl))
        }
        return rows
    }

    /// A day's rows cut to its most watched `length`, keeping every one in `library`.
    static func busiest(_ rows: [AiringEpisode], length: Int = busyDayLength, library: Set<Int>) -> [AiringEpisode] {
        guard rows.count > length else { return rows }
        let kept = Set(rows.enumerated()
            .sorted { a, b in
                switch (a.element.rank, b.element.rank) {
                case let (x?, y?) where x != y: return x < y
                case (.some, nil): return true
                case (nil, .some): return false
                default: return a.offset < b.offset
                }
            }
            .prefix(length)
            .map(\.element.id))
        return rows.filter { kept.contains($0.id) || $0.libraryID.map(library.contains) == true }
    }
}

@MainActor
final class UpcomingCalendarViewModel: ObservableObject {
    /// Where the schedule comes from: the tracker's, or Simkl's for one kind while Home is Simkl's.
    enum Source: Hashable {
        case anilist, mal
        case simkl(MediaKind)

        var isSimkl: Bool {
            if case .simkl = self { return true }
            return false
        }
    }

    @Published private(set) var days: [(date: Date, episodes: [AiringEpisode])] = []
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    /// Restrict to shows already in the user's library — the reason most people open a schedule.
    @Published var libraryOnly = false {
        didSet { rebuild() }
    }
    /// Restrict to one country of origin, "KR"; nil for all.
    @Published var country: String? {
        didSet { rebuild() }
    }
    /// Simkl's Anime, Shows or Movies — starting from the one Home shows.
    @Published var simklKind: MediaKind
    let usesSimkl: Bool

    private var all: [AiringEpisode] = []
    /// The followed titles and the list each is on.
    private var library: [Int: MediaListStatus] = [:]
    /// The source asked for last; a load for any other has been overtaken.
    private var wanted: Source?

    /// How far ahead to look at first. A week is what people plan around, and it keeps the request
    /// small; the calendar's other weeks come with `loadLater`.
    private static let window = 7
    /// The day the schedule is known up to, not counting it. nil before the first load.
    @Published private(set) var loadedUntil: Date?
    /// The day it's known from: today at first, then the calendar's first.
    @Published private(set) var loadedFrom: Date?
    /// Why the calendar's other weeks aren't here.
    @Published private(set) var laterError: String?

    init(discovery: DiscoverySource? = nil) {
        let discovery = discovery ?? .shared
        usesSimkl = discovery.usesSimkl
        simklKind = discovery.simklKind
    }

    var source: Source {
        if usesSimkl { return .simkl(simklKind) }
        return ProviderManager.shared.primary?.providerType == .mal ? .mal : .anilist
    }

    func load() async {
        let source = source
        if wanted != source {
            // Another kind's schedule never stands in for this one's.
            all = []
            library = [:]
            loadedUntil = nil
            loadedFrom = nil
            rebuild()
        }
        wanted = source
        isLoading = true
        errorMessage = nil
        defer { if wanted == source { isLoading = false } }

        do {
            // From this morning: what's out already today stays listed.
            let start = Calendar.current.startOfDay(for: Date())
            // Whole days: today and the six after it.
            let end = Self.day(Self.window, after: start)
            let schedule = try await fetchSchedule(source, from: start, to: end)
            // Best effort: the schedule is still useful signed out, the filter just isn't.
            let library = await fetchLibraryStatuses(source)
            guard wanted == source else { return }
            all = schedule
            self.library = library
            loadedFrom = start
            loadedUntil = end
            laterError = nil
            rebuild()
        } catch {
            guard wanted == source else { return }
            errorMessage = error.localizedDescription
        }
    }

    /// Loads the schedule unless it's here already, as when coming back from a title's page, and
    /// with the calendar showing the weeks after the first.
    func open(withCalendar: Bool) async {
        if wanted != source || loadedUntil == nil { await load() }
        #if !os(tvOS)
        await loadEarlier()
        #endif
        if withCalendar { await loadLater() }
    }

    /// The days just gone, whose episodes are the ones to catch up on (requested).
    private func loadEarlier() async {
        let source = source
        guard let first = Self.calendarDays().first else { return }
        // A week at a time: a weekly slot airs once in each, and is asked for once.
        while wanted == source, !Task.isCancelled, let to = loadedFrom, first < to {
            let from = max(Self.day(-7, after: to), first)
            do {
                let more = try await fetchSchedule(source, from: from, to: to)
                guard wanted == source, loadedFrom == to else { return }
                add(more)
                loadedFrom = from
                rebuild()
            } catch {
                if wanted == source, !Task.isCancelled { laterError = error.localizedDescription }
                return
            }
        }
    }

    private func add(_ more: [AiringEpisode]) {
        let known = Set(all.map(\.id))
        all += more.filter { !known.contains($0.id) }
    }

    /// The rest of the calendar, a week at a time: AniList sends a week as several pages, and
    /// each week shows as soon as it's here.
    private func loadLater() async {
        let source = source
        laterError = nil
        guard let last = Self.calendarDays().last.map({ Self.day(1, after: $0) }) else { return }
        while wanted == source, !Task.isCancelled, let from = loadedUntil, from < last {
            let to = min(Self.day(7, after: from), last)
            do {
                let more = try await fetchSchedule(source, from: from, to: to)
                // Refreshed or switched to another source meanwhile.
                guard wanted == source, loadedUntil == from else { return }
                add(more)
                loadedUntil = to
                rebuild()
            } catch {
                if wanted == source, !Task.isCancelled { laterError = error.localizedDescription }
                return
            }
        }
    }

    nonisolated private static func day(_ count: Int, after date: Date, calendar: Calendar = .current) -> Date {
        calendar.date(byAdding: .day, value: count, to: calendar.startOfDay(for: date)) ?? date
    }

    /// The calendar's days: five whole weeks from the start of the last one.
    nonisolated static func calendarDays(now: Date = Date(), calendar: Calendar = .current) -> [Date] {
        guard let start = calendar.dateInterval(of: .weekOfYear, for: day(-7, after: now, calendar: calendar))?.start else { return [] }
        return (0..<35).map { day($0, after: start, calendar: calendar) }
    }

    /// When a weekly slot next airing at `next` airs in `[start, end)`, before or after it; nil
    /// when it doesn't.
    nonisolated static func weeklySlot(_ next: Date, from start: Date, to end: Date) -> Date? {
        let week: TimeInterval = 7 * 24 * 60 * 60
        let weeks = (start.timeIntervalSince(next) / week).rounded(.up)
        let slot = next.addingTimeInterval(weeks * week)
        return slot < end ? slot : nil
    }

    /// The title a day of the calendar shows: one the viewer follows, then the most watched, then
    /// the best rated.
    func highlight(_ entries: [AiringEpisode]) -> AiringEpisode? {
        entries.first(where: inLibrary)
            ?? entries.filter { $0.rank != nil }.min { ($0.rank ?? 0) < ($1.rank ?? 0) }
            ?? entries.max { ($0.media.averageScore ?? 0) < ($1.media.averageScore ?? 0) }
    }

    /// The last few days and the week ahead, which the day pages step through by weekday.
    var week: [(date: Date, episodes: [AiringEpisode])] {
        let start = Self.day(Self.pastDays, after: Date())
        let end = Self.day(Self.window, after: Date())
        return days.filter { $0.date >= start && $0.date < end }
    }

    #if os(tvOS)
    private static let pastDays = 0
    #else
    private static let pastDays = -6
    #endif

    /// The day open until one is picked: today, or the next with something on it.
    static func opening(_ days: [(date: Date, episodes: [AiringEpisode])], now: Date = Date()) -> (date: Date, episodes: [AiringEpisode])? {
        let today = Calendar.current.startOfDay(for: now)
        return days.first { $0.date >= today } ?? days.last
    }

    /// Whichever schedule the source can give.
    ///
    /// AniList publishes an exact timestamp per episode. MyAnimeList publishes a recurring
    /// weekly slot in Japan Standard Time instead, so its entries are the *next* broadcast of
    /// each airing show rather than a numbered episode — less precise, but the same question
    /// answered, and far better than the feature being invisible on half the accounts. Simkl's
    /// calendar has each airing's time and episode, for shows and movies as well as anime.
    private func fetchSchedule(_ source: Source, from start: Date, to end: Date) async throws -> [AiringEpisode] {
        switch source {
        case .mal:
            return try await MALOfficialDiscoveryService.shared
                .airingSchedule(within: Self.window)
                .compactMap { entry in
                    // shortcut: MyAnimeList doesn't say when a show ends, so its slot repeats in
                    // every other week; leave finished ones out if it ever gives an end date.
                    guard let airsAt = Self.weeklySlot(entry.airsAt, from: start, to: end) else { return nil }
                    return AiringEpisode(
                        media: MALOfficialDiscoveryService.shared.mapToMedia(entry.node),
                        episode: nil,
                        airingAt: airsAt
                    )
                }
        case .anilist:
            return try await AniListService.shared.airingSchedule(from: start, to: end).map {
                AiringEpisode(
                    media: AniListProvider.shared.mapMedia($0.media),
                    episode: $0.episode,
                    airingAt: $0.airingAt,
                    country: $0.media.countryOfOrigin
                )
            }
        case .simkl(let kind):
            let items = try await SimklFeedStore.shared.items(.calendar(kind))
            let tracker = SimklDiscoverMedia.tracker
            let map = await SimklDiscoverMedia.anilistMap(for: items, kind: kind, tracker: tracker)
            return SimklUpcoming.schedule(items, kind: kind, from: start, to: end,
                                          tracker: tracker, anilistForMAL: map)
        }
    }

    /// The titles "My library" matches and the lists they're on: by the tracker's media ids, or the
    /// Simkl ids of the kind's Simkl library — the saved copy where there is one, as Simkl asks reads to be rationed.
    private func fetchLibraryStatuses(_ source: Source) async -> [Int: MediaListStatus] {
        switch source {
        case .anilist, .mal:
            let entries = (try? await ProviderManager.shared.primary?.fetchLibrary()) ?? []
            return Dictionary(entries.map { ($0.media.id, $0.status) }) { first, _ in first }
        case .simkl(let kind):
            let service = SimklLibraryService.shared
            let entries: [LibraryEntry]?
            if let saved = service.cachedLibrary(kind) {
                entries = saved
            } else {
                entries = try? await service.fetchLibrary(kind)
            }
            return Dictionary((entries ?? []).map { ($0.id, $0.status) }) { first, _ in first }
        }
    }

    var episodesByDay: [Date: [AiringEpisode]] {
        Dictionary(days.map { ($0.date, $0.episodes) }, uniquingKeysWith: { first, _ in first })
    }

    /// The day the calendar has open: the one picked, or the first with anything on it.
    func calendarDay(_ picked: Date?) -> Date {
        picked ?? Self.opening(days)?.date ?? Calendar.current.startOfDay(for: Date())
    }

    var canFilterByLibrary: Bool { !library.isEmpty }

    /// The countries on the schedule, Japan's first as by far the most.
    var countries: [String] {
        Set(all.compactMap(\.country)).sorted { ($0 == "JP" ? "" : $0) < ($1 == "JP" ? "" : $1) }
    }

    /// The list a title is on; nil when it isn't followed.
    func status(_ entry: AiringEpisode) -> MediaListStatus? { library[entry.libraryID ?? entry.media.id] }

    private func inLibrary(_ entry: AiringEpisode) -> Bool { status(entry) != nil }

    private func rebuild() {
        let visible = all.filter { (!libraryOnly || inLibrary($0)) && (country == nil || $0.country == country) }
        let grouped = Dictionary(grouping: visible) {
            Calendar.current.startOfDay(for: $0.airingAt)
        }
        let isSimkl = source.isSimkl
        days = grouped
            .map { day in
                // Simkl's days run to hundreds of airings; the trackers' are anime only.
                let rows = isSimkl ? SimklUpcoming.busiest(day.value, library: Set(library.keys)) : day.value
                return (date: day.key, episodes: rows.sorted(by: AiringEpisode.soonestFirst))
            }
            .sorted { $0.date < $1.date }
    }

    /// What's empty, by what the schedule lists.
    var emptyTitle: String {
        if libraryOnly { return String(localized: "home.nothing_from_your_library") }
        return source == .simkl(.movie) ? String(localized: "home.no_releases") : String(localized: "home.nothing_scheduled")
    }

    var emptyDescription: String {
        let movies = source == .simkl(.movie)
        if libraryOnly {
            return movies ? String(localized: "home.no_movie_youre_following_comes")
                          : String(localized: "home.no_show_youre_following_airs")
        }
        return movies ? String(localized: "home.no_movies_come_out_in") : String(localized: "home.no_episodes_are_scheduled_in")
    }
}

/// The upcoming episodes: a calendar of five weeks, or this week a day at a time.
///
/// AniList carries an exact timestamp per episode. MyAnimeList carries a recurring weekly slot
/// in Japan Standard Time, resolved here into the next actual broadcast — so its rows say "next
/// episode" rather than a number. While Home is Simkl's, the schedule is Simkl's calendar, for
/// anime, shows or movies.
struct UpcomingCalendarView: View {
    @StateObject private var vm = UpcomingCalendarViewModel()
    /// The day on screen; nil until one is picked: the first then.
    @State private var selectedDay: Date?
    #if os(tvOS)
    private let showsCalendar = false
    #else
    @AppStorage(DetailLayoutSetting.scheduleCalendarKey) private var showsCalendar = true
    #endif
    #if !os(tvOS)
    @AppStorage(DetailLayoutSetting.fullScreenKey) private var fullScreenLayout = true
    @AppStorage(DetailLayoutSetting.fullScreenWideKey) private var fullScreenWide = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var usesFullScreen: Bool {
        DetailLayoutSetting.usesNewPages(enabled: fullScreenLayout, horizontalSizeClass: horizontalSizeClass)
    }
    #endif

    /// A page pushed onto Home's navigation, so the back button closes it.
    var body: some View {
        Group {
            if showsCalendar {
                // There from the start: its days fill in as they load.
                schedule
            } else if vm.isLoading && vm.week.isEmpty {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                    .fullScreenState()
            } else if let errorMessage = vm.errorMessage, vm.week.isEmpty {
                ContentUnavailableView(
                    "common.couldnt_load",
                    systemImage: "exclamationmark.triangle",
                    description: Text(errorMessage)
                )
                .fullScreenState()
            } else if vm.week.isEmpty {
                ContentUnavailableView(
                    LocalizedStringKey(vm.emptyTitle),
                    systemImage: "calendar",
                    description: Text(vm.emptyDescription)
                )
                .fullScreenState()
            } else {
                schedule
            }
        }
        .navigationTitle("shared.upcoming")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        #if !os(tvOS)
        .modifier(ScheduleBar(isClear: usesFullScreen))
        #endif
        .toolbar {
            // The condition lives inside the item, not around it: a bare `if` in a toolbar
            // builder needs iOS 16 and this ships to 15.
            ToolbarItem(placement: .principal) {
                if vm.usesSimkl {
                    SimklKindMenu(kind: $vm.simklKind) { String(localized: "home.upcoming \($0.simklKindTitle)") }
                } else {
                    // A Mac shows the navigation title already, at the toolbar's leading edge.
                    #if os(iOS)
                    // An iPad's tab bar is in its place, which pushed it down onto the artwork.
                    if !DetailLayoutSetting.usesCinematic(enabled: usesFullScreen, horizontalSizeClass: horizontalSizeClass) {
                        Text("shared.upcoming").font(.headline)
                            .foregroundStyle(usesFullScreen ? Color.white : .primary)
                    }
                    #elseif os(tvOS)
                    Text("shared.upcoming").font(.headline)
                    #endif
                }
            }
            #if !os(tvOS)
            ToolbarItem(placement: .primaryAction) {
                Button {
                    withAnimation(.easeInOut(duration: 0.25)) { showsCalendar.toggle() }
                } label: {
                    Label("shared.calendar", icon: showsCalendar ? "list.bullet" : "calendar")
                }
                .accessibilityAddTraits(showsCalendar ? .isSelected : [])
            }
            #endif
            ToolbarItem(placement: .primaryAction) {
                if vm.canFilterByLibrary || vm.countries.count > 1 { filterMenu }
            }
        }
        .task(id: LoadID(kind: vm.simklKind, showsCalendar: showsCalendar)) {
            await vm.open(withCalendar: showsCalendar)
        }
    }

    private var filterMenu: some View {
        Menu {
            if vm.canFilterByLibrary {
                Toggle(isOn: $vm.libraryOnly) { Label("common.my_library", icon: "bookmark") }
            }
            if vm.countries.count > 1 {
                Picker("home.country", selection: $vm.country) {
                    Text("home.all_countries").tag(String?.none)
                    ForEach(vm.countries, id: \.self) { code in
                        Text(Locale.current.localizedString(forRegionCode: code) ?? code).tag(String?.some(code))
                    }
                }
            }
        } label: {
            Label("shared.filter", icon: vm.libraryOnly ? "bookmark.fill" : "line.3.horizontal.decrease")
        }
    }

    @ViewBuilder private var schedule: some View {
        #if os(tvOS)
        list
        #else
        if usesFullScreen {
            if DetailLayoutSetting.usesCinematic(enabled: !fullScreenWide, horizontalSizeClass: horizontalSizeClass) {
                WideSchedule(vm: vm, showsCalendar: showsCalendar, selectedDay: $selectedDay) { await refresh() }
            } else if showsCalendar {
                FullScreenScheduleCalendar(vm: vm, selectedDay: $selectedDay) { await refresh() }
            } else {
                FullScreenSchedule(days: vm.week, status: vm.status, selectedDay: $selectedDay) { await refresh() }
            }
        } else {
            dayPage
        }
        #endif
    }

    private struct LoadID: Hashable {
        let kind: MediaKind
        let showsCalendar: Bool
    }

    private func refresh() async {
        await vm.load()
        await vm.open(withCalendar: showsCalendar)
    }

    #if os(tvOS)
    private var list: some View {
        List {
            ForEach(vm.week, id: \.date) { day in
                Section {
                    ForEach(day.episodes) { entry in
                        NavigationLink {
                            MediaDestination(media: entry.media)
                        } label: {
                            row(entry)
                        }
                    }
                } header: {
                    Text(Self.dayLabel(for: day.date))
                }
            }
        }
        .softScrollEdges()
        #if os(iOS)
        .listStyle(.insetGrouped)
        #endif
    }

    private func row(_ entry: AiringEpisode) -> some View {
        HStack(spacing: 12) {
            CachedAsyncImage(urlString: entry.media.coverImage.thumb ?? "")
                .frame(width: 44, height: 62)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                CardTitle(entry.media.title.displayTitle)
                    .font(.subheadline.weight(.medium))
                Text(entry.caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            if !entry.isRelease {
                Text(entry.airingAt, style: .time)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.vertical, 2)
        .fullTitleContextMenu(entry.media.title.displayTitle)
    }
    #else
    // MARK: - A day at a time

    private var current: (date: Date, episodes: [AiringEpisode])? {
        vm.week.first { $0.date == selectedDay } ?? UpcomingCalendarViewModel.opening(vm.week)
    }

    /// The calendar with the picked day's broadcasts as cards under it.
    private var calendarPage: some View {
        let day = vm.calendarDay(selectedDay)
        let entries = vm.days.first { $0.date == day }?.episodes ?? []
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ScheduleCalendar(days: UpcomingCalendarViewModel.calendarDays(), episodes: vm.episodesByDay, selected: day,
                                 cellRatio: 1, status: vm.status, highlight: vm.highlight) { picked in
                    withAnimation(.easeInOut(duration: 0.2)) { selectedDay = picked }
                }
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity)
                ScheduleDayHeading(day: day, count: entries.count)
                if entries.isEmpty {
                    ScheduleDayStatus(vm: vm, day: day).frame(maxWidth: .infinity)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 12)], spacing: 10) {
                    ForEach(entries) { entry in
                        link(entry) { card(entry) }
                    }
                }
            }
            .padding(16)
        }
        .softScrollEdges()
        #if os(iOS)
        .refreshable { await refresh() }
        #endif
    }

    @ViewBuilder private var dayPage: some View {
        if showsCalendar { calendarPage } else { weekPage }
    }

    /// The week along the top; the day's next broadcast large, the others as cards under it.
    private var weekPage: some View {
        ScrollView {
            if let current {
                LazyVStack(alignment: .leading, spacing: 12) {
                    let next = AiringEpisode.lead(of: current.episodes)
                    if let next {
                        link(next) { nextCard(next) }
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 12)], spacing: 10) {
                        ForEach(current.episodes.filter { $0.id != next?.id }) { entry in
                            link(entry) { card(entry) }
                        }
                    }
                }
                .padding(16)
                .id(current.date)
                .transition(.opacity)
            }
        }
        .softScrollEdges()
        .safeAreaInset(edge: .top, spacing: 0) { weekStrip }
        #if os(iOS)
        .refreshable { await refresh() }
        #endif
    }

    /// Opened on today, with the last days to its left.
    private var weekStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) { weekDays }
                .onAppear { proxy.scrollTo(current?.date, anchor: .leading) }
                .onChangeOf(vm.week.count) { _ in proxy.scrollTo(current?.date, anchor: .leading) }
        }
        .frame(maxWidth: 760)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    private var weekDays: some View {
        HStack(spacing: 4) {
            ForEach(vm.week, id: \.date) { day in
                let isOn = day.date == current?.date
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { selectedDay = day.date }
                } label: {
                    VStack(spacing: 4) {
                        Text(day.date.formatted(.dateTime.weekday(.abbreviated)))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(isOn ? .primary : .secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        Text(day.date.formatted(.dateTime.day()))
                            .font(.headline)
                            .monospacedDigit()
                            .foregroundStyle(isOn ? Color.primary : .secondary)
                            .frame(width: 38, height: 38)
                            .background(Color.primary.opacity(isOn ? 0.12 : 0), in: Circle())
                            .overlay(Circle().strokeBorder(Color.primary.opacity(isOn ? 0.6 : 0), lineWidth: 1.5))
                    }
                    .frame(width: 48)
                    .contentShape(Rectangle())
                }
                .pressable()
                .accessibilityLabel(Self.dayLabel(for: day.date))
                .accessibilityAddTraits(isOn ? .isSelected : [])
                .id(day.date)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func link<Label: View>(_ entry: AiringEpisode, @ViewBuilder label: () -> Label) -> some View {
        NavigationLink { MediaDestination(media: entry.media) } label: { label() }
            .pressable(scale: 0.98)
            .fullTitleContextMenu(entry.media.title.displayTitle)
    }

    private func nextCard(_ entry: AiringEpisode) -> some View {
        Color.secondary.opacity(0.15)
            .overlay {
                CachedAsyncImage(urlString: entry.media.bannerImage ?? entry.media.coverImage.extraLarge ?? entry.media.coverImage.large ?? "")
            }
            .overlay {
                LinearGradient(colors: [.black.opacity(0.1), .black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 3) {
                    if !entry.isRelease {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(entry.airingAt, style: .time).font(.title3.weight(.bold)).monospacedDigit()
                            Text(entry.countdown).font(.subheadline.weight(.medium)).opacity(0.85)
                        }
                    }
                    CardTitle(entry.media.title.displayTitle).font(.title3.weight(.bold))
                    Text(entry.caption).font(.subheadline).opacity(0.85)
                }
                .foregroundStyle(.white)
                .padding(16)
            }
            .frame(height: 200)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
    }

    private func card(_ entry: AiringEpisode) -> some View {
        HStack(spacing: 14) {
            CachedAsyncImage(urlString: entry.media.coverImage.thumb ?? "")
                .frame(width: 56, height: 80)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    StatusDot(status: vm.status(entry))
                    CardTitle(entry.media.title.displayTitle)
                        .font(.subheadline.weight(.semibold))
                }
                Text(entry.bandCaption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if !entry.isRelease {
                Text(entry.airingAt, style: .time)
                    .font(.subheadline.weight(.bold))
                    .monospacedDigit()
            }
        }
        .foregroundStyle(.primary)
        .padding(10)
        .padding(.trailing, 6)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
    #endif

    /// "Today" and "Tomorrow" read faster than a date when they apply; the week ahead gets its
    /// weekdays, and the days behind it, which have the same names, their date too.
    static func dayLabel(for date: Date, now: Date = Date()) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return String(localized: "shared.today") }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
           calendar.isDate(date, inSameDayAs: tomorrow) { return String(localized: "home.tomorrow") }
        if date < calendar.startOfDay(for: now) {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) else {
                return date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
            }
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.doesRelativeDateFormatting = true
            formatter.formattingContext = .standalone
            return formatter.string(from: date)
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "EEEE"
        return formatter.string(from: date)
    }
}

/// Marks a followed title, in the colour of the list it's on.
struct StatusDot: View {
    let status: MediaListStatus?

    var body: some View {
        if let status {
            Circle().fill(status.color).frame(width: 8, height: 8)
                .accessibilityLabel(status.displayName)
        }
    }
}

#if !os(tvOS)
/// A clear bar over the full-screen schedule's artwork; the system's own otherwise.
private struct ScheduleBar: ViewModifier {
    let isClear: Bool

    func body(content: Content) -> some View {
        if isClear {
            content
                .toolbarBackgroundHidden()
                .modifier(DarkBars(isActive: true))
        } else {
            content
        }
    }
}
#endif

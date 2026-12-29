import SwiftUI

#if !os(tvOS)
/// The week's schedule in the full-screen Home's look: the days as words along the
/// top, the next broadcast large, and the day's others as bands of artwork under it.
struct FullScreenSchedule: View {
    let days: [(date: Date, episodes: [AiringEpisode])]
    let status: (AiringEpisode) -> MediaListStatus?
    @Binding var selectedDay: Date?
    let onRefresh: @Sendable () async -> Void

    /// The days scrolled down from their top.
    @State private var scrolled: Set<Date> = []
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    /// An iPad or a Mac: the day's others stand two or three to a row.
    private var isWide: Bool { DetailLayoutSetting.usesCinematic(enabled: true, horizontalSizeClass: horizontalSizeClass) }

    private var current: (date: Date, episodes: [AiringEpisode])? {
        days.first { $0.date == selectedDay } ?? UpcomingCalendarViewModel.opening(days)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let current {
                    let size = CGSize(width: geo.size.width, height: geo.size.height + geo.safeAreaInsets.top + geo.safeAreaInsets.bottom)
                    SidewaysPager(ids: days.map(\.date), selection: Binding(get: { current.date }, set: { selectedDay = $0 }), size: size) { date in
                        if let day = days.first(where: { $0.date == date }) { page(of: day, in: geo) }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea(edges: isWide ? .vertical : .all)
            .overlay(alignment: .top) {
                ScheduleDayTabs(days: days, current: current?.date, selectedDay: $selectedDay)
                    .wallHeaderShade(topInset: geo.safeAreaInsets.top, isScrolled: current.map { scrolled.contains($0.date) } ?? false)
            }
        }
        .background(ArtworkGround(imageURL: current.map(Self.ground) ?? ""))
        .environment(\.colorScheme, .dark)
    }

    private static func ground(of day: (date: Date, episodes: [AiringEpisode])) -> String {
        day.episodes.last.map(ScheduleBand.imageURL) ?? ""
    }

    private func page(of current: (date: Date, episodes: [AiringEpisode]), in geo: GeometryProxy) -> some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(spacing: 2) {
                if let lead = AiringEpisode.lead(of: current.episodes) {
                    // A day's only broadcast fills the screen, on under the tab bar.
                    let covered = current.episodes.count == 1 ? geo.safeAreaInsets.bottom + 2 : 0
                    ScheduleLink(entry: lead) {
                        ScheduleLead(entry: lead, status: status(lead), size: CGSize(width: geo.size.width, height: leadHeight(in: geo, others: current.episodes.count - 1) + covered),
                                     isWide: isWide, coveredHeight: covered)
                    }
                    .padding(.bottom, -covered)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: columns(in: geo, others: current.episodes.count - 1)), spacing: 2) {
                        ForEach(current.episodes.filter { $0.id != lead.id }) { entry in
                            ScheduleLink(entry: entry) { ScheduleBand(entry: entry, status: status(entry)) }
                        }
                    }
                }
            }
            .padding(.bottom, geo.safeAreaInsets.bottom + 2)
            .reportsScrolled(past: 220, to: $scrolled.contains(current.date))
        }
        .hideScrollEdgeEffect()
        .gooeyRefreshable(action: onRefresh)
        .background(ArtworkGround(imageURL: Self.ground(of: current)))
    }

    /// Tall enough that a quiet day still reaches down to the tab bar.
    private func leadHeight(in geo: GeometryProxy, others: Int) -> CGFloat {
        let columns = columns(in: geo, others: others)
        let rows = (others + columns - 1) / columns
        return max(geo.size.width * (isWide ? 0.45 : 1.18),
                   geo.safeAreaInsets.top + geo.size.height - CGFloat(rows) * (ScheduleBand.height + 2))
    }

    private func columns(in geo: GeometryProxy, others: Int) -> Int {
        isWide ? min(max(Int(geo.size.width / 420), 2), max(others, 1)) : 1
    }
}

/// The week's days as words along the top.
private struct ScheduleDayTabs: View {
    let days: [(date: Date, episodes: [AiringEpisode])]
    let current: Date?
    @Binding var selectedDay: Date?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 22) {
                    ForEach(days, id: \.date) { day in
                        let isOn = day.date == current
                        Button {
                            withAnimation(.easeInOut(duration: 0.25)) {
                                selectedDay = day.date
                                proxy.scrollTo(day.date, anchor: .center)
                            }
                        } label: {
                            Text(UpcomingCalendarView.dayLabel(for: day.date))
                                .font(.system(size: 17, weight: .bold))
                                .foregroundStyle(.white.opacity(isOn ? 1 : 0.72))
                                .shadow(color: .black.opacity(0.4), radius: 4)
                                .frame(height: 44)
                                .contentShape(Rectangle())
                        }
                        .pressable()
                        .accessibilityAddTraits(isOn ? .isSelected : [])
                        .id(day.date)
                    }
                }
                .padding(.horizontal, FullScreenMetrics.margin)
            }
            // The days just gone load in to its left.
            .onAppear { proxy.scrollTo(current, anchor: .center) }
            .onChangeOf(days.count) { _ in proxy.scrollTo(current, anchor: .center) }
            // The header has its own shade; the system's would end in a hard line under the bar.
            .hideScrollEdgeEffect()
        }
    }
}

/// The calendar in that design, with the picked day's broadcasts as bands of artwork under it, or
/// beside it on an iPad and a Mac, all on a blur of that day's poster.
struct FullScreenScheduleCalendar: View {
    @ObservedObject var vm: UpcomingCalendarViewModel
    @Binding var selectedDay: Date?
    let onRefresh: @Sendable () async -> Void

    @State private var isScrolled = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var isWide: Bool { DetailLayoutSetting.usesCinematic(enabled: true, horizontalSizeClass: horizontalSizeClass) }

    var body: some View {
        let day = vm.calendarDay(selectedDay)
        let entries = vm.days.first { $0.date == day }?.episodes ?? []
        GeometryReader { geo in
            ScrollView(showsIndicators: false) {
                Group {
                    if isWide {
                        HStack(alignment: .top, spacing: 20) {
                            calendar(selected: day)
                                .frame(width: min(geo.size.width * 0.45, 640))
                            LazyVStack(alignment: .leading, spacing: 2) { broadcasts(entries, on: day) }
                        }
                    } else {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            calendar(selected: day)
                            broadcasts(entries, on: day)
                        }
                    }
                }
                .foregroundStyle(.white)
                .padding(.top, geo.safeAreaInsets.top + 12)
                .padding(.bottom, geo.safeAreaInsets.bottom + 16)
                .reportsScrolled(past: 8, to: $isScrolled)
            }
            .hideScrollEdgeEffect()
            .gooeyRefreshable(action: onRefresh)
            .ignoresSafeArea(edges: isWide ? .vertical : .all)
            .overlay(alignment: .top) {
                HeaderBlur(tint: .black.opacity(0.25))
                    .frame(height: geo.safeAreaInsets.top + HeaderBlur.fade)
                    .ignoresSafeArea()
                    .opacity(isScrolled ? 1 : 0)
                    .allowsHitTesting(false)
                    .animation(.easeOut(duration: 0.2), value: isScrolled)
            }
        }
        .background(ArtworkGround(imageURL: vm.highlight(entries).map(ScheduleBand.posterURL) ?? ""))
        .environment(\.colorScheme, .dark)
    }

    private func calendar(selected day: Date) -> some View {
        ScheduleCalendar(days: UpcomingCalendarViewModel.calendarDays(), episodes: vm.episodesByDay, selected: day,
                         status: vm.status, highlight: vm.highlight) { picked in
            withAnimation(.easeInOut(duration: 0.25)) { selectedDay = picked }
        }
        .padding(.horizontal, 14)
    }

    @ViewBuilder
    private func broadcasts(_ entries: [AiringEpisode], on day: Date) -> some View {
        ScheduleDayHeading(day: day, count: entries.count)
            .padding(.horizontal, FullScreenMetrics.margin)
            .padding(.top, isWide ? 0 : 24)
            .padding(.bottom, 10)
        if entries.isEmpty {
            ScheduleDayStatus(vm: vm, day: day)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, FullScreenMetrics.margin)
        }
        ForEach(entries) { entry in
            ScheduleLink(entry: entry) { ScheduleBand(entry: entry, status: vm.status(entry)) }
        }
    }
}

/// The schedule on an iPad and a Mac, built like Home: the day's next broadcast over its artwork,
/// then the calendar beside the picked day's broadcasts, or the week's days over them.
struct WideSchedule: View {
    @ObservedObject var vm: UpcomingCalendarViewModel
    let showsCalendar: Bool
    @Binding var selectedDay: Date?
    nonisolated let onRefresh: @Sendable () async -> Void

    private var week: (date: Date, episodes: [AiringEpisode])? {
        vm.week.first { $0.date == selectedDay } ?? UpcomingCalendarViewModel.opening(vm.week)
    }

    var body: some View {
        let day = showsCalendar ? vm.calendarDay(selectedDay) : week?.date ?? Calendar.current.startOfDay(for: Date())
        let entries = showsCalendar ? vm.days.first { $0.date == day }?.episodes ?? [] : week?.episodes ?? []
        let lead = AiringEpisode.lead(of: entries)
        // A day without broadcasts keeps the hero's room, or the calendar would jump under the pointer.
        WideWall(heroID: lead.map { "\($0.id)" } ?? "\(day)", heroFraction: 0.45, onRefresh: onRefresh) {
            if let lead {
                WideArtwork(imageURL: ScheduleBand.posterURL(lead), media: lead.media)
            } else {
                Color(white: 0.08)
            }
        } hero: {
            if let lead {
                ScheduleLink(entry: lead) { WideScheduleLead(entry: lead, status: vm.status(lead)) }
            }
        } rows: {
            if showsCalendar {
                HStack(alignment: .top, spacing: 32) {
                    ScheduleCalendar(days: UpcomingCalendarViewModel.calendarDays(), episodes: vm.episodesByDay, selected: day,
                                     cellRatio: 1, status: vm.status, highlight: vm.highlight) { picked in
                        withAnimation(.easeInOut(duration: 0.25)) { selectedDay = picked }
                    }
                    .frame(minWidth: 320, maxWidth: 480)
                    VStack(alignment: .leading, spacing: 10) {
                        ScheduleDayHeading(day: day, count: entries.count)
                        if entries.isEmpty { ScheduleDayStatus(vm: vm, day: day).frame(maxWidth: .infinity) }
                        bands(entries, columns: [GridItem(.flexible())])
                    }
                }
                .padding(.horizontal, CinematicMetrics.margin)
            } else {
                ScheduleDayTabs(days: vm.week, current: day, selectedDay: $selectedDay)
                bands(entries.filter { $0.id != lead?.id }, columns: [GridItem(.adaptive(minimum: 380), spacing: 10)])
                    .padding(.horizontal, CinematicMetrics.margin)
            }
        }
    }

    private func bands(_ entries: [AiringEpisode], columns: [GridItem]) -> some View {
        LazyVGrid(columns: columns, spacing: 10) {
            ForEach(entries) { entry in
                ScheduleLink(entry: entry) { ScheduleBand(entry: entry, status: vm.status(entry)) }
            }
        }
    }
}

/// The day's next broadcast at the top of that page.
private struct WideScheduleLead: View {
    let entry: AiringEpisode
    let status: MediaListStatus?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TVDBTitleLogoView(media: entry.media, maxHeight: 130, maxWidth: 460, alignment: .leading,
                              fallbackFont: .largeTitle.weight(.heavy))
                .frame(maxWidth: 460, alignment: .leading)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if !entry.isRelease {
                    Text(entry.airingAt, style: .time)
                        .font(.system(size: 26, weight: .heavy))
                        .monospacedDigit()
                    Text(entry.countdown).font(.system(size: 15, weight: .semibold))
                }
                StatusDot(status: status)
                Text(entry.caption)
                    .font(.system(size: 16, weight: .semibold))
                    .opacity(0.85)
            }
        }
        .foregroundStyle(.white)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

private struct ScheduleLink<Label: View>: View {
    let entry: AiringEpisode
    @ViewBuilder let label: () -> Label

    var body: some View {
        NavigationLink { MediaDestination(media: entry.media) } label: { label() }
            .buttonStyle(FullScreenPageStyle())
            .fullTitleContextMenu(entry.media.title.displayTitle)
    }
}

/// The day's next broadcast.
private struct ScheduleLead: View {
    let entry: AiringEpisode
    let status: MediaListStatus?
    let size: CGSize
    var isWide = false
    /// How much of its bottom is under the tab bar.
    var coveredHeight: CGFloat = 0

    @State private var tint = ArtworkTint.neutral

    var body: some View {
        artwork
            .frame(width: size.width, height: size.height)
            .overlay {
                LinearGradient(stops: [.init(color: tint.shade.opacity(0), location: 0.4),
                                       .init(color: tint.shade.opacity(0.95), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .fillsOverscroll(size: size, top: true)
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 6) {
                    if !entry.isRelease {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(entry.airingAt, style: .time)
                                .font(.system(size: 30, weight: .heavy))
                                .monospacedDigit()
                            Text(entry.countdown)
                                .font(.system(size: 15, weight: .semibold))
                        }
                        .foregroundStyle(tint.accent)
                    }
                    Text(entry.media.title.displayTitle)
                        .font(.system(size: isWide ? 56 : 34, weight: .heavy))
                        .tracking(isWide ? -1.8 : -0.9)
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)
                        .multilineTextAlignment(.leading)
                    HStack(spacing: 7) {
                        StatusDot(status: status)
                        Text(entry.caption)
                            .font(.system(size: 16, weight: .semibold))
                            .opacity(0.85)
                    }
                }
                .foregroundStyle(.white)
                .padding(FullScreenMetrics.margin)
                .padding(.bottom, coveredHeight)
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var artwork: some View {
        if isWide {
            WideArtwork(imageURL: ScheduleBand.posterURL(entry), media: entry.media, tint: $tint)
        } else {
            FullScreenArtwork(imageURL: ScheduleBand.posterURL(entry),
                              tvdbID: entry.media.usesTVDBArtwork ? (entry.media.id, entry.media.provider) : nil,
                              tint: $tint)
        }
    }
}

/// One of the day's other broadcasts: its time large at the left, over its artwork.
private struct ScheduleBand: View {
    static let height: CGFloat = 116

    let entry: AiringEpisode
    let status: MediaListStatus?
    @Environment(\.cinematicRows) private var isWide

    static func posterURL(_ entry: AiringEpisode) -> String {
        entry.media.coverImage.extraLarge ?? entry.media.coverImage.large ?? ""
    }

    static func imageURL(_ entry: AiringEpisode) -> String { entry.media.bannerImage ?? posterURL(entry) }

    var body: some View {
        Color(white: 0.1)
            .overlay {
                CachedAsyncImage(urlString: Self.imageURL(entry))
            }
            .overlay {
                LinearGradient(stops: [.init(color: .black.opacity(0.85), location: 0),
                                       .init(color: .black.opacity(0.6), location: 0.6),
                                       .init(color: .black.opacity(0.25), location: 1)],
                               startPoint: .leading, endPoint: .trailing)
            }
            .overlay {
                HStack(spacing: 16) {
                    if !entry.isRelease {
                        Text(entry.airingAt, style: .time)
                            .font(.system(size: 22, weight: .heavy))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .frame(width: 84, alignment: .leading)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.media.title.displayTitle)
                            .font(.system(size: 17, weight: .bold))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                        HStack(spacing: 6) {
                            StatusDot(status: status)
                            Text(entry.bandCaption)
                                .font(.system(size: 14, weight: .semibold))
                                .opacity(0.8)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, FullScreenMetrics.margin)
            }
            .frame(height: isWide ? 92 : Self.height)
            .clipShape(RoundedRectangle(cornerRadius: isWide ? 14 : 0, style: .continuous))
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
    }
}
#endif

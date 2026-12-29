import SwiftUI

#if os(iOS)
/// The week's schedule on an iPhone, in the full-screen Home's look: the days as words along the
/// top, the next broadcast large, and the day's others as bands of artwork under it.
struct FullScreenSchedule: View {
    let days: [(date: Date, episodes: [AiringEpisode])]
    let status: (AiringEpisode) -> MediaListStatus?
    @Binding var selectedDay: Date?
    let onRefresh: @Sendable () async -> Void

    @State private var isScrolled = false

    private var current: (date: Date, episodes: [AiringEpisode])? {
        days.first { $0.date == selectedDay } ?? UpcomingCalendarViewModel.opening(days)
    }

    var body: some View {
        GeometryReader { geo in
            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 2) {
                    if let current, let lead = AiringEpisode.lead(of: current.episodes) {
                        // A day's only broadcast fills the screen, on under the tab bar.
                        let covered = current.episodes.count == 1 ? geo.safeAreaInsets.bottom + 2 : 0
                        ScheduleLink(entry: lead) {
                            ScheduleLead(entry: lead, status: status(lead), size: CGSize(width: geo.size.width, height: leadHeight(in: geo, others: current.episodes.count - 1) + covered),
                                         coveredHeight: covered)
                        }
                        .padding(.bottom, -covered)
                        ForEach(current.episodes.filter { $0.id != lead.id }) { entry in
                            ScheduleLink(entry: entry) { ScheduleBand(entry: entry, status: status(entry)) }
                        }
                    }
                }
                .padding(.bottom, geo.safeAreaInsets.bottom + 2)
                .reportsScrolled(past: 220, to: $isScrolled)
            }
            .hideScrollEdgeEffect()
            .gooeyRefreshable(action: onRefresh)
            .ignoresSafeArea()
            // Another day starts from its top.
            .id(current?.date)
            .transition(.opacity)
            .overlay(alignment: .top) {
                dayTabs.wallHeaderShade(topInset: geo.safeAreaInsets.top, isScrolled: isScrolled)
            }
        }
        .background(ArtworkGround(imageURL: current?.episodes.last.map(ScheduleBand.imageURL) ?? ""))
        .environment(\.colorScheme, .dark)
    }

    /// Tall enough that a quiet day still reaches down to the tab bar.
    private func leadHeight(in geo: GeometryProxy, others: Int) -> CGFloat {
        max(geo.size.width * 1.18,
            geo.safeAreaInsets.top + geo.size.height - CGFloat(others) * (ScheduleBand.height + 2))
    }

    private var dayTabs: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 22) {
                    ForEach(days, id: \.date) { day in
                        let isOn = day.date == current?.date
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
            .onAppear { proxy.scrollTo(current?.date, anchor: .center) }
            .onChangeOf(days.count) { _ in proxy.scrollTo(current?.date, anchor: .center) }
            // The header has its own shade; the system's would end in a hard line under the bar.
            .hideScrollEdgeEffect()
        }
    }
}

/// The calendar on an iPhone, with the picked day's broadcasts as bands of artwork under it, all on
/// a blur of that day's poster.
struct FullScreenScheduleCalendar: View {
    @ObservedObject var vm: UpcomingCalendarViewModel
    @Binding var selectedDay: Date?
    let onRefresh: @Sendable () async -> Void

    @State private var isScrolled = false

    var body: some View {
        let day = vm.calendarDay(selectedDay)
        let entries = vm.days.first { $0.date == day }?.episodes ?? []
        GeometryReader { geo in
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ScheduleCalendar(days: UpcomingCalendarViewModel.calendarDays(), episodes: vm.episodesByDay, selected: day,
                                     status: vm.status, highlight: vm.highlight) { picked in
                        withAnimation(.easeInOut(duration: 0.25)) { selectedDay = picked }
                    }
                    .padding(.horizontal, 14)
                    ScheduleDayHeading(day: day, count: entries.count)
                        .padding(.horizontal, FullScreenMetrics.margin)
                        .padding(.top, 24)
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
                .foregroundStyle(.white)
                .padding(.top, geo.safeAreaInsets.top + 12)
                .padding(.bottom, geo.safeAreaInsets.bottom + 16)
                .reportsScrolled(past: 8, to: $isScrolled)
            }
            .hideScrollEdgeEffect()
            .gooeyRefreshable(action: onRefresh)
            .ignoresSafeArea()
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
    /// How much of its bottom is under the tab bar.
    var coveredHeight: CGFloat = 0

    @State private var tint = ArtworkTint.neutral

    var body: some View {
        FullScreenArtwork(imageURL: ScheduleBand.posterURL(entry),
                          tvdbID: entry.media.usesTVDBArtwork ? (entry.media.id, entry.media.provider) : nil,
                          tint: $tint)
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
                        .font(.system(size: 34, weight: .heavy))
                        .tracking(-0.9)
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
}

/// One of the day's other broadcasts: its time large at the left, over its artwork.
private struct ScheduleBand: View {
    static let height: CGFloat = 116

    let entry: AiringEpisode
    let status: MediaListStatus?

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
            .frame(height: Self.height)
            .clipped()
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
    }
}
#endif

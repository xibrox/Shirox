import SwiftUI

#if !os(tvOS)
/// The Upcoming schedule as a calendar: last week, this one and the three after it, each day wearing the
/// poster of the title most worth waiting for that day.
struct ScheduleCalendar: View {
    let days: [Date]
    let episodes: [Date: [AiringEpisode]]
    let selected: Date
    /// A day's width for its height: tall on an iPhone, square where the calendar is wider.
    var cellRatio: CGFloat = 0.72
    let status: (AiringEpisode) -> MediaListStatus?
    /// The title a day shows.
    let highlight: ([AiringEpisode]) -> AiringEpisode?
    let onSelect: (Date) -> Void

    private let today = Calendar.current.startOfDay(for: Date())
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 5), count: 7)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(selected.formatted(.dateTime.month(.wide).year()))
                .font(.system(size: 30, weight: .heavy))
                .tracking(-0.8)
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: columns, spacing: 5) {
                // Ids of their own: the same dates come again as cells.
                ForEach(0..<7, id: \.self) { column in
                    Text(days[column].formatted(.dateTime.weekday(.abbreviated)))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .accessibilityHidden(true)
                }
                ForEach(days, id: \.self) { cell($0) }
            }
        }
    }

    private func cell(_ day: Date) -> some View {
        let isPast = day < today
        let isOn = day == selected
        let shown = episodes[day] ?? []
        let pick = highlight(shown)
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return Button { onSelect(day) } label: {
            Color.primary.opacity(isPast ? 0.04 : 0.08)
                .aspectRatio(cellRatio, contentMode: .fit)
                .overlay {
                    if let pick {
                        CachedAsyncImage(urlString: pick.media.coverImage.large ?? pick.media.coverImage.extraLarge ?? "")
                            .overlay {
                                LinearGradient(colors: [.black.opacity(0.7), .black.opacity(0.1)],
                                               startPoint: .top, endPoint: .center)
                            }
                    }
                }
                .overlay(alignment: .topLeading) {
                    number(day, isOnPoster: pick != nil).padding(5)
                }
                .overlay(alignment: .bottomLeading) { dots(shown).padding(5) }
                .clipShape(shape)
                .overlay {
                    if isOn { shape.strokeBorder(Color.primary, lineWidth: 2.5) }
                }
                .opacity(isPast && !isOn ? 0.6 : 1)
                .contentShape(Rectangle())
        }
        .pressable()
        .accessibilityLabel(day.formatted(.dateTime.weekday(.wide).day().month(.wide)))
        .accessibilityValue(shown.isEmpty ? "" : String(localized: "downloads.episodes_count \(shown.count)"))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// The followed titles that day, one dot each in their list's colour.
    private func dots(_ shown: [AiringEpisode]) -> some View {
        let followed = shown.compactMap(status)
        return HStack(spacing: 3) {
            ForEach(Array(followed.prefix(4).enumerated()), id: \.offset) { _, status in
                Circle().fill(status.color).frame(width: 6, height: 6)
                    .overlay(Circle().stroke(Color.black.opacity(0.35), lineWidth: 0.5))
            }
        }
        .accessibilityHidden(true)
    }

    /// Today's is on a disc; the first of a month has the month's name with it.
    private func number(_ day: Date, isOnPoster: Bool) -> some View {
        let isToday = day == today
        let isFirst = Calendar.current.component(.day, from: day) == 1
        return VStack(alignment: .leading, spacing: 0) {
            Text(day.formatted(.dateTime.day()))
                .font(.system(size: 14, weight: .bold))
                .monospacedDigit()
                .frame(minWidth: isToday ? 22 : nil, minHeight: isToday ? 22 : nil)
                .foregroundStyle(isToday ? Color.black : isOnPoster ? .white : .primary)
                .background(Color.white.opacity(isToday ? 1 : 0), in: Circle())
            if isFirst {
                Text(day.formatted(.dateTime.month(.abbreviated)))
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(isOnPoster ? Color.white : .primary)
            }
        }
        .lineLimit(1)
        .fixedSize()
    }
}

/// The picked day's name over its broadcasts, with how many there are.
struct ScheduleDayHeading: View {
    let day: Date
    let count: Int

    /// Within a week the weekday says it; later ones need the date.
    private var name: String {
        let calendar = Calendar.current
        let ahead = calendar.dateComponents([.day], from: calendar.startOfDay(for: Date()), to: day).day ?? 0
        return (0..<7).contains(ahead) ? UpcomingCalendarView.dayLabel(for: day) : day.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(name)
                .font(.system(size: 22, weight: .heavy))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 12)
            if count > 0 {
                Text("downloads.episodes_count \(count)")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// What stands in for a day's broadcasts when there are none to show: still loading, failed, or
/// nothing on.
struct ScheduleDayStatus: View {
    @ObservedObject var vm: UpcomingCalendarViewModel
    let day: Date

    var body: some View {
        Group {
            if let until = vm.loadedUntil, day < until, let from = vm.loadedFrom, day >= from {
                Text(vm.emptyTitle)
            } else if let error = vm.laterError ?? vm.errorMessage {
                Text(error)
            } else {
                ProgressView()
            }
        }
        .font(.system(size: 16, weight: .semibold))
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .padding(.vertical, 24)
    }
}
#endif

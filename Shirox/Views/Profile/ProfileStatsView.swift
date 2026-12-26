import Charts
import SwiftUI

struct ProfileStatsView: View {
    let stats: ProfileAnimeStats?
    var scoreFormat: ScoreFormat = .point10Decimal
    /// On the full-screen page: large numbers instead of boxes.
    var isFullScreen = false
    @Environment(\.artworkTint) private var tint

    var body: some View {
        if let stats = stats {
            VStack(spacing: isFullScreen ? 32 : 20) {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: isFullScreen ? 24 : 12) {
                    statBox(title: String(localized: "profile.total_anime"), value: Text("\(stats.count)"), icon: "play.tv")
                    statBox(title: String(localized: "common.episodes"), value: Text("\(stats.episodesWatched)"), icon: "play.circle")
                    if stats.minutesWatched > 0 {
                        statBox(title: String(localized: "profile.time_watched"), value: Text(formatMinutes(stats.minutesWatched)), icon: "clock")
                    }
                    if stats.meanScore > 0 {
                        statBox(title: String(localized: "profile.mean_score"), value: scoreFormat.scoreText(for: stats.meanScore), icon: "star")
                    }
                }
                .padding(.horizontal, isFullScreen ? 8 : 16)
                .padding(.top, 10)

                // Distribution charts need breakdown data (statuses/genres/scores),
                // which some providers (e.g. MAL's official API) do not supply.
                let hasBreakdowns = stats.statuses != nil || stats.genres != nil || stats.scores != nil
                if isFullScreen {
                    fullScreenBreakdowns(stats)
                } else if hasBreakdowns {
                    if #available(iOS 16, *) {
                        chartsSection(stats: stats)
                    } else {
                        statsListFallback(stats: stats)
                    }
                }
            }
            .padding(.horizontal, isFullScreen ? 16 : 0)
        } else {
            ContentUnavailableView("profile.no_stats", systemImage: "chart.bar.xaxis")
                .frame(minHeight: isFullScreen ? 260 : nil)
        }
    }

    /// Each breakdown as rows of name, bar and count in the page's own colour.
    private func fullScreenBreakdowns(_ stats: ProfileAnimeStats) -> some View {
        VStack(alignment: .leading, spacing: 32) {
            bars("profile.status_distribution", (stats.statuses ?? []).filter(\.hasEntries)
                .sorted { $0.count > $1.count }.map { ($0.status.capitalized, $0.count) })
            bars("profile.top_genres", (stats.genres ?? [])
                .sorted { $0.count > $1.count }.prefix(10).map { ($0.genre, $0.count) })
            bars("profile.score_distribution", (stats.scores ?? [])
                .sorted { $0.score > $1.score }.map { ("\($0.score)", $0.count) })
        }
        .padding(.horizontal, 8)
    }

    @ViewBuilder
    private func bars(_ title: LocalizedStringKey, _ rows: [(name: String, count: Int)]) -> some View {
        if let most = rows.map(\.count).max(), most > 0 {
            VStack(alignment: .leading, spacing: 14) {
                Text(title)
                    .font(.system(size: 22, weight: .heavy))
                    .tracking(-0.4)
                    .accessibilityAddTraits(.isHeader)
                ForEach(rows, id: \.name) { row in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(row.name)
                            Spacer()
                            Text("\(row.count)").monospacedDigit().foregroundStyle(.secondary)
                        }
                        .font(.system(size: 15, weight: .semibold))
                        Capsule()
                            .fill(tint?.accent ?? .primary)
                            .frame(height: 5)
                            .scaleEffect(x: max(CGFloat(row.count) / CGFloat(most), 0.015), anchor: .leading)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    @available(iOS 16, *)
    @ViewBuilder
    private func chartsSection(stats: ProfileAnimeStats) -> some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("profile.status_distribution")
                .font(.headline)
                .padding(.horizontal)

            statusChart(stats.statuses)
                .frame(height: 200)
                .padding(.horizontal)

            Divider().padding(.horizontal)

            Text("profile.genre_distribution")
                .font(.headline)
                .padding(.horizontal)

            genreChart(stats.genres)
                .frame(height: 250)
                .padding(.horizontal)

            Divider().padding(.horizontal)

            Text("profile.score_distribution")
                .font(.headline)
                .padding(.horizontal)

            scoreChart(stats.scores)
                .frame(height: 200)
                .padding(.horizontal)
                .padding(.bottom, 30)
        }
    }

    @ViewBuilder
    private func statsListFallback(stats: ProfileAnimeStats) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let statuses = stats.statuses {
                Text("profile.status_distribution")
                    .font(.headline)
                    .padding(.horizontal)
                ForEach(statuses.filter(\.hasEntries), id: \.status) { s in
                    HStack {
                        Text(s.status.capitalized).padding(.horizontal)
                        Spacer()
                        Text("\(s.count)").foregroundStyle(.secondary).padding(.horizontal)
                    }
                }
                Divider().padding(.horizontal)
            }
            if let genres = stats.genres?.sorted(by: { $0.count > $1.count }).prefix(10) {
                Text("profile.top_genres")
                    .font(.headline)
                    .padding(.horizontal)
                ForEach(Array(genres), id: \.genre) { g in
                    HStack {
                        Text(g.genre).padding(.horizontal)
                        Spacer()
                        Text("\(g.count)").foregroundStyle(.secondary).padding(.horizontal)
                    }
                }
            }
        }
        .padding(.bottom, 30)
    }

    @ViewBuilder
    private func statBox(title: String, value: Text, icon: String) -> some View {
        if isFullScreen {
            VStack(alignment: .leading, spacing: 2) {
                value
                    .font(.system(size: 34, weight: .heavy))
                    .tracking(-0.9)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(tint?.accent ?? .secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        } else {
            boxedStat(title: title, value: value, icon: icon)
        }
    }

    private func boxedStat(title: String, value: Text, icon: String) -> some View {
        HStack(spacing: 12) {
            IconView(icon)
                .font(.title3)
                .foregroundStyle(.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                value.font(.subheadline.weight(.bold))
            }
            Spacer()
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.1)))
    }

    @available(iOS 16, *)
    @ViewBuilder
    private func statusChart(_ data: [ProfileStatusStat]?) -> some View {
        if let data = data?.filter(\.hasEntries) {
            Chart(data, id: \.status) { item in
                BarMark(
                    x: .value(String(localized: "profile.count"), item.count),
                    y: .value(String(localized: "library.status"), item.status.capitalized)
                )
                .foregroundStyle(by: .value(String(localized: "library.status"), item.status))
                .annotation(position: .trailing) {
                    Text("\(item.count)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .chartLegend(.hidden)
            .chartYAxis {
                AxisMarks(values: .automatic) { _ in
                    AxisValueLabel()
                }
            }
        } else {
            Text("profile.no_status_data").foregroundStyle(.secondary)
        }
    }

    @available(iOS 16, *)
    @ViewBuilder
    private func genreChart(_ data: [ProfileGenreStat]?) -> some View {
        if let data = data?.sorted(by: { $0.count > $1.count }).prefix(10) {
            Chart(data, id: \.genre) { item in
                BarMark(
                    x: .value(String(localized: "profile.genre"), item.genre),
                    y: .value(String(localized: "profile.count"), item.count)
                )
                .foregroundStyle(Color.primary.gradient)
            }
            .chartXAxis {
                AxisMarks(values: .automatic) { _ in
                    AxisValueLabel(orientation: .vertical)
                }
            }
        } else {
            Text("profile.no_genre_data").foregroundStyle(.secondary)
        }
    }

    @available(iOS 16, *)
    @ViewBuilder
    private func scoreChart(_ data: [ProfileScoreStat]?) -> some View {
        // `if let` alone passed for an empty array, so an account with no rated titles fell
        // through to Chart with nothing to plot: axis marks over a blank 0–1 plot instead of
        // the "No score data" message.
        if let data = data?.sorted(by: { $0.score < $1.score }), !data.isEmpty {
            Chart(data, id: \.score) { item in
                AreaMark(
                    x: .value(String(localized: "library.score"), item.score),
                    y: .value(String(localized: "profile.count"), item.count)
                )
                .foregroundStyle(Color.primary.opacity(0.3).gradient)
                .interpolationMethod(.catmullRom)

                LineMark(
                    x: .value(String(localized: "library.score"), item.score),
                    y: .value(String(localized: "profile.count"), item.count)
                )
                .foregroundStyle(Color.primary)
                .interpolationMethod(.catmullRom)
            }
            .chartXAxis {
                AxisMarks(values: ScoreChartAxis.values(for: data.map(\.score)))
            }
        } else {
            Text("profile.no_score_data").foregroundStyle(.secondary)
        }
    }

    private func formatMinutes(_ mins: Int) -> String {
        let days = mins / 1_440
        let hours = (mins % 1_440) / 60
        if days > 0 {
            return "\(days)d \(hours)h"
        } else {
            return "\(hours)h \(mins % 60)m"
        }
    }
}

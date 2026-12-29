import SwiftUI

struct ThumbnailEpisodeRow: View {
    let number: Int
    var thumbnail: String?
    var title: String?
    var fillerType: String?
    var airdate: String?
    var episodeDescription: String?
    var progress: Double?
    let onTap: () -> Void
    var onMarkWatched: (() -> Void)?
    var onMarkUnwatched: (() -> Void)?
    var onResetProgress: (() -> Void)?
    var onDownload: (() -> Void)?
    var onDeleteDownload: (() -> Void)?
    /// The finished download's file, for Share and Show in Files.
    var downloadedFile: URL?
    var onTryOtherStream: (() -> Void)?
    var isSelectionMode: Bool = false
    var isSelected: Bool = false
    var downloadState: DownloadState?
    var style: Style = .row

    enum Style {
        /// A full-width row: thumbnail, number and title beside it.
        case row
        /// A 16:9 thumbnail with the title under it, for a row that scrolls sideways.
        case card
    }

    @State private var isDescriptionExpanded = false
    @Environment(\.artworkTint) private var tint

    private var isComplete: Bool { (progress ?? 0) >= 0.9 }

    private var adaptiveBackground: Color {
        #if os(iOS)
        Color(uiColor: .systemBackground)
        #elseif os(tvOS)
        Color.clear
        #else
        Color(nsColor: .windowBackgroundColor)
        #endif
    }

    var body: some View {
        switch style {
        case .row: rowBody
        case .card: cardBody
        }
    }

    private var rowBody: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                if isSelectionMode {
                    ZStack {
                        Circle()
                            .strokeBorder(isSelected ? Color.primary : Color.secondary.opacity(0.35), lineWidth: 2)
                            .frame(width: 40, height: 40)
                        if isSelected {
                            Circle()
                                .fill(Color.primary)
                                .frame(width: 40, height: 40)
                            IconView("checkmark")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(adaptiveBackground)
                        }
                    }
                } else {
                    if let thumb = thumbnail {
                        CachedAsyncImage(urlString: thumb)
                            .aspectRatio(16 / 9, contentMode: .fill)
                            .frame(width: 100, height: 56)
                            .overlay(
                                ZStack {
                                    if isComplete {
                                        Color.black.opacity(0.55)
                                        IconView("checkmark")
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(.white)
                                    }
                                }
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    } else {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color.secondary.opacity(0.07))
                                .frame(width: 100, height: 56)
                            
                            Circle()
                                .fill(isComplete ? Color.green : Color.primary)
                                .frame(width: 40, height: 40)
                            
                            if isComplete {
                                IconView("checkmark")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.white)
                            } else {
                                Text("\(number)")
                                    .font(.footnote.weight(.bold))
                                    .foregroundStyle(adaptiveBackground)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.4)
                                    .frame(width: 34)
                            }
                        }
                        .shadow(color: (isComplete ? Color.green : Color.primary).opacity(0.3),
                                radius: 4, y: 2)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("common.episode \(number)")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)

                        if let badge = Self.fillerBadge(for: fillerType) {
                            Text(badge.label)
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(badge.tint)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(badge.tint.opacity(0.15), in: Capsule())
                                .overlay(Capsule().strokeBorder(badge.tint.opacity(0.35), lineWidth: 0.5))
                        }

                        // Selection mode swaps out the thumbnail, and with it the watched tick
                        // and the progress bar. Picking downloads to delete is exactly when it
                        // matters which ones were already watched.
                        if isSelectionMode {
                            if isComplete {
                                Label("detail.watched", icon: "checkmark")
                                    .labelStyle(.titleAndIcon)
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(.green)
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(Color.green.opacity(0.15), in: Capsule())
                            } else if let p = progress, p > 0 {
                                Text("\(Int((p * 100).rounded()))%")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    if let t = title, !t.isEmpty {
                        // Up to four lines: one, then two, still cut titles off beside a
                        // thumbnail that leaves the text column narrow, worse at larger text sizes.
                        Text(t)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(4)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if let dateText = Self.formattedAirdate(airdate) {
                        Text(dateText)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                HStack(spacing: 8) {
                    // Download-state indicator. Shown in selection mode too so the user
                    // can tell at a glance which selected rows are about to be deleted
                    // (downloaded) vs queued for download (not yet downloaded).
                    if let state = downloadState {
                        Group {
                            switch state {
                            case .completed:
                                IconView("arrow.down.circle.fill")
                                    .foregroundStyle(AppTint.mark)
                            case .downloading:
                                ProgressView().controlSize(.small)
                            case .pending:
                                IconView("hourglass")
                                    .foregroundStyle(.secondary)
                            case .paused:
                                IconView("pause.circle.fill")
                                    .foregroundStyle(.secondary)
                            case .failed:
                                IconView("exclamationmark.circle.fill")
                                    .foregroundStyle(.red)
                            }
                        }
                        .font(.system(size: 16))
                    }

                    if !isSelectionMode, let desc = episodeDescription, !desc.isEmpty {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) { isDescriptionExpanded.toggle() }
                        } label: {
                            IconView(isDescriptionExpanded ? "chevron.up" : "chevron.down")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(8)
                                .background(Color.primary.opacity(0.06), in: Circle())
                        }
                        .buttonStyle(.plain)
                    }

                    if !isSelectionMode {
                        IconView("play.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .padding(8)
                            .background(Color.primary.opacity(0.1), in: Circle())
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, (progress ?? 0) > 0 && !isComplete && !isSelectionMode ? 6 : 12)

            if isDescriptionExpanded, let desc = episodeDescription, !desc.isEmpty {
                Text(desc)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if let p = progress, p > 0, !isComplete, !isSelectionMode {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.secondary.opacity(0.15))
                        Capsule()
                            .fill(Color.primary)
                            .frame(width: geo.size.width * p)
                    }
                    .frame(height: 3)
                }
                .frame(height: 3)
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
            }
        }
        .background(
            isSelectionMode && isSelected
                ? Color.primary.opacity(0.08)
                : Color.secondary.opacity(0.07),
            in: RoundedRectangle(cornerRadius: 14)
        )
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .opacity(isSelectionMode && (downloadState == .downloading || downloadState == .pending) ? 0.5 : 1.0)
        .onTapGesture { onTap() }
        .contextMenu { menuItems }
    }

    private var cardBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.secondary.opacity(0.12)
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    if let thumb = thumbnail {
                        CachedAsyncImage(urlString: thumb)
                    } else {
                        Text("\(number)")
                            .font(.largeTitle.weight(.bold))
                            .foregroundStyle(.secondary)
                    }
                }
                .overlay {
                    if isComplete && !isSelectionMode {
                        ZStack {
                            Color.black.opacity(0.5)
                            IconView("checkmark")
                                .font(.title3.weight(.bold))
                                .foregroundStyle(.white)
                        }
                    }
                }
                .overlay(alignment: .bottom) {
                    if let p = progress, p > 0, !isComplete, !isSelectionMode {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(Color.black.opacity(0.45))
                                Rectangle().fill(tint?.accent ?? .white).frame(width: geo.size.width * p)
                            }
                        }
                        .frame(height: 4)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if let badge = Self.fillerBadge(for: fillerType) {
                        Text(badge.label)
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(badge.tint.opacity(0.85), in: Capsule())
                            .padding(8)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    Group {
                        if isSelectionMode {
                            ZStack {
                                Circle()
                                    .fill(isSelected ? Color.white : Color.black.opacity(0.35))
                                Circle()
                                    .strokeBorder(Color.white, lineWidth: 2)
                                if isSelected {
                                    IconView("checkmark")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.black)
                                }
                            }
                            .frame(width: 28, height: 28)
                        } else if let state = downloadState {
                            cardDownloadBadge(state)
                        }
                    }
                    .padding(8)
                }
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .strokeBorder(isSelectionMode && isSelected ? Color.primary : Color.white.opacity(0.08),
                                      lineWidth: isSelectionMode && isSelected ? 3 : 0.5)
                )
                .shadow(color: .black.opacity(0.3), radius: 8, y: 4)

            VStack(alignment: .leading, spacing: 3) {
                Text(title.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "common.episode \(number)"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(cardSubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 2)
        }
        .contentShape(Rectangle())
        .opacity(isSelectionMode && (downloadState == .downloading || downloadState == .pending) ? 0.5 : 1.0)
        .onTapGesture { onTap() }
        .contextMenu { menuItems }
        #if os(macOS)
        // The card has no room for the synopsis the row expands to; the pointer gets it instead.
        .help(episodeDescription ?? "")
        #endif
    }

    /// "Episode 3", with the air date when there is one.
    private var cardSubtitle: String {
        let hasTitle = !(title ?? "").isEmpty
        let date = Self.formattedAirdate(airdate)
        let parts = [hasTitle ? String(localized: "common.episode \(number)") : nil, date].compactMap { $0 }
        return parts.isEmpty ? " " : parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func cardDownloadBadge(_ state: DownloadState) -> some View {
        Group {
            switch state {
            case .completed: IconView("arrow.down.circle.fill")
            case .downloading: ProgressView().controlSize(.small).tint(.white)
            case .pending: IconView("hourglass")
            case .paused: IconView("pause.circle.fill")
            case .failed: IconView("exclamationmark.circle.fill").foregroundStyle(.red)
            }
        }
        .font(.system(size: 14, weight: .semibold))
        .foregroundStyle(.white)
        .frame(width: 28, height: 28)
        .background(Color.black.opacity(0.5), in: Circle())
    }

    @ViewBuilder
    private var menuItems: some View {
        if !isSelectionMode {
            if isComplete {
                Button { onMarkUnwatched?() } label: {
                    Label("detail.mark_as_unwatched", icon: "xmark.circle")
                }
            } else {
                Button { onMarkWatched?() } label: {
                    Label("detail.mark_as_watched", icon: "checkmark.circle")
                }
            }
            if let onTryOtherStream {
                Divider()
                Button { onTryOtherStream() } label: {
                    Label("detail.change_stream", icon: "arrow.triangle.2.circlepath")
                }
            }
            if let onResetProgress, progress != nil {
                Divider()
                Button(role: .destructive) { onResetProgress() } label: {
                    Label("detail.reset_progress", icon: "arrow.counterclockwise")
                }
            }
            if let onDownload {
                Divider()
                Button { onDownload() } label: {
                    Label("detail.download_episode", icon: "arrow.down.circle")
                }
                .disabled(downloadState == .completed || downloadState == .downloading || downloadState == .pending)
            }
            #if !os(tvOS)
            if let downloadedFile {
                Divider()
                DownloadFileMenuItems(file: downloadedFile)
            }
            #endif
            if let onDeleteDownload {
                Divider()
                Button(role: .destructive) { onDeleteDownload() } label: {
                    Label("detail.delete_download", icon: "trash")
                }
            }
        }
    }

    /// Filler classifications we surface as a badge. Only `filler` and `mixed-manga`
    /// get badged; canon/unknown/nil are intentionally not shown.
    enum FillerBadge: Equatable {
        case filler
        case mixed

        var label: String {
            switch self {
            case .filler: return String(localized: "detail.filler")
            case .mixed:  return String(localized: "detail.mixed")
            }
        }
        var tint: Color {
            switch self {
            case .filler: return .red
            case .mixed:  return .orange
            }
        }
    }

    /// Maps an Anira `filler_type` value to a badge, or nil when no badge should show.
    static func fillerBadge(for fillerType: String?) -> FillerBadge? {
        switch fillerType {
        case "filler":      return .filler
        case "mixed-manga": return .mixed
        default:            return nil
        }
    }

    /// Formats an Anira `airdate` ("yyyy-MM-dd") the way `locale` writes a date (e.g. "Oct 3, 2002"),
    /// or nil when absent/unparseable. In UTC, so the day never shifts.
    static func formattedAirdate(_ raw: String?, locale: Locale = .current) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        let input = DateFormatter()
        input.locale = Locale(identifier: "en_US_POSIX")
        input.timeZone = TimeZone(identifier: "UTC")
        input.dateFormat = "yyyy-MM-dd"
        guard let date = input.date(from: raw) else { return nil }
        let output = DateFormatter()
        output.locale = locale
        output.timeZone = TimeZone(identifier: "UTC")
        // "Mar 4, 2025" in English, the reader's own order elsewhere.
        output.setLocalizedDateFormatFromTemplate("MMMdyyyy")
        return output.string(from: date)
    }
}

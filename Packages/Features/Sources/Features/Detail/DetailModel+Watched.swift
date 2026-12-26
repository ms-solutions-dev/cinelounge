import Core
import Flows
import Foundation

/// "What have you watched?" — whole series and single seasons (AP98).
extension DetailModel {

    /// Whether the checkmark button opens the window instead of marking at once.
    ///
    /// **Only with at least two seasons.** With one, the window would offer the same thing
    /// twice, and the press can be taken back with a second one.
    public var choosesSeasons: Bool {
        guard item.kind == .series else { return false }
        return seasons.count > 1 || Set(episodes.compactMap(\.seasonNumber)).count > 1
    }

    /// Whether every episode of this season is watched — the checkmark in the season row.
    public nonisolated static func isFinished(_ season: MediaItem) -> Bool {
        season.unplayedCount == 0 && season.episodeCount != 0
    }

    /// Fetches the episodes of all seasons for the window.
    ///
    /// **Per season and not `episodes(of:)`:** the row and the mark hang on the season's own
    /// identifier, and a portal numbers its seasons differently from what the list says. A
    /// season that does not answer is missing in the window instead of standing there empty.
    public func loadWatchedSeasons() async {
        guard item.kind == .series else { return }
        guard !seasons.isEmpty else {
            watchedSeasons = Self.board(flat: episodes)
            return
        }
        let source = self.source
        let answers = await withTaskGroup(of: (String, [MediaItem]?).self) { group in
            for season in seasons {
                group.addTask { (season.id, try? await source.children(of: season.id)) }
            }
            var all: [String: [MediaItem]] = [:]
            for await (id, children) in group { all[id] = children }
            return all
        }
        guard !Task.isCancelled else { return }
        watchedSeasons = WatchedSeasons(
            seasons: seasons.map { season in
                WatchedSeasons.Season(
                    id: season.id, label: season.title,
                    isExtra: ContinueWatching.seasonNumber(season) == 0,
                    episodes: filter(answers[season.id] ?? []).map(Self.entry))
            })
        applyCounts()
    }

    /// The seasons of a series whose source lists its episodes in one go (IPTV).
    nonisolated static func board(flat episodes: [MediaItem]) -> WatchedSeasons {
        let grouped = Dictionary(grouping: episodes) { $0.seasonNumber ?? 0 }
        return WatchedSeasons(
            seasons: grouped.keys.sorted().map { number in
                WatchedSeasons.Season(
                    id: String(number),
                    label: AppLanguageSetting.text("detail.watched.season \(number)"),
                    isExtra: number == 0, episodes: (grouped[number] ?? []).map(entry))
            })
    }

    nonisolated private static func entry(_ episode: MediaItem) -> WatchedSeasons.Episode {
        WatchedSeasons.Episode(id: episode.id, seen: episode.progress?.isWatched == true)
    }

    /// Sets or clears the mark on whole seasons.
    ///
    /// **The display goes first, the marks go out one after the other.** Whoever ticks off
    /// three seasons in a row presses faster than a portal answers; two marks at once would
    /// overtake each other. If one fails, the state is fetched again instead of guessed.
    public func setWatched(_ isWatched: Bool, seasons ids: Set<String>) async {
        guard let before = watchedSeasons else { return }
        let after = before.marking(ids, seen: isWatched)
        guard after != before else { return }
        watchedSeasons = after
        watchedMarkFailed = false
        applyCounts()

        let previous = watchedMarking
        let task = Task {
            await previous?.value
            do {
                try await send(isWatched, ids: ids, before: before, after: after)
            } catch {
                Diagnostics.defect(
                    "Watched mark not set: \(Diagnostics.explain(error))", since: nil,
                    area: "Oberfläche")
                await loadWatchedSeasons()
                watchedMarkFailed = true
            }
        }
        watchedMarking = task
        await task.value
        guard watchedMarking == task else { return }
        watchedMarking = nil
        await reloadEpisodes()
        if isWatched, let season = selectedSeason { await moveToFirstOpenSeason(from: season) }
    }

    private func send(
        _ isWatched: Bool, ids: Set<String>, before: WatchedSeasons, after: WatchedSeasons
    ) async throws {
        func changed(_ season: WatchedSeasons.Season) -> [String] {
            season.episodes.filter { $0.seen != isWatched }.map(\.id)
        }
        let affected = before.seasons.filter { ids.contains($0.id) }
        // **The whole series only when nothing is missing in the window** — otherwise the
        // server would mark a season nobody saw here.
        let isComplete = seasons.isEmpty || before.seasons.count == seasons.count
        let isWhole = isWatched ? after.isFinished : after.watched == 0
        if isComplete, isWhole {
            try await source.setPlayed(
                isWatched, forEpisodes: affected.flatMap(changed), of: item.id,
                container: item.id)
            return
        }
        for season in affected {
            try await source.setPlayed(
                isWatched, forEpisodes: changed(season), of: item.id,
                container: seasons.isEmpty ? nil : season.id)
        }
    }

    /// Carries the window's counts into the season row and the series' own mark.
    private func applyCounts() {
        guard let board = watchedSeasons else { return }
        for index in seasons.indices {
            guard let season = board.season(seasons[index].id) else { continue }
            seasons[index].unplayedCount = season.open
        }
        item.unplayedCount = board.total - board.watched
    }

    /// Keeps the open count of the shown season in step with its episodes.
    func countSelectedSeason() {
        guard !episodes.isEmpty, let index = seasons.firstIndex(where: { $0.id == selectedSeason?.id })
        else { return }
        seasons[index].unplayedCount = episodes.filter { $0.progress?.isWatched != true }.count
    }

    /// Moves on when the shown season is finished and a later answer knows an open one.
    ///
    /// **Portals say nothing about progress per season**, so their page opens on season 1 —
    /// and "Play" offered its first episode again although it had long been watched. Only then are
    /// the other seasons fetched; whoever chooses a season in the meantime keeps it.
    func moveToFirstOpenSeason(from shown: MediaItem) async {
        guard seasons.count > 1, selectedSeason?.id == shown.id, !episodes.isEmpty,
            episodes.allSatisfy({ $0.progress?.isWatched == true })
        else { return }
        if watchedSeasons == nil {
            guard seasons.contains(where: { $0.unplayedCount == nil }) else { return }
            await loadWatchedSeasons()
        }
        guard selectedSeason?.id == shown.id, let open = watchedSeasons?.firstOpen,
            let target = seasons.first(where: { $0.id == open.id })
        else { return }
        await selectSeason(target)
    }
}

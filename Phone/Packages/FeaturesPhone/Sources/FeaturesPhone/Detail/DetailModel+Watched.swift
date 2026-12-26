import Core
import Diagnose
import Flows
import Foundation

/// "What have you watched?" — whole series and single seasons, as on the TV (AP98).
extension DetailModel {

    /// The seasons with their marks — `nil` for a film and for a series without episodes.
    public var watchedSeasons: WatchedSeasons? {
        guard content?.isSeries == true else { return nil }
        let board = WatchedSeasons(
            seasons: seasons.map { season in
                WatchedSeasons.Season(
                    id: String(season.id), label: season.label, isExtra: season.id == 0,
                    episodes: season.episodes.map { .init(id: $0.id, seen: $0.seen) })
            })
        return board.seasons.isEmpty ? nil : board
    }

    /// Whether the checkmark opens the sheet instead of marking at once — only with at least two
    /// seasons, as on the TV.
    public var choosesSeasons: Bool { (watchedSeasons?.seasons.count ?? 0) > 1 }

    /// Sets or clears the mark on whole seasons.
    ///
    /// **The display goes first, the marks go out one after the other** — as on the TV. If one
    /// fails, the page is fetched again: which part of it arrived, only the source knows.
    public func setWatched(_ isWatched: Bool, seasons ids: Set<String>) async {
        guard let source, let state = content, let before = watchedSeasons else { return }
        let after = before.marking(ids, seen: isWatched)
        guard after != before || state.seen != after.isFinished else { return }
        let affected = before.seasons.filter { ids.contains($0.id) }
        var shown = Self.withMarks(
            state, seen: isWatched, on: Set(affected.flatMap(\.episodes).map(\.id)))
        shown.seen = after.isFinished
        content = shown
        watchedMarkFailed = false

        let containers = Dictionary(
            uniqueKeysWithValues: state.seasons.map { (String($0.id), $0.container) })
        let series = identifier
        let isWhole = isWatched ? after.isFinished : after.watched == 0
        func changed(_ season: WatchedSeasons.Season) -> [String] {
            season.episodes.filter { $0.seen != isWatched }.map(\.id)
        }
        let orders: [(episodes: [String], container: String?)] =
            isWhole
            ? [(affected.flatMap(changed), series)]
            : affected.map { (changed($0), containers[$0.id] ?? nil) }

        let previous = watchedMarking
        let task = Task {
            await previous?.value
            do {
                for order in orders {
                    try await source.set(
                        seen: isWatched, forEpisodes: order.episodes, of: series,
                        container: order.container)
                }
            } catch {
                Diagnose.error(.network, "Season mark not set", error)
                if let fresh = try? await source.detailInfo(zu: series) {
                    content = content?.taking(marksFrom: fresh)
                } else {
                    content = state
                }
                watchedMarkFailed = true
            }
        }
        watchedMarking = task
        await task.value
        guard watchedMarking == task else { return }
        watchedMarking = nil
        await fetchNext()
    }

    /// The main button after marks have changed — otherwise it would keep offering an
    /// episode that has just been ticked off.
    func fetchNext() async {
        guard content?.isSeries == true, let source,
            let next = await source.next(ofSeries: identifier)
        else { return }
        content?.next = next
    }
}

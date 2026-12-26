import Core
import Foundation
import Testing

@testable import Features

/// A series with two seasons that keeps its marks like a server.
final class WatchedSeriesDouble: ContentSource, @unchecked Sendable {
    let displayName = "Doppel"
    let canStartAtOffset = false
    let tracksStateItself = true
    func imageURL(itemID: String, kind: ImageKind, width: Int, tag: String?) -> URL? { nil }
    func libraries() async throws -> [Core.Library] { [] }
    func items(in library: Core.Library.ID, filter: ItemFilter) async throws -> [MediaItem] { [] }
    func resumable(limit: Int) async throws -> [MediaItem] { [] }
    func segments(for itemID: String) async throws -> [MediaSegment] { [] }
    func report(progress: PlaybackProgress, for itemID: String, isPaused: Bool) async throws {}
    func setFavorite(_ isFavorite: Bool, for itemID: String) async throws {}
    func favorites() async throws -> [MediaItem] { [] }
    func listChanges() async -> AsyncStream<Void> { AsyncStream { $0.finish() } }
    func streamURL(for itemID: String, decision: PlaybackDecision) async throws -> URL {
        throw URLError(.badURL)
    }

    struct Refused: Error {}

    private let lock = NSLock()
    private var seen: Set<String>
    private var sent: [(episodes: [String], container: String?)] = []
    private let refuses: Bool
    /// `false`: as with a portal, which says nothing about progress per season.
    private let countsSeasons: Bool

    init(seen: Set<String> = [], countsSeasons: Bool = true, refuses: Bool = false) {
        self.seen = seen
        self.countsSeasons = countsSeasons
        self.refuses = refuses
    }

    var orders: [(episodes: [String], container: String?)] { lock.withLock { sent } }

    func item(id: String) async throws -> MediaItem {
        MediaItem(id: id, kind: .series, title: "Nebelwacht")
    }

    func children(of itemID: String) async throws -> [MediaItem] {
        lock.withLock {
            guard itemID == "nebel" else { return episodes(itemID) }
            return ["s1", "s2"].enumerated().map { index, id in
                var season = MediaItem(id: id, kind: .season, title: "Staffel \(index + 1)")
                season.seasonNumber = index + 1
                if countsSeasons { season.unplayedCount = 2 - seen.filter { $0.hasPrefix(id) }.count }
                return season
            }
        }
    }

    private func episodes(_ season: String) -> [MediaItem] {
        [1, 2].map { number in
            let id = "\(season)e\(number)"
            var episode = MediaItem(id: id, kind: .episode, title: id)
            episode.progress = PlaybackProgress(position: 0, duration: 100, isWatched: seen.contains(id))
            return episode
        }
    }

    func setPlayed(_ isPlayed: Bool, for itemID: String) async throws {}

    func setPlayed(
        _ isPlayed: Bool, forEpisodes episodes: [String], of series: String, container: String?
    ) async throws {
        if refuses { throw Refused() }
        lock.withLock {
            sent.append((episodes, container))
            if isPlayed { seen.formUnion(episodes) } else { seen.subtract(episodes) }
        }
    }
}

/// "What have you watched?" on the TV (AP98).
@Suite("Watched seasons on the detail page")
@MainActor
struct WatchedSeasonsModelTests {

    private func model(_ source: WatchedSeriesDouble) async -> DetailModel {
        let model = DetailModel(
            source: source, item: MediaItem(id: "nebel", kind: .series, title: "Nebelwacht"))
        await model.load()
        await model.loadWatchedSeasons()
        return model
    }

    @Test("A season is sent as one container, gets its checkmark, and Play moves on")
    func oneSeason() async {
        let source = WatchedSeriesDouble()
        let model = await model(source)
        #expect(model.choosesSeasons)

        await model.setWatched(true, seasons: ["s1"])

        #expect(source.orders.map(\.container) == ["s1"])
        #expect(source.orders.first?.episodes == ["s1e1", "s1e2"])
        #expect(model.seasons.map(DetailModel.isFinished) == [true, false])
        #expect(!model.isWatched)
        #expect(model.playbackTarget?.id == "s2e1")
    }

    @Test("The last open season completes the series: one order for all of it")
    func completes() async {
        let source = WatchedSeriesDouble(seen: ["s1e1", "s1e2", "s2e1"])
        let model = await model(source)
        await model.setWatched(true, seasons: ["s2"])
        #expect(source.orders.map(\.container) == ["nebel"])
        #expect(source.orders.first?.episodes == ["s2e2"])
        #expect(model.isWatched)
    }

    @Test("Taking one season back leaves the other alone")
    func takesBack() async {
        let source = WatchedSeriesDouble(seen: ["s1e1", "s1e2", "s2e1", "s2e2"])
        let model = await model(source)
        await model.setWatched(false, seasons: ["s1"])
        #expect(source.orders.map(\.container) == ["s1"])
        #expect(model.seasons.map(DetailModel.isFinished) == [false, true])
        #expect(!model.isWatched)
    }

    @Test("A refused mark disappears again and says so")
    func refused() async {
        let model = await model(WatchedSeriesDouble(refuses: true))
        await model.setWatched(true, seasons: ["s1"])
        #expect(model.watchedMarkFailed)
        #expect(model.watchedSeasons?.watched == 0)
        #expect(model.seasons.map(DetailModel.isFinished) == [false, false])
    }

    @Test("A portal series with a finished first season opens on the second")
    func portalOpensOnOpenSeason() async {
        let source = WatchedSeriesDouble(seen: ["s1e1", "s1e2"], countsSeasons: false)
        let model = DetailModel(
            source: source, item: MediaItem(id: "nebel", kind: .series, title: "Nebelwacht"))
        await model.load()
        #expect(model.selectedSeason?.id == "s2")
        #expect(model.playbackTarget?.id == "s2e1")
    }
}

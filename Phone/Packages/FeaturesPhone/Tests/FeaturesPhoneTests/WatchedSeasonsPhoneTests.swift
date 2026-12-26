import Core
import Foundation
import Testing

@testable import FeaturesPhone

/// "What have you watched?" on the phone (AP98) — the same orders as on the TV.
@Suite("Watched seasons on the phone")
@MainActor
struct WatchedSeasonsPhoneTests {

    final class Double: DetailSource, @unchecked Sendable {
        struct Refused: Error {}
        private let lock = NSLock()
        private var sent: [(episodes: [String], container: String?)] = []
        private let refuses: Bool

        init(refuses: Bool = false) { self.refuses = refuses }

        var orders: [(episodes: [String], container: String?)] { lock.withLock { sent } }

        func detailInfo(zu identifier: String) async throws -> DetailContent {
            DetailContent(
                title: HeroContent(tile: TileContent(id: identifier, title: "Nebelwacht")),
                isSeries: true,
                seasons: [1, 2].map { number in
                    Season(
                        id: number, container: "s\(number)",
                        episodes: [1, 2].map { (episode: Int) in
                            EpisodeInfo(
                                id: "s\(number)e\(episode)", number: episode,
                                title: "Folge \(episode)")
                        })
                })
        }

        func set(
            seen: Bool, forEpisodes episodes: [String], of series: String, container: String?
        ) async throws {
            if refuses { throw Refused() }
            lock.withLock { sent.append((episodes, container)) }
        }

        func next(ofSeries identifier: String) async -> TileContent? {
            TileContent(id: "s2e1", title: "Folge 1")
        }
    }

    private func model(_ source: Double) async -> DetailModel {
        let model = DetailModel(identifier: "nebel", source: source, rule: .pending)
        await model.load()
        return model
    }

    @Test("One season: one order, its episodes ticked, the main button moves on")
    func oneSeason() async {
        let source = Double()
        let model = await model(source)
        #expect(model.choosesSeasons)
        await model.setWatched(true, seasons: ["1"])
        #expect(source.orders.map(\.container) == ["s1"])
        #expect(source.orders.first?.episodes == ["s1e1", "s1e2"])
        #expect(model.seasons.map(\.pending) == [0, 2])
        #expect(model.content?.seen == false)
        #expect(model.content?.next?.id == "s2e1")
    }

    @Test("Both seasons: the series as a whole")
    func wholeSeries() async {
        let source = Double()
        let model = await model(source)
        await model.setWatched(true, seasons: ["1", "2"])
        #expect(source.orders.map(\.container) == ["nebel"])
        #expect(model.content?.seen == true)
    }

    @Test("A refused mark disappears again and says so")
    func refused() async {
        let model = await model(Double(refuses: true))
        await model.setWatched(true, seasons: ["1"])
        #expect(model.watchedMarkFailed)
        #expect(model.seasons.map(\.pending) == [2, 2])
    }
}

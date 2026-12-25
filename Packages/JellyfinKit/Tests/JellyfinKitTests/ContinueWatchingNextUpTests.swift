import Core
import Foundation
import JellyfinAPI
import Testing

@testable import JellyfinKit

/// AP95, 2026-12-06: a finished episode vanished from "Continue Watching" even when the
/// series went on. The row now also carries the next episode of each series watched in the
/// last 30 days — merged with the started titles, never twice, newest first.
@Suite("Continue Watching carries the next episode")
struct ContinueWatchingNextUpTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func episode(
        _ id: String, series: String, watched: Date? = nil, position: TimeInterval? = nil
    ) -> MediaItem {
        var item = MediaItem(id: id, kind: .episode, title: id, seriesID: series)
        item.lastWatched = watched
        if let position {
            item.progress = PlaybackProgress(position: position, duration: 1_400)
        }
        return item
    }

    @Test("A due episode joins the row and is marked")
    func dueJoins() {
        let row = JellyfinSource.continuing(
            started: [], due: [episode("glimmer-s1e5", series: "glimmer")],
            lastPlayed: ["glimmer": Self.now], limit: 10)

        #expect(row.map(\.id) == ["glimmer-s1e5"])
        #expect(row.first?.isNextUp == true)
        #expect(row.first?.progress == nil)
        #expect(row.first?.lastWatched == Self.now)
    }

    @Test("A started episode of the same series wins")
    func startedWins() {
        let started = episode(
            "glimmer-s1e5", series: "glimmer", watched: Self.now, position: 300)
        let row = JellyfinSource.continuing(
            started: [started],
            due: [episode("glimmer-s1e5", series: "glimmer"), episode("glimmer-s1e6", series: "glimmer")],
            lastPlayed: ["glimmer": Self.now], limit: 10)

        #expect(row.map(\.id) == ["glimmer-s1e5"])
        #expect(row.first?.isNextUp != true)
        #expect(row.first?.progress != nil)
    }

    @Test("A series just finished stands before an old start")
    func newestFirst() {
        let oldStart = episode(
            "harbour-s2e1", series: "harbour", watched: Self.now.addingTimeInterval(-86_400 * 9),
            position: 600)
        let row = JellyfinSource.continuing(
            started: [oldStart], due: [episode("glimmer-s1e6", series: "glimmer")],
            lastPlayed: ["glimmer": Self.now.addingTimeInterval(-3_600)], limit: 10)

        #expect(row.map(\.id) == ["glimmer-s1e6", "harbour-s2e1"])
    }

    @Test("The limit counts after merging")
    func limitAfterMerge() {
        let due = (1...5).map { episode("show\($0)-s1e2", series: "show\($0)") }
        let lastPlayed = Dictionary(
            uniqueKeysWithValues: (1...5).map { ("show\($0)", Self.now.addingTimeInterval(Double(-$0) * 60)) }
        )
        let row = JellyfinSource.continuing(started: [], due: due, lastPlayed: lastPlayed, limit: 3)

        #expect(row.map(\.id) == ["show1-s1e2", "show2-s1e2", "show3-s1e2"])
    }

    @Test("Per series the newest play date counts")
    func lastPlayedPerSeries() throws {
        let json = #"""
            [
              {"Id":"a","SeriesId":"glimmer","UserData":{"LastPlayedDate":"2026-12-01T20:00:00Z"}},
              {"Id":"b","SeriesId":"glimmer","UserData":{"LastPlayedDate":"2026-12-03T21:00:00Z"}},
              {"Id":"c","SeriesId":"harbour","UserData":{"LastPlayedDate":"2026-11-20T18:00:00Z"}},
              {"Id":"d","UserData":{"LastPlayedDate":"2026-12-05T18:00:00Z"}}
            ]
            """#
        let dtos = try JellyfinDecoder.make().decode([BaseItemDto].self, from: Data(json.utf8))
        let newest = JellyfinSource.lastPlayedBySeries(dtos)

        #expect(newest.count == 2)
        #expect(newest["glimmer"] == ISO8601DateFormatter().date(from: "2026-12-03T21:00:00Z"))
        #expect(newest["harbour"] == ISO8601DateFormatter().date(from: "2026-11-20T18:00:00Z"))
    }
}

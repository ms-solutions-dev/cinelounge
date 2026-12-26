import Core
import Foundation
import Testing

@testable import PortalKit

/// AP95, 2026-12-06: "Continue Watching" carries the next episode of a series — also for the
/// portals. The CL-Server hands due episodes out with `next_up`, series watched to their end
/// under `waiting`; the app reports both with the same word.
@Suite("Continue Watching: the next episode from the CL-Server")
struct NextUpPortalTests {
    private func reader() -> JSONDecoder {
        let reader = JSONDecoder()
        reader.keyDecodingStrategy = .custom { path in
            DialectKey(PortalDialect.cinelounge.key(path: path))
        }
        return reader
    }

    private let answer = #"""
        {"resumable": [
           {"key": "ahorn:wellenreiter-s1e5", "portal": "ahorn", "title": "Folge 5", "year": null,
            "address": "e5", "kind": "episode", "image": null, "language": null,
            "series": "portal:ahorn:wellenreiter", "position_s": 0, "duration_s": 0,
            "fraction": null, "remaining_s": null, "watched": false, "favorite": false,
            "next_up": true, "changed": 1800000000},
           {"key": "ahorn:krimireihe", "portal": "ahorn", "title": "Krimireihe", "year": 2024,
            "address": "k", "kind": "movie", "image": null, "language": null, "series": null,
            "position_s": 600, "duration_s": 5400, "fraction": 0.1111, "remaining_s": 4800,
            "watched": false, "favorite": false, "next_up": false, "changed": 1799990000}
         ],
         "waiting": [
           {"key": "ahorn:sturmhof-s2e8", "portal": "ahorn", "title": "Folge 8", "year": null,
            "address": "s8", "kind": "episode", "image": null, "language": null,
            "series": "portal:ahorn:sturmhof", "position_s": 2960, "duration_s": 3000,
            "fraction": 0.9867, "remaining_s": 40, "watched": true, "favorite": false,
            "next_up": true, "changed": 1799900000}
         ]}
        """#

    @Test("A due episode arrives marked and without a bar")
    func dueEpisode() throws {
        let read = try reader().decode(BridgeReply.ContinueWatching.self, from: Data(answer.utf8))
        let items = read.continueWatching.map { $0.asMediaItem() }

        #expect(items[0].isNextUp == true)
        #expect(items[0].progress == nil)
        #expect(items[0].seriesID == "portal:ahorn:wellenreiter")
        // A started film stays what it was.
        #expect(items[1].isNextUp != true)
        #expect(items[1].progress?.position == 600)
    }

    @Test("Series waiting for a new episode come apart from the rows")
    func waitingApart() throws {
        let read = try reader().decode(BridgeReply.ContinueWatching.self, from: Data(answer.utf8))
        #expect(read.continueWatching.count == 2)
        #expect(read.waiting?.map(\.key) == ["ahorn:sturmhof-s2e8"])
    }

    @Test("An older server without the fields is read as before")
    func olderServer() throws {
        let old =
            #"{"resumable": [{"key": "ahorn:x", "portal": "ahorn", "title": "X", "address": "x", "position_s": 90, "duration_s": 1800, "watched": false, "favorite": false}]}"#
        let read = try reader().decode(BridgeReply.ContinueWatching.self, from: Data(old.utf8))
        #expect(read.waiting == nil)
        #expect(read.continueWatching.first?.asMediaItem().isNextUp == nil)
    }

    // ── The connection: the end of an episode reaches the server ─────────────

    /// One answer for every route — the list of a series with two episodes. `kinder` reads
    /// it as the children, `POST /state` ignores it.
    private static let seriesList = #"""
        {"portal": "ahorn", "items": [
          {"title": "Wellenreiter", "address": "w", "kind": "series", "key": "ahorn:wellenreiter",
           "languages": [], "has_children": true},
          {"title": "Folge 1", "address": "w1", "kind": "episode", "key": "ahorn:wellenreiter-1",
           "languages": [], "has_children": false},
          {"title": "Folge 2", "address": "w2", "kind": "episode", "key": "ahorn:wellenreiter-2",
           "languages": [], "has_children": false}
        ]}
        """#

    private func sourceWithSeries() async throws -> (PortalSource, Stub.Wire, [MediaItem]) {
        let wire = Stub.setUp(status: 200, data: Data(Self.seriesList.utf8))
        let source = PortalSource(
            bridge: PortalBridge(
                basis: wire.basis, dialect: .cinelounge, trait: "geraet", session: Stub.session))
        let seriesID = PortalItemID(portal: "ahorn", key: "ahorn:wellenreiter", address: "w").identifier
        // Twice: the first reading makes the series known, the second hands it to its episodes.
        _ = try await source.children(of: seriesID)
        let items = try await source.children(of: seriesID)
        return (source, wire, items.filter { $0.kind == .episode })
    }

    private func reports(_ wire: Stub.Wire) -> [[String: Any]] {
        wire.requestJoin
            .filter { $0.method == "POST" && $0.route == "/state" }
            .compactMap {
                $0.bodyContent.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            }
    }

    @Test("The end of an episode reports the next one as due")
    func endReportsNext() async throws {
        let (source, wire, episodes) = try await sourceWithSeries()
        try await source.report(
            progress: PlaybackProgress(position: 960, duration: 1_000), for: episodes[0].id, isPaused: false)
        // The credits go on reporting — the next one is announced once.
        try await source.report(
            progress: PlaybackProgress(position: 980, duration: 1_000), for: episodes[0].id, isPaused: false)

        let due = reports(wire).filter { $0["next_up"] as? Bool == true }
        #expect(due.count == 1)
        #expect(due.first?["key"] as? String == "ahorn:wellenreiter-2")
        #expect(due.first?["series"] as? String != nil)
    }

    /// The series carried the mark, its episodes stayed open (AP98).
    @Test("A series marked as watched marks its episodes and asks for the next one once")
    func seriesMarksEpisodes() async throws {
        let (source, wire, _) = try await sourceWithSeries()
        let seriesID = PortalItemID(portal: "ahorn", key: "ahorn:wellenreiter", address: "w").identifier
        try await source.setPlayed(true, for: seriesID)

        let seen = reports(wire).filter { $0["watched"] as? Bool == true }
        #expect(
            seen.compactMap { $0["key"] as? String } == [
                "ahorn:wellenreiter-1", "ahorn:wellenreiter-2", "ahorn:wellenreiter",
            ])
        #expect(reports(wire).filter { $0["next_up"] as? Bool == true }.count == 1)
    }

    @Test("An open season takes the mark off the series")
    func openSeasonClearsSeries() async throws {
        let (source, wire, episodes) = try await sourceWithSeries()
        let seriesID = PortalItemID(portal: "ahorn", key: "ahorn:wellenreiter", address: "w").identifier
        try await source.setPlayed(
            false, forEpisodes: [episodes[0].id], of: seriesID, container: "staffel")
        #expect(
            reports(wire).filter { $0["watched"] as? Bool == false }
                .compactMap { $0["key"] as? String } == [
                    "ahorn:wellenreiter-1", "ahorn:wellenreiter",
                ])
    }

    @Test("Before the end nothing is announced")
    func midwayNothing() async throws {
        let (source, wire, episodes) = try await sourceWithSeries()
        try await source.report(
            progress: PlaybackProgress(position: 500, duration: 1_000), for: episodes[0].id, isPaused: false)
        #expect(reports(wire).allSatisfy { $0["next_up"] == nil })
    }

    @Test("The last episode marks itself: watched up to here")
    func lastMarksItself() async throws {
        let (source, wire, episodes) = try await sourceWithSeries()
        try await source.report(
            progress: PlaybackProgress(position: 990, duration: 1_000), for: episodes[1].id, isPaused: false)

        let due = reports(wire).filter { $0["next_up"] as? Bool == true }
        #expect(due.map { $0["key"] as? String } == ["ahorn:wellenreiter-2"])
    }

    @Test("A new episode after the last one becomes due — asked at most every six hours")
    func newEpisodeAfterTheLast() async throws {
        let (source, wire, _) = try await sourceWithSeries()
        let seriesID = PortalItemID(portal: "ahorn", key: "ahorn:wellenreiter", address: "w").identifier
        // Episode 1 was the last one when it was watched; now the list has episode 2.
        let waiting = try reader().decode(
            BridgeReply.ProgressRow.self,
            from: Data(
                #"""
                {"key": "ahorn:wellenreiter-1", "portal": "ahorn", "title": "Folge 1", "address": "w1",
                 "kind": "episode", "series": "\#(seriesID)", "position_s": 990, "duration_s": 1000,
                 "watched": true, "favorite": false, "next_up": true}
                """#.utf8))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        await source.askWaiting([waiting], now: now)

        let marks = reports(wire).compactMap { r -> String? in
            guard let key = r["key"] as? String, let mark = r["next_up"] as? Bool else { return nil }
            return "\(key)=\(mark)"
        }
        #expect(marks == ["ahorn:wellenreiter-2=true", "ahorn:wellenreiter-1=false"])

        // An hour later the same series is not asked again.
        let before = wire.requestJoin.count
        await source.askWaiting([waiting], now: now.addingTimeInterval(3_600))
        #expect(wire.requestJoin.count == before)
    }

    @Test("The report carries next_up under the server's word")
    func reportWord() throws {
        #expect(PortalDialect.cinelounge.outgoingKey(path: [DialectKey("naechste_folge")]) == "next_up")
        #expect(PortalDialect.bridge.outgoingKey(path: [DialectKey("naechste_folge")]) == "naechste_folge")
    }
}

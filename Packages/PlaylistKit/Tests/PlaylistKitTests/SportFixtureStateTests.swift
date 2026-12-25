import Core
import Foundation
import ImageIO
import SQLite3
import Sport
import Testing

@testable import PlaylistKit

/// **State, crests and the night of the source** (AP96): what ESPN says about a game beyond
/// its kickoff, and the day boundary of the American calendar. Teams are invented.
@Suite("Fixture state, crests and day buffer (AP96)")
struct SportFixtureStateTests {

    private static let basketball = SportCompetition.using(path: "basketball/nba")!

    /// One ESPN game in the shape of the real answer — reduced to the fields that are read.
    private static func game(
        id: String, date: String, home: String, away: String, status: String, state: String,
        logo: Bool = true
    ) -> String {
        func team(_ name: String) -> String {
            let crest = logo ? #", "logo": "https://a.example.com/crests/\#(name.lowercased()).png""# : ""
            return #"{"displayName": "\#(name)", "shortDisplayName": "\#(name)"\#(crest)}"#
        }
        return """
            {"id": "\(id)", "date": "\(date)",
             "status": {"type": {"name": "\(status)", "state": "\(state)"}},
             "competitions": [{"competitors": [
                {"homeAway": "home", "team": \(team(home))},
                {"homeAway": "away", "team": \(team(away))}]}]}
            """
    }

    private static func answer(_ games: [String]) -> Data {
        Data(#"{"leagues": [{"name": "Nordkorb Liga", "abbreviation": "NKL"}], "events": ["#.utf8)
            + Data(games.joined(separator: ",").utf8) + Data("]}".utf8)
    }

    // MARK: - S1, M9 · The state of the source

    @Test("The state of a game is read, postponed and cancelled games drop out (S1, M9)")
    func stateAndDroppedGames() throws {
        let now = Date(timeIntervalSince1970: 1_796_000_000)
        let data = Self.answer([
            Self.game(
                id: "1", date: "2026-12-06T20:30Z", home: "Dünenkamp", away: "Torvik",
                status: "STATUS_IN_PROGRESS", state: "in"),
            Self.game(
                id: "2", date: "2026-12-06T22:00Z", home: "Lumen", away: "Varda",
                status: "STATUS_POSTPONED", state: "post"),
            Self.game(
                id: "3", date: "2026-12-06T23:00Z", home: "Brisa", away: "Orlo",
                status: "STATUS_CANCELED", state: "post"),
            Self.game(
                id: "4", date: "2026-12-07T00:00Z", home: "Kestrel", away: "Marovia",
                status: "STATUS_SCHEDULED", state: "pre"),
            Self.game(
                id: "5", date: "2026-12-06T18:00Z", home: "Sandvik", away: "Port Ellery",
                status: "STATUS_FINAL", state: "post"),
        ])
        let reply = try #require(ESPNScoreboard.read(data, competition: Self.basketball, now: now))
        #expect(reply.fixtures.map(\.id) == ["espn#1", "espn#4", "espn#5"])
        #expect(reply.fixtures.map(\.state) == [.live, .scheduled, .finished])
        #expect(reply.fixtures.allSatisfy { $0.stateAt == now })
    }

    @Test("Every team brings its crest; a team without one stays without")
    func crests() throws {
        let data = Self.answer([
            Self.game(
                id: "1", date: "2026-12-06T20:30Z", home: "Dünenkamp", away: "Torvik",
                status: "STATUS_SCHEDULED", state: "pre"),
            Self.game(
                id: "2", date: "2026-12-06T21:30Z", home: "Lumen", away: "Varda",
                status: "STATUS_SCHEDULED", state: "pre", logo: false),
        ])
        let reply = try #require(ESPNScoreboard.read(data, competition: Self.basketball))
        #expect(reply.fixtures[0].homeCrest == "https://a.example.com/crests/dünenkamp.png")
        #expect(reply.fixtures[0].awayCrest == "https://a.example.com/crests/torvik.png")
        #expect(reply.fixtures[1].homeCrest == nil)
    }

    // MARK: - M8 · The American day

    @Test("A sync after midnight asks for the previous ESPN day too (M8)")
    func bufferDay() throws {
        let berlin = try #require(TimeZone(identifier: "Europe/Berlin"))
        // 06.12.2026, 00:10 in Berlin.
        let afterMidnight = Date(timeIntervalSince1970: 1_796_512_200)
        let stamps = SportFixtureSource.dayStamps(from: afterMidnight, days: 3, timeZone: berlin)
        #expect(stamps == ["20261205", "20261206", "20261207", "20261208"])
    }

    @Test("The night games survive a sync after midnight (M8)")
    func nightGamesSurvive() async throws {
        let berlin = try #require(TimeZone(identifier: "Europe/Berlin"))
        let afterMidnight = Date(timeIntervalSince1970: 1_796_512_200)
        let night = Self.answer([
            Self.game(
                id: "77", date: "2026-12-06T00:30Z", home: "Dünenkamp", away: "Torvik",
                status: "STATUS_SCHEDULED", state: "pre")
        ])
        let evening = Self.answer([
            Self.game(
                id: "88", date: "2026-12-06T19:30Z", home: "Lumen", away: "Varda",
                status: "STATUS_SCHEDULED", state: "pre")
        ])
        // ESPN files the 00:30Z game under the American day 2026-12-05, the evening game under
        // 2026-12-06.
        let source = SportFixtureSource(fetch: { address in
            guard address.absoluteString.contains("basketball/nba") else { return nil }
            if address.absoluteString.hasSuffix("dates=20261205") { return (night, 200) }
            if address.absoluteString.hasSuffix("dates=20261206") { return (evening, 200) }
            return (Self.answer([]), 200)
        })

        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("night-\(UUID().uuidString)")
        let cache = LiveCache(directory: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        // The sync before midnight stored the night game.
        let beforeMidnight = afterMidnight.addingTimeInterval(-3600)
        let earlier = await source.fixtures(from: beforeMidnight, timeZone: berlin)
        await cache.save(fixtures: earlier.fixtures, of: .espn)

        // **The sync after midnight deletes the source first** (Gegenprüfung SOLL-6): what it
        // saves must carry the night game itself — without the buffer day it would bring only
        // the evening game, and the store would lose the one running right now.
        let outcome = await source.fixtures(from: afterMidnight, timeZone: berlin)
        await cache.save(fixtures: outcome.fixtures, of: .espn)
        let stored = await cache.fixtures(
            from: afterMidnight, to: afterMidnight.addingTimeInterval(24 * 3600))
        #expect(stored.map(\.id).sorted() == ["espn#77", "espn#88"])
    }

    /// **A database of version 10 is lifted** (Gegenprüfung SOLL-4): the dangerous case is the
    /// existing file — `fixtures` without the four columns. Without the stage every save would
    /// fail at `prepare`, and the fixtures would vanish silently.
    @Test("Version 11 lifts a database of version 10 with a stored fixture")
    func versionElevenLiftsTen() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("v10-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded())
        // A full current database, then taken back to version 10: `fixtures` rebuilt without
        // the four columns, one old row inside.
        let fresh = LiveCache(directory: folder)
        _ = await fresh.fixtureCount()
        var db: OpaquePointer?
        let file = folder.appendingPathComponent("cinelounge-live.sqlite")
        #expect(sqlite3_open(file.path, &db) == SQLITE_OK)
        for command in [
            "DROP TABLE fixtures;",
            "CREATE TABLE fixtures (id TEXT PRIMARY KEY, source TEXT NOT NULL, "
                + "slug TEXT NOT NULL, sport TEXT NOT NULL, league TEXT NOT NULL, "
                + "league_short TEXT, home TEXT NOT NULL, away TEXT NOT NULL, home_alt TEXT, "
                + "away_alt TEXT, start INTEGER NOT NULL);",
            "INSERT INTO fixtures VALUES ('espn#old','espn','basketball/nba','basketball',"
                + "'Nordkorb Liga',NULL,'Lumen','Varda',NULL,NULL,\(Int(now.timeIntervalSince1970) + 600));",
            "PRAGMA user_version=10;",
        ] {
            #expect(sqlite3_exec(db, command, nil, nil, nil) == SQLITE_OK)
        }
        sqlite3_close(db)

        let cache = LiveCache(directory: folder)
        let old = await cache.fixtures(from: now, to: now.addingTimeInterval(3600))
        #expect(old.map(\.id) == ["espn#old"])
        #expect(old.first?.state == nil)

        let fixture = SportFixture(
            id: "espn#new", source: .espn, path: "basketball/nba", kind: .basketball,
            league: "Nordkorb Liga", home: "Dünenkamp", away: "Torvik",
            start: now.addingTimeInterval(1200), state: .live, stateAt: now,
            homeCrest: "https://a.example.com/a.png", awayCrest: nil)
        await cache.save(fixtures: [fixture], of: .espn)
        #expect(await cache.fixtures(from: now, to: now.addingTimeInterval(3600)) == [fixture])
    }

    // MARK: - The store

    @Test("State and crests survive the store")
    func stateSurvivesTheStore() async {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("state-\(UUID().uuidString)")
        let cache = LiveCache(directory: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded())
        let fixture = SportFixture(
            id: "espn#9", source: .espn, path: "basketball/nba", kind: .basketball,
            league: "Nordkorb Liga", home: "Dünenkamp", away: "Torvik",
            start: now.addingTimeInterval(1800), state: .live, stateAt: now,
            homeCrest: "https://a.example.com/a.png", awayCrest: "https://a.example.com/b.png")
        await cache.save(fixtures: [fixture], of: .espn)
        let back = await cache.fixtures(from: now, to: now.addingTimeInterval(3600))
        #expect(back == [fixture])
    }

    // MARK: - The crest store

    actor Counter {
        private(set) var asked = 0
        func note() { asked += 1 }
    }

    @Test("A crest is fetched once and then read from disk")
    func crestStore() async {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("crests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let counter = Counter()
        let png = Self.png()
        let store = SportCrestStore(
            folder: folder,
            fetch: { _ in
                await counter.note()
                return png
            })
        let remote = "https://a.example.com/crests/lumen.png"
        #expect(store.file(for: remote) == nil)
        #expect(store.address(for: remote) == URL(string: remote))

        #expect(await store.fetchMissing([remote, remote]) == 1)
        #expect(await store.fetchMissing([remote]) == 0)
        #expect(await counter.asked == 1)
        #expect(store.address(for: remote)?.isFileURL == true)
        #expect(store.address(for: nil) == nil)
    }

    /// A real one-pixel PNG — ImageIO must be able to read what the store keeps.
    static func png() -> Data {
        let context = CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let image = context.makeImage()!
        let bytes = NSMutableData()
        let target = CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(target, image, nil)
        CGImageDestinationFinalize(target)
        return bytes as Data
    }

    /// **Only an image is a crest** (Gegenprüfung SOLL-5): the login page of a Wi-Fi with
    /// status 200 is not stored, and a broken file stored earlier heals on the next sync.
    @Test("A page that is not an image is not stored, a broken file heals")
    func crestStoreKeepsOnlyImages() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("crests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let remote = "https://a.example.com/crests/varda.png"
        let page = SportCrestStore(folder: folder, fetch: { _ in Data("<html>Login</html>".utf8) })
        #expect(await page.fetchMissing([remote]) == 0)
        #expect(page.file(for: remote) == nil)

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let broken = folder.appendingPathComponent(SportCrestStore.fileName(for: remote))
        try Data("<html>Login</html>".utf8).write(to: broken)
        let png = Self.png()
        let healing = SportCrestStore(folder: folder, fetch: { _ in png })
        #expect(await healing.fetchMissing([remote]) == 1)
        #expect(try Data(contentsOf: broken) == png)
    }

    @Test("ESPN logos are fetched in the scaled version")
    func crestFetchAddress() throws {
        let logo = try #require(URL(string: "https://a.espncdn.com/i/teamlogos/soccer/500/133.png"))
        let scaled = SportCrestStore.fetchAddress(for: logo).absoluteString
        #expect(scaled.hasPrefix("https://a.espncdn.com/combiner/i?img=/i/teamlogos/soccer/500/133.png"))
        #expect(scaled.contains("h=160") && scaled.contains("w=160"))
        let other = try #require(URL(string: "https://a.example.com/crests/lumen.png"))
        #expect(SportCrestStore.fetchAddress(for: other) == other)
    }

    @Test("The file name of a crest is the same in every program run")
    func crestFileName() {
        let name = SportCrestStore.fileName(for: "https://a.example.com/crests/lumen.png")
        #expect(name == SportCrestStore.fileName(for: "https://a.example.com/crests/lumen.png"))
        #expect(name.hasSuffix(".png"))
        #expect(name != SportCrestStore.fileName(for: "https://a.example.com/crests/varda.png"))
    }
}

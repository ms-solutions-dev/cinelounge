import Core
import Foundation
import Sport
import Testing

@testable import Flows

/// **Window, filter and order of the schedule — one rule for both devices** (AP58 R5,
/// finding L4).
@Suite("Sports schedule")
struct SportScheduleTests {

    private static let now = Date(timeIntervalSince1970: 1_790_000_000)

    private static func event(
        _ title: String, _ kind: SportKind = .football, from offset: TimeInterval
    ) -> SportEvent {
        let start = now.addingTimeInterval(offset)
        return SportEvent(
            id: "\(kind.rawValue)-\(title)", kind: kind, competition: nil, title: title,
            start: start, end: start.addingTimeInterval(7200), epgIDs: ["e"])
    }

    @Test("The window is that of the TV")
    func window() {
        #expect(SportsSchedule.window(now: Self.now) == SportWindow.span(now: Self.now))
    }

    @Test("The read cadence is the full hour")
    func readInterval() {
        let cadence = SportsSchedule.readInterval(um: Self.now)
        #expect(cadence <= Self.now)
        #expect(Self.now.timeIntervalSince(cadence) < SportWindow.cadence)
        #expect(cadence.timeIntervalSince1970.truncatingRemainder(dividingBy: SportWindow.cadence) == 0)
    }

    @Test("A switched-off sport is missing from the list and among the sports")
    func filter() {
        var choice = SportFilterSettings()
        choice.toggle(.tennis)
        let all = [
            Self.event("Match", .tennis, from: 60), Self.event("Spiel", from: 120),
            Self.event("Korb", .basketball, from: 180),
        ]
        #expect(SportsSchedule.filtered(all, choice: choice).map(\.title) == ["Spiel", "Korb"])
        #expect(SportsSchedule.sports(in: all, choice: choice) == [.football, .basketball])
    }

    @Test("Remembered first, then by kickoff, at equal time by title")
    func order() {
        let all = [
            Self.event("Zeta", from: 600), Self.event("Alpha", from: 600),
            Self.event("Early", from: 60), Self.event("Remembered", from: 3600),
        ]
        let ordered = SportsSchedule.arrange(all) { $0.title == "Remembered" }
        #expect(ordered.map(\.title) == ["Remembered", "Early", "Alpha", "Zeta"])
    }

    // MARK: - AP96 · Division, rail, chips, age

    @Test("Running, soon and later are kept apart; what is over appears nowhere")
    func division() {
        let all = [
            Self.event("Running", from: -1800), Self.event("Soon", from: 1800),
            Self.event("Later", from: 4 * 3600), Self.event("Over", from: -3 * 3600),
        ]
        let division = SportsSchedule.divide(all, now: Self.now) { _ in false }
        #expect(division.running.map(\.title) == ["Running"])
        #expect(division.soon.map(\.title) == ["Soon"])
        #expect(division.later.map(\.title) == ["Later"])
        #expect(division.upcoming.map(\.title) == ["Soon", "Later"])
    }

    /// Whoever follows a club must not get tomorrow's match above five running ones.
    @Test("A remembered match is pulled forward only inside its own part (M2)")
    func rememberedStaysInItsPart() {
        let all = [
            Self.event("Running A", from: -600), Self.event("Running B", from: -300),
            Self.event("Tomorrow remembered", from: 20 * 3600), Self.event("Soon", from: 1200),
            Self.event("Later", from: 3 * 3600),
        ]
        let division = SportsSchedule.divide(all, now: Self.now) { $0.title.contains("remembered") }
        #expect(division.running.map(\.title) == ["Running A", "Running B"])
        #expect(division.upcoming.map(\.title) == ["Soon", "Tomorrow remembered", "Later"])
    }

    @Test("The rail carries at most eight cards and counts the rest")
    func railLimit() {
        let running = (0..<11).map { Self.event("Match \($0)", from: TimeInterval(-60 * ($0 + 1))) }
        let rail = SportsSchedule.rail(running)
        #expect(rail.cards.count == SportsSchedule.railLimit)
        #expect(rail.hidden == 3)
        #expect(rail.endsWithAllCard)
        #expect(SportsSchedule.rail([]).cards.isEmpty)
        #expect(!SportsSchedule.rail(Array(running.prefix(2))).endsWithAllCard)
    }

    @Test("Chips: All always, Mine only with something behind it, sports only from two")
    func chips() {
        var watchlist = SportReminderList()
        let football = Self.event("Spiel", from: 600)
        let basket = Self.event("Korb", .basketball, from: 900)
        let row = SportsSchedule.chips(
            [football, basket], watchlist: watchlist, now: Self.now, selected: .all)
        #expect(row.map(\.chip) == [.all, .kind(.football), .kind(.basketball)])
        #expect(row.map(\.count) == [2, 1, 1])

        let single = SportsSchedule.chips([football], watchlist: watchlist, now: Self.now, selected: .all)
        #expect(single.map(\.chip) == [.all])

        watchlist.toggleMatch(football.id)
        let withMine = SportsSchedule.chips([football], watchlist: watchlist, now: Self.now, selected: .all)
        #expect(withMine.map(\.chip) == [.all, .mine])
        #expect(withMine.last?.count == 1)
    }

    @Test("The chip survives re-entry as long as something stands behind it (K6)")
    func chipIsKept() {
        let watchlist = SportReminderList()
        let all = [Self.event("Korb", .basketball, from: 600), Self.event("Spiel", from: 900)]
        #expect(
            SportsSchedule.validated(.kind(.basketball), in: all, watchlist: watchlist, now: Self.now)
                == .kind(.basketball))
        #expect(
            SportsSchedule.validated(.kind(.tennis), in: all, watchlist: watchlist, now: Self.now) == .all)
        #expect(SportsSchedule.validated(.running, in: all, watchlist: watchlist, now: Self.now) == .all)
    }

    @Test("The age is a value, the words are the view's (M7)")
    func age() {
        #expect(SportsSchedule.age(of: nil, now: Self.now) == .never)
        #expect(SportsSchedule.age(of: Self.now.addingTimeInterval(-600), now: Self.now) == .underAnHour)
        #expect(SportsSchedule.age(of: Self.now.addingTimeInterval(-3 * 3600), now: Self.now) == .hours(3))
        #expect(SportsSchedule.age(of: Self.now.addingTimeInterval(-72 * 3600), now: Self.now) == .days(3))
        #expect(!SportsSchedule.isStale(Self.now.addingTimeInterval(-23 * 3600), now: Self.now))
        #expect(SportsSchedule.isStale(Self.now.addingTimeInterval(-24 * 3600), now: Self.now))
    }

    @Test("The guide refreshes itself after six hours, never while playing (S3)")
    func refreshesByItself() {
        let old = Self.now.addingTimeInterval(-7 * 3600)
        let young = Self.now.addingTimeInterval(-5 * 3600)
        #expect(
            SportsSchedule.refreshesByItself(
                lastFetched: old, now: Self.now, isPlaying: false, isFetching: false))
        #expect(
            !SportsSchedule.refreshesByItself(
                lastFetched: young, now: Self.now, isPlaying: false, isFetching: false))
        #expect(
            !SportsSchedule.refreshesByItself(
                lastFetched: old, now: Self.now, isPlaying: true, isFetching: false))
        #expect(
            !SportsSchedule.refreshesByItself(
                lastFetched: old, now: Self.now, isPlaying: false, isFetching: true))
        #expect(
            !SportsSchedule.refreshesByItself(
                lastFetched: nil, now: Self.now, isPlaying: false, isFetching: false))
    }

    /// **A failed attempt pauses the self-refresh** (Gegenprüfung SOLL-3) for half an hour.
    @Test("After a sync nobody answered, the self-refresh waits half an hour")
    func pauseAfterFailure() {
        let old = Self.now.addingTimeInterval(-7 * 3600)
        let justFailed = Self.now.addingTimeInterval(-10 * 60)
        let failedLongAgo = Self.now.addingTimeInterval(-40 * 60)
        #expect(
            !SportsSchedule.refreshesByItself(
                lastFetched: old, lastFailure: justFailed, now: Self.now, isPlaying: false, isFetching: false)
        )
        #expect(
            SportsSchedule.refreshesByItself(
                lastFetched: old, lastFailure: failedLongAgo, now: Self.now, isPlaying: false,
                isFetching: false))
    }

    @Test("Teams come from the rule, not from the view (K1)")
    func teams() {
        let match = Self.event("Westfalia Erzfeld - Elbhafener SV", from: 0)
        #expect(SportsSchedule.teams(of: match) == ["Westfalia Erzfeld", "Elbhafener SV"])
        #expect(SportsSchedule.teams(of: Self.event("Großer Preis von Nordland", from: 0)).isEmpty)
    }

    @Test("Crest stand-in: two initials, club affixes skipped")
    func initials() {
        #expect(SportsSchedule.initials("Westfalia Erzfeld") == "WE")
        #expect(SportsSchedule.initials("FC Lumen") == "LU")
        #expect(SportsSchedule.initials("Elbhafener SV") == "EL")
    }

    @Test("The countdown to a kickoff in hours and minutes, never negative (M3)")
    func countdown() {
        #expect(SportsSchedule.countdown(until: Self.now.addingTimeInterval(7500), now: Self.now) == (2, 5))
        #expect(SportsSchedule.countdown(until: Self.now.addingTimeInterval(-60), now: Self.now) == (0, 0))
    }

    @Test("Stations: proven ones first, best feed per station, country from the identifier (S5, M1)")
    func stations() {
        func channel(_ id: String, _ name: String, epg: String) -> Channel {
            Channel(
                id: id, name: name, streamURL: URL(string: "http://example.invalid/\(id)")!,
                playlistID: "p", epgID: epg)
        }
        let guessed = channel("1", "Zenit Sport HD", epg: "zenitsport.tr")
        let sureHD = channel("2", "Rasen Sport 1 HD", epg: "rasensport1.de")
        let sureMobile = channel("3", "Rasen Sport 1 MOBIL", epg: "rasensport1.de")
        let event = SportEvent(
            id: "fixture#1", kind: .football, competition: "Nordliga", title: "A - B", start: Self.now,
            end: Self.now.addingTimeInterval(7200), epgIDs: ["zenitsport.tr", "rasensport1.de"],
            assignments: ["zenitsport.tr": .placeholder, "rasensport1.de": .magazine])
        let bundles = ChannelVariants.bundles([guessed, sureMobile, sureHD])
        let stations = SportsSchedule.stations(bundles, for: event)
        #expect(stations.count == 2)
        #expect(stations.first?.assignment == .magazine)
        #expect(stations.first?.country == "DE")
        #expect(stations.first?.bundle.best.id == "2")
        #expect(stations.last?.assignment == .placeholder)

        let show = Programme(
            id: "x", channelID: "rasensport1.de", title: "Nordliga: A - B",
            start: Self.now.addingTimeInterval(-600), end: Self.now.addingTimeInterval(7200))
        let moment = SportsSchedule.pickerMoment(for: event, now: Self.now.addingTimeInterval(60))
        #expect(
            SportsSchedule.programme(of: stations[0], in: ["3": [show]], at: moment)?.title
                == "Nordliga: A - B")
    }

    @Test("A match kicking off with others of its competition finds its conference")
    func conference() {
        func match(_ id: String, _ offset: TimeInterval) -> SportEvent {
            let start = Self.now.addingTimeInterval(offset)
            return SportEvent(
                id: id, kind: .football, competition: "Nordliga", title: "\(id) - X", start: start,
                end: start.addingTimeInterval(7200), epgIDs: [], competitionPath: "nord.1")
        }
        let all = [match("A", 0), match("B", 60), match("C", 120), match("D", 4 * 3600)]
        #expect(SportsSchedule.conference(of: all[1], in: all)?.matches.count == 3)
        #expect(SportsSchedule.conference(of: all[3], in: all) == nil)
    }
}

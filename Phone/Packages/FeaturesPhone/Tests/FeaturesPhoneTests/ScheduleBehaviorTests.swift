import Core
import Flows
import Foundation
import PlaylistKit
import Sport
import Testing

@testable import FeaturesPhone

/// The schedule: rail, list, one chip row, a star — and the difference between
/// "no sports today" and "nobody has looked".
///
/// **Since AP96 built like the TV** (variant B): the split, the chips and the station order
/// come from ``Flows/SportsSchedule``; what is tested here is that the phone model uses them.
@Suite("Schedule")
struct ScheduleBehaviorTests {

    private static func event(
        _ title: String, kind: SportKind = .football, start: Date, duration: TimeInterval = 7200,
        channels: [String] = ["epg1"], competition: String? = nil
    ) -> SportEvent {
        SportEvent(
            id: "\(kind.rawValue)-\(title)-\(start.timeIntervalSince1970)", kind: kind,
            competition: competition, title: title, start: start,
            end: start.addingTimeInterval(duration), epgIDs: channels)
    }

    private static func model(
        _ events: [SportEvent], watchlist: SportReminderListStore? = nil,
        stations: @escaping @MainActor (SportEvent) -> [ChannelVariants.VariantGroup] = { _ in [] }
    ) async -> SportModel {
        await MainActor.run {
            SportModel(
                source: ScheduleSource(events: events, broadcasts: 100),
                noteStore: watchlist ?? Self.noteStore(), stations: stations)
        }
    }

    private static func channel(_ id: String, name: String, epg: String) -> Channel {
        Channel(
            id: id, name: name, streamURL: URL(string: "http://x/\(id)")!, playlistID: "l",
            group: "DE", epgID: epg)
    }

    /// The note pad **in working memory** — the default would read the file store and the
    /// Keychain of the machine, and taking it over would clean up there.
    private static func noteStore(
        _ store: any KeyValueStore = InMemoryStore()
    )
        -> SportReminderListStore
    {
        SportReminderListStore(store: store, profile: { nil }, keychain: nil, old: nil)
    }

    // MARK: - Rail and list

    /// **The shared split** (AP96): running on the rail, soon and later in "Up next".
    @Test("Running goes on the rail, soon and later into the list")
    @MainActor
    func railAndList() async {
        let now = Date()
        let model = await Self.model([
            Self.event("Running", start: now.addingTimeInterval(-1800)),
            Self.event("Soon", start: now.addingTimeInterval(1800)),
            Self.event("Later", start: now.addingTimeInterval(4 * 3600)),
        ])
        await model.load(um: now)

        let division = model.division(um: now)
        #expect(model.rail(of: division).cards.map(\.title) == ["Running"])
        #expect(model.list(of: division).map(\.title) == ["Soon", "Later"])
    }

    /// **Nothing running, no rail** — Max's decision: the list gets the screen.
    @Test("Without a running match there is no rail")
    @MainActor
    func noRailWithoutRunning() async {
        let now = Date()
        let model = await Self.model([
            Self.event("Later", start: now.addingTimeInterval(5 * 3600))
        ])
        await model.load(um: now)
        let division = model.division(um: now)
        #expect(model.rail(of: division).cards.isEmpty)
        #expect(model.list(of: division).map(\.title) == ["Later"])
    }

    /// The schedule is a question about this evening, not a chronicle.
    @Test("What is over appears neither on the rail nor in the list")
    @MainActor
    func pastDropsOut() async {
        let now = Date()
        let model = await Self.model([
            Self.event("Over", start: now.addingTimeInterval(-4 * 3600), duration: 3600)
        ])
        await model.load(um: now)
        #expect(model.division(um: now) == .empty)
    }

    /// **At most eight cards, then "All running"** — which puts every running match into the
    /// list and takes the rail away.
    @Test("Nine running matches: eight cards and the card “All running”")
    @MainActor
    func railLimit() async {
        let now = Date()
        let model = await Self.model(
            (0..<9).map { Self.event("Match \($0)", start: now.addingTimeInterval(Double(-60 * ($0 + 1)))) })
        await model.load(um: now)

        let rail = model.rail(of: model.division(um: now))
        #expect(rail.cards.count == 8)
        #expect(rail.endsWithAllCard)

        model.select(.running)
        let division = model.division(um: now)
        #expect(model.rail(of: division).cards.isEmpty)
        #expect(model.list(of: division).count == 9)
    }

    // MARK: - Leer ist nicht gleich leer

    /// **The core of the package.** Without a fetched guide there can be no schedule;
    /// "no live broadcast today" would then be a claim about the day although
    /// nobody has looked.
    @Test("Without a programme store the request is shown, not the information")
    @MainActor
    func withoutDownloadsIsAJob() async {
        let model = SportModel(source: ScheduleSource(events: [], broadcasts: 0))
        await model.load()
        #expect(model.state == .withoutBacklog)
    }

    @Test("With a store and without sport the information about the day is shown")
    @MainActor
    func withDownloadsWithoutSports() async {
        let model = SportModel(source: ScheduleSource(events: [], broadcasts: 26433))
        await model.load()
        #expect(model.state == .noSport)
    }

    /// Gegenprüfung SOLL-10: a cache that holds nothing of today says the guide is old — not
    /// "no sport today".
    @Test("A store without anything today says the guide is old")
    @MainActor
    func withDownloadsOutsideTheWindow() async {
        let model = SportModel(source: ScheduleSource(events: [], broadcasts: 26433, inWindow: 0))
        await model.load()
        #expect(model.state == .noWindow)
    }

    // MARK: - Filter

    /// **One chip row with numbers, the channel row is gone** (AP96): All, then one chip per
    /// sport — and a press delivers what the number promised.
    @Test("One chip row: All and one per sport, each with its number")
    @MainActor
    func oneChipRow() async {
        let now = Date()
        let model = await Self.model(
            [
                Self.event("Football at A", kind: .football, start: now, channels: ["a"]),
                Self.event("Football at B", kind: .football, start: now, channels: ["b"]),
                Self.event("Tennis at A", kind: .tennis, start: now, channels: ["a"]),
            ])
        await model.load(um: now)

        let chips = model.chips(um: now)
        #expect(chips.first == SportsSchedule.ChipCount(chip: .all, count: 3))
        #expect(chips.contains(SportsSchedule.ChipCount(chip: .kind(.football), count: 2)))
        #expect(chips.contains(SportsSchedule.ChipCount(chip: .kind(.tennis), count: 1)))

        model.select(.kind(.football))
        #expect(model.filtered(um: now).count == 2)
    }

    /// A switch with one position is none: with a single sport no sport chip.
    @Test("With a single sport there is no sport chip")
    @MainActor
    func singleSportNoChip() async {
        let now = Date()
        let model = await Self.model([Self.event("Game", start: now)])
        await model.load(um: now)
        #expect(model.chips(um: now).map(\.chip) == [.all])
    }

    @Test("A second press on the same chip lifts the filter")
    @MainActor
    func secondPressCancels() async {
        let now = Date()
        let model = await Self.model([Self.event("Game", start: now)])
        await model.load(um: now)

        model.select(.kind(.football))
        #expect(model.filter == .kind(.football))
        model.select(.kind(.football))
        #expect(model.filter == .all)
    }

    /// **Entering stands on "All"** (requirement 2026-08-16, Gegenprüfung SOLL-13); a reload
    /// inside the visit keeps the chip and falls back when nothing stands behind it any more.
    @Test("Entering sets All, a reload keeps the chip, an empty one falls back (K6)")
    @MainActor
    func chipOnEnteringAndReload() async {
        let now = Date()
        let game = Self.event("Game", kind: .football, start: now.addingTimeInterval(600))
        let match = Self.event("Match", kind: .tennis, start: now.addingTimeInterval(900))
        let model = await Self.model([game, match])
        await model.load(um: now)

        model.select(.kind(.tennis))
        await model.load(um: now)
        #expect(model.filter == .kind(.tennis))
        model.enter()
        #expect(model.filter == .all)

        model.select(.mine)
        await model.load(um: now)
        #expect(model.filter == .all)
    }

    // MARK: - Der Merkzettel

    /// **Bookmarked items stand at the top of their section** — and not in a section of their own: A
    /// bookmarked match that is running would otherwise appear twice on the same screen.
    ///
    /// **And not across parts** (AP96, M2): a remembered match in the evening does not jump
    /// over the one running right now.
    @Test("Bookmarked items sit at the top of their part, not above the running ones (M2)")
    @MainActor
    func bookmarkedStaysOnTop() async {
        let now = Date()
        let running = Self.event("Running", start: now.addingTimeInterval(-600))
        let early = Self.event("Early", start: now.addingTimeInterval(2 * 3600))
        let late = Self.event("Late", start: now.addingTimeInterval(4 * 3600))

        let model = await Self.model([running, early, late])
        await model.load(um: now)
        model.toggleMatch(late)

        let division = model.division(um: now)
        #expect(division.running.map(\.title) == ["Running"])
        #expect(division.later.map(\.title) == ["Late", "Early"])
    }

    /// A star that expires on exit promises something and does not keep it. It is read
    /// on load, not on construction (check Live, finding 4).
    @Test("The reminder list survives the programme run")
    @MainActor
    func watchlistStays() async {
        let now = Date()
        let match = Self.event("Derby", start: now.addingTimeInterval(3600))
        let store = InMemoryStore()
        let first = await Self.model([match], watchlist: Self.noteStore(store))
        first.toggleMatch(match)

        let second = await Self.model([match], watchlist: Self.noteStore(store))
        await second.load(um: now)
        #expect(second.isBookmarked(match))
    }

    /// **The most common state of this area must not delete the note pad** — an
    /// empty schedule cleans up nothing, a filled one removes what is no longer in it.
    @Test("Clean-up only runs against a populated schedule")
    @MainActor
    func cleanUp() async {
        let now = Date()
        let today = Self.event("Today", start: now.addingTimeInterval(3600))
        let store = Self.noteStore()
        var watchlist = SportReminderList()
        watchlist.toggleMatch("yesterday")
        watchlist.toggleMatch(today.id)
        store.write(watchlist)

        let empty = await Self.model([], watchlist: store)
        await empty.load(um: now)
        #expect(empty.watchlist.matches == ["yesterday", today.id])

        let full = await Self.model([today], watchlist: store)
        await full.load(um: now)
        #expect(full.watchlist.matches == [today.id])
    }

    /// **Following a club, as on the TV** (B5, 2026-09-26) — all its matches are
    /// thereby remembered, and the chip "Mine" shows them with their number. "Confirmed" is
    /// gone since AP96: the seal stays on the row, the chip filtered almost nothing.
    @Test("Follow club and the chip “Mine” like on the TV")
    @MainActor
    func followingAndFiltering() async {
        let now = Date()
        var taken = Self.event("Kalesaray - Demirbahçe", start: now.addingTimeInterval(3600))
        taken.isVerified = true
        let secondOne = Self.event("Demirbahçe - Yeşiltaş", start: now.addingTimeInterval(7200))
        let other = Self.event("Bergland - Erzfeld", start: now.addingTimeInterval(7200))
        let model = await Self.model([taken, secondOne, other])
        await model.load(um: now)

        model.episode(club: "DEMIRBAHCE")
        #expect(model.isBookmarked(taken) && model.isBookmarked(secondOne))
        #expect(!model.isBookmarked(other))
        #expect(model.chips(um: now).contains(SportsSchedule.ChipCount(chip: .mine, count: 2)))

        model.select(.mine)
        #expect(Set(model.filtered(um: now).map(\.id)) == [taken.id, secondOne.id])
        model.select(.mine)
        #expect(model.filter == .all)
        #expect(model.filtered(um: now).count == 3)
    }

    // MARK: - Stations (AP96, S4, S5)

    /// **Feeds are bundled into stations, and a tap decides by their number**: none says why,
    /// one plays its best feed, several open the sheet. Until AP96 the phone counted
    /// identifiers as "versions" and played the first one.
    @Test("A tap: no station is silent, one plays the best feed, several choose (S4, S5)")
    @MainActor
    func tapByStations() async throws {
        let now = Date()
        let sd = Self.channel("ahorn-sd", name: "Ahorn Sport SD", epg: "ahorn.de")
        let hd = Self.channel("ahorn-hd", name: "Ahorn Sport HD", epg: "ahorn.de")
        let birke = Self.channel("birke", name: "Birke Sport", epg: "birke.de")
        let none = Self.event("Nowhere", start: now, channels: ["gone.de"])
        let one = Self.event("Ahorn only", start: now, channels: ["ahorn.de"])
        let two = Self.event("Both", start: now, channels: ["ahorn.de", "birke.de"])
        let board = ["ahorn.de": [sd, hd], "birke.de": [birke]]
        let model = await Self.model([none, one, two]) { event in
            ChannelVariants.bundles(event.epgIDs.flatMap { board[$0] ?? [] })
        }
        await model.load(um: now)

        #expect(model.stations(of: one).count == 1)
        #expect(model.stations(of: one).first?.bundle.count == 2, "two feeds, one station")
        #expect(model.tap(none) == .silent)
        #expect(model.silentTap == none.id)
        #expect(model.tap(one) == .play(hd))
        #expect(model.silentTap == nil)
        #expect(model.tap(two) == .choose)
    }

    // MARK: - Das Fenster (AP58 R5, Befund L4: das des Fernsehers)

    /// **The phone reads what the TV reads** — ``Core/SportWindow`` via
    /// ``Flows/SportsSchedule``. Until 2026-09-26 it read from two hours back until five
    /// a.m.; without the two days of lookback the first broadcast was missing, by which the
    /// reruns are recognized.
    @Test("Reading happens in the TV's window, with two days of lookback")
    @MainActor
    func windowOfTheTV() async throws {
        let now = try #require(Self.time(tag: 6, hour: 12))
        let source = ScheduleSource(events: [], broadcasts: 100)
        let model = SportModel(source: source)
        await model.load(um: now)

        let span = SportsSchedule.window(now: now)
        let asked = await source.ledger.asked
        #expect(asked?.from == span.readAlongFrom)
        #expect(asked?.until == span.readUntil)
        #expect(span.readAlongFrom <= now.addingTimeInterval(-SportWindow.lookback))
    }

    /// **Twenty-four hours and not "until five a.m.".** At 12 noon the
    /// phone's old window ended after seventeen hours; an early match the next morning
    /// was missing although the TV showed it.
    @Test("A kick-off in twenty hours is in the plan, the lookback is not")
    @MainActor
    func twentyFourHours() async throws {
        let now = try #require(Self.time(tag: 6, hour: 12))
        let model = SportModel(
            source: ScheduleSource(
                events: [
                    Self.event("Early game", start: now.addingTimeInterval(20 * 3600)),
                    Self.event("Two days ago", start: now.addingTimeInterval(-40 * 3600)),
                    Self.event("Day after tomorrow", start: now.addingTimeInterval(30 * 3600)),
                ], broadcasts: 100))
        await model.load(um: now)
        #expect(model.filtered(um: now).map(\.title) == ["Early game"])
    }

    /// **It is re-read on the full hour** — the beat at which the reading window jumps.
    @Test("The read cadence is the full hour")
    func readInterval() throws {
        let half = try #require(Self.time(tag: 6, hour: 12)).addingTimeInterval(1800)
        #expect(SportsSchedule.readInterval(um: half) == Self.time(tag: 6, hour: 12))
    }

    // MARK: - Die Einstellung „Spielplan-Filter" (AP58, Befund L4)

    /// **The setting takes effect.** Until 2026-09-26 the settings wrote
    /// `live.hiddenSports`, and the schedule never read it. Checked via the same store
    /// that ``LiveSettingsModel`` writes to.
    ///
    /// **Since AP58 R5 it filters the list** as on the TV (decision 4 of the
    /// sports concept, 2026-09-02) — before, the sport was missing only in the chip bar.
    @Test("A disabled sport is missing from the chip bar and from the list")
    @MainActor
    func settingTakesEffect() async {
        let bucket = Self.freshStore()
        LiveSettingsModel(keychain: bucket).setEnabled(sport: .tennis)
        let now = Date()
        let model = SportModel(
            source: ScheduleSource(
                events: [
                    Self.event("Game", kind: .football, start: now.addingTimeInterval(600)),
                    Self.event("Match", kind: .tennis, start: now.addingTimeInterval(900)),
                ], broadcasts: 100),
            loadSelection: { SportFilterSettings.load(from: bucket) })
        model.select(.kind(.tennis))
        await model.load(um: now)

        #expect(model.chips(um: now).map(\.chip) == [.all], "one sport left — no sport chip")
        #expect(model.filter == .all, "a disabled choice drops out")
        #expect(model.filtered(um: now).map(\.title) == ["Game"], "and the row too")
    }

    private static func time(tag: Int, hour: Int) -> Date? {
        Calendar.current.date(
            from: DateComponents(year: 2026, month: 9, day: tag, hour: hour))
    }

    /// Every check gets its own store — otherwise it sees the stars of the previous one.
    /// **Since AP40 a file store and not user defaults.** For the check
    /// a compartment in working memory is enough — it fulfils the same contract.
    private static func freshStore() -> any KeyValueStore {
        InMemoryStore()
    }
}

/// A source that yields a finished schedule — **and remembers what was asked
/// for.**
private struct ScheduleSource: ChannelListingSource {
    let events: [SportEvent]
    let broadcasts: Int
    var inWindow: Int?
    let ledger = QueryLedger()

    actor QueryLedger {
        var asked: (from: Date, until: Date)?
        func note(_ from: Date, _ until: Date) { asked = (from, until) }
    }

    func channels() async -> ChannelCatalog { .empty }
    func program(forItem channels: [Channel]) async -> [String: [Programme]] { [:] }
    func freshProgramme() async -> Int { broadcasts }
    func sport(from: Date, until: Date) async -> [SportEvent] {
        await ledger.note(from, until)
        return events
    }
    func downloadsState() async -> ProgrammeState {
        ProgrammeState(broadcasts: broadcasts, recent: broadcasts > 0 ? Date() : nil, inWindow: inWindow)
    }
}

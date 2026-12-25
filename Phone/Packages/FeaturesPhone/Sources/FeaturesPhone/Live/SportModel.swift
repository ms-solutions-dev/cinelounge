import Core
import Flows
import Foundation
import Observation
import PlaylistKit
import Sport

/// The calculated schedule — **a rail, one chip row, one list, one watchlist.**
///
/// **A schedule and not a filtered channel list.** The difference is the whole job: Eleven
/// "channels" are usually one channel in eleven variants. As a channel list that would be
/// eleven rows for one match; as a schedule it is one row with "+2 more channels". This is
/// calculated in `SportPlan`, ``Core/ChannelVariants`` and ``Flows/SportsSchedule`` — all
/// shared with the TV.
///
/// **Since AP96 built like the TV** (variant B): the same chips, the same three-way split, the
/// same rail of running matches, the same station order. Until then the phone kept its own
/// split, a second chip row per channel and the first feed instead of the best one.
@MainActor
@Observable
public final class SportModel {

    public enum Situation: Sendable, Equatable {
        case isLoading
        case settled
        /// No programme in the cache — **not** "no sport today".
        case withoutBacklog
        /// A cache, but none of it today — the guide is old (Gegenprüfung SOLL-10).
        case noWindow
        /// Programmes for today, none of them live sport.
        case noSport
    }

    public private(set) var state: Situation = .isLoading
    public private(set) var all: [SportEvent] = []

    /// The chip that applies — All, Mine, a sport, or "running" from the card "All running".
    ///
    /// **On entering it stands on "All"** (``enter()``, requirement 2026-08-16, AP96 K6); a
    /// reload inside the visit keeps it as long as something stands behind it
    /// (``Flows/SportsSchedule/validated(_:in:watchlist:now:)``).
    public private(set) var filter: SportsSchedule.Chip = .all

    /// The row whose tap found no channel — the view says why (AP96, S4).
    public private(set) var silentTap: String?

    /// What the stations of the open channel sheet show according to the guide, keyed by
    /// station identifier (AP96, M1).
    public private(set) var sheetProgrammes: [String: Programme] = [:]

    private let source: (any ChannelListingSource)?
    private let bundlesFor: @MainActor (SportEvent) -> [ChannelVariants.VariantGroup]

    /// The watchlist — **the same as on the TV** (decision 27, B5): mark single matches
    /// **and** follow clubs and competitions, per profile (``Core/SportReminderList``).
    public private(set) var watchlist: SportReminderList
    private let noteStore: SportReminderListStore

    /// Which sports the schedule shows — the setting "Schedule filter" (``Core/SportFilterSettings``),
    /// read on every ``load(um:)``, so a change applies on the next opening.
    private var choice: SportFilterSettings
    private let loadSelection: @MainActor () -> SportFilterSettings

    /// - Parameters:
    ///   - stations: The visible channels of a row, bundled into stations — the Live tab's
    ///     channel board (``LiveModel/sportStations(for:)``). The default knows none — for
    ///     tests without a catalog.
    ///   - loadSelection: Where the filter selection comes from. The default is the empty
    ///     selection — for tests without a Keychain; the view passes the store in.
    ///
    /// **The watchlist is read only in ``load(um:)``, not here** (check Live, finding 4):
    /// SwiftUI evaluates `State(initialValue:)` on every rebuild of the wrapper.
    public init(
        source: (any ChannelListingSource)? = nil,
        noteStore: SportReminderListStore = SportReminderListStore(),
        stations: @escaping @MainActor (SportEvent) -> [ChannelVariants.VariantGroup] = { _ in [] },
        loadSelection: @escaping @MainActor () -> SportFilterSettings = { SportFilterSettings() }
    ) {
        self.source = source
        self.noteStore = noteStore
        self.watchlist = SportReminderList()
        self.bundlesFor = stations
        self.loadSelection = loadSelection
        self.choice = loadSelection()
    }

    // MARK: - Loading

    /// Whether a calculation is already running — the second asker gets nothing to do
    /// (finding of 2026-09-06: SwiftUI builds the view more than once).
    private var isComputing = false

    /// Reads the schedule — **in the TV's window** (``Flows/SportsSchedule``, AP58 R5).
    public func load(um now: Date = Date()) async {
        guard let source else {
            state = .withoutBacklog
            return
        }
        guard !isComputing else { return }
        isComputing = true
        defer { isComputing = false }
        choice = loadSelection()
        if all.isEmpty { state = .isLoading }

        let span = SportsSchedule.window(now: now)
        let read = await source.sport(from: span.readAlongFrom, until: span.readUntil)
        let found = SportsSchedule.inWindow(read, span: span, now: now)
        all = SportsSchedule.filtered(found, choice: choice)
        watchlist = noteStore.read()
        var watchItems = watchlist
        if watchItems.cleanUp(to: Set(found.map(\.id))) {
            noteStore.write(watchItems)
            watchlist = watchItems
        }
        filter = SportsSchedule.validated(filter, in: all, watchlist: watchlist, now: now)

        // **Empty is not the same as empty.** Without a fetched schedule there can be no
        // programme; that is information about us. With a filled cache and still nothing found
        // it is information about the day.
        if all.isEmpty {
            // The TV's three causes, from the shared rule (Gegenprüfung SOLL-10).
            let backlog = await source.downloadsState()
            switch SportsSchedule.emptyReason(broadcasts: backlog.broadcasts, inWindow: backlog.inWindow) {
            case .noGuide: state = .withoutBacklog
            case .noWindow: state = .noWindow
            case .noSport: state = .noSport
            }
        } else {
            state = .settled
        }
    }

    // MARK: - Chips, split, rail

    /// **Entering the schedule: "All"** (requirement 2026-08-16 — whoever opens it wants to see
    /// the day). Max's earlier decision stands until he decides otherwise (Gegenprüfung SOLL-13).
    public func enter() {
        filter = .all
    }

    /// A chip toggles; a second tap on it — and "All" — clears it.
    public func select(_ chip: SportsSchedule.Chip) {
        filter = filter == chip ? .all : chip
    }

    /// The chip row with its numbers — the same rule as on the TV
    /// (``Flows/SportsSchedule/chips(_:watchlist:now:selected:)``).
    public func chips(um now: Date) -> [SportsSchedule.ChipCount] {
        SportsSchedule.chips(all, watchlist: watchlist, now: now, selected: filter)
    }

    /// The events under the chip.
    public func filtered(um now: Date) -> [SportEvent] {
        all.filter { SportsSchedule.applies(filter, to: $0, watchlist: watchlist, now: now) }
    }

    /// Running, soon, later — remembered items pulled forward **only inside their part**
    /// (AP96, M2), from the shared rule.
    public func division(um now: Date) -> SportsSchedule.Division {
        SportsSchedule.divide(filtered(um: now), now: now) { watchlist.marks($0) }
    }

    /// The rail "Running now" — empty while nothing runs or while the chip "running" already
    /// puts every running match into the list.
    public func rail(of division: SportsSchedule.Division) -> SportsSchedule.Rail {
        filter == .running ? SportsSchedule.rail([]) : SportsSchedule.rail(division.running)
    }

    /// The list under the rail — "Up next", or every running match under the chip "running".
    public func list(of division: SportsSchedule.Division) -> [SportEvent] {
        filter == .running ? division.running : division.upcoming
    }

    // MARK: - Stations

    /// The stations of a row, proven ones first, with their origin and country — the same
    /// order as on the TV (``Flows/SportsSchedule/stations(_:for:)``).
    public func stations(of event: SportEvent) -> [SportsSchedule.Station] {
        SportsSchedule.stations(bundlesFor(event), for: event)
    }

    /// The conference the event belongs to, among everything in the window.
    public func conference(of event: SportEvent) -> SportConference.Group? {
        SportsSchedule.conference(of: event, in: all)
    }

    /// Fetches what each station of the sheet shows at kickoff (or now, when it runs).
    public func loadSheet(for event: SportEvent, now: Date = Date()) async {
        sheetProgrammes = [:]
        guard let source else { return }
        let stations = stations(of: event)
        let listings = await source.program(forItem: stations.flatMap(\.bundle.variants))
        let moment = SportsSchedule.pickerMoment(for: event, now: now)
        var found: [String: Programme] = [:]
        for station in stations {
            found[station.id] = SportsSchedule.programme(of: station, in: listings, at: moment)
        }
        sheetProgrammes = found
    }

    // MARK: - Tapping

    /// What a tap on a row does — decided here, so the view only follows (AP96, S4, S5).
    public enum TapOutcome: Equatable {
        /// No station: nothing plays, and the view says why.
        case silent
        case play(Channel)
        /// More than one station: the sheet from the bottom lets the viewer choose.
        case choose
    }

    /// The outcome of a tap — **the best feed** of a single station, the sheet for several.
    ///
    /// Until AP96 the tap played the first identifier's channel, and a match without any
    /// visible channel ended in a silent `return`.
    public func tap(_ event: SportEvent) -> TapOutcome {
        let stations = stations(of: event)
        switch stations.count {
        case 0:
            silentTap = event.id
            return .silent
        case 1:
            silentTap = nil
            return .play(stations[0].bundle.best)
        default:
            silentTap = nil
            return .choose
        }
    }

    /// Takes back the reason for a silent tap.
    public func clearSilentTap() {
        silentTap = nil
    }

    // MARK: - Remembering

    /// Whether an event is remembered — marked, or via club and competition.
    public func isBookmarked(_ event: SportEvent) -> Bool { watchlist.marks(event) }

    public func toggleMatch(_ event: SportEvent) {
        update { $0.toggleMatch(event.id) }
    }

    public func episode(club name: String) {
        update { $0.toggleTeam(name) }
    }

    public func episode(competition name: String) {
        update { $0.toggleCompetition(name) }
    }

    /// **Read fresh, change, write back** — the same rule as in the settings.
    private func update(_ mutate: (inout SportReminderList) -> Void) {
        var fresh = noteStore.read()
        mutate(&fresh)
        noteStore.write(fresh)
        watchlist = fresh
    }
}

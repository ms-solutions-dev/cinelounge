import Core
import Flows
import Foundation
import PlaylistKit
import Sport
import SwiftUI

/// The schedule: the live sports broadcasts of the next few days.
///
/// Everything comes from the programme prefetch (``LiveLibrary/sportEvents(from:to:)``)
/// — the section opens from the database, without a network and without a second
/// connection to the provider. If the prefetch is empty, the state says so honestly:
/// the programme guide depends on the sync, not on this section.
public final class SportModel: ObservableObject {

    public enum State: Equatable {
        case loading
        /// The programme prefetch is empty — fetch the guide first.
        case noGuide
        /// The prefetch carries broadcasts, but none in the window.
        ///
        /// **The case that used to look like "no prefetch".** The provider EPG reaches, as
        /// measured, only about +24 h; once it is a few days old, the section has a full
        /// prefetch and still nothing in the window.
        case noWindow
        /// Broadcasts in the window, but none of them is live sport.
        ///
        /// This is the information that blames the filter instead of the prefetch — and until
        /// 2026-08-29 it could not be told apart from the other two.
        case noSport
        case ready
    }

    /// What the prefetch says about itself — for the status line in the header.
    @Published public private(set) var fetchStatus: LiveLibrary.DownloadsState?
    /// Is a sync running that the viewer triggered?
    @Published public private(set) var isFetching = false

    /// What the chip row is currently showing — ``Flows/SportsSchedule/Chip``, the same chips as
    /// on the phone (AP96). "Confirmed" is gone: its information stands at the row.
    public typealias Filter = SportsSchedule.Chip

    @Published public private(set) var state: State = .loading
    @Published public private(set) var events: [SportEvent] = []
    /// The channels per programme identifier — for channel bars and the jump-off.
    @Published public private(set) var channelsByEPG: [String: [Channel]] = [:]
    /// The **bundled** channels per event — one station, not its feeds
    /// (``ChannelVariants``).
    ///
    /// **Calculated on reading and not on drawing** (lesson from E5): The view asks for
    /// them in every row and on every focus step; bundling at this point would therefore
    /// run a hundred times per key press.
    @Published public private(set) var channelsByEvent: [String: [ChannelVariants.VariantGroup]] = [:]
    @Published public var filter: Filter = .all {
        didSet { if filter != oldValue { updateView() } }
    }
    /// The watch list — **the same as on the phone** (decision 27, B5): follow clubs and
    /// competitions **and** bookmark individual matches, per profile.
    @Published public private(set) var memory: SportReminderList

    /// The events after filtering — bookmarked items at the top, then by kickoff.
    ///
    /// **Stored instead of calculated on every read** (E5, 2026-08-29). This used to be a
    /// computed property, and the view reads it in two places: in the empty case
    /// (`shown.isEmpty`) and in the list itself. SwiftUI redraws the section on **every**
    /// focus step — so on every key press a filter pass with a subsequent sort over all
    /// rows ran twice, and ``availableKinds`` next to it went to the Keychain each time.
    /// Now it is calculated exactly when something changes that determines the result: the
    /// events, the filter, the watch list.
    @Published public private(set) var shown: [SportEvent] = []

    /// The filtered events divided into running, soon and later (AP96) — remembered items
    /// pulled forward only inside their part (M2). ``shown`` is the same list flat.
    @Published public private(set) var division = SportsSchedule.Division.empty

    /// The chips with their numbers — All / Mine / one per sport (AP96). Only sports the
    /// viewer has not switched off (Settings → Live → Schedule filter) appear.
    @Published public private(set) var chips: [SportsSchedule.ChipCount] = []

    /// The rail "Running now" — empty while nothing runs or while the filter already shows
    /// only running matches (then the list carries them).
    public var rail: SportsSchedule.Rail {
        filter == .running ? SportsSchedule.rail([]) : SportsSchedule.rail(division.running)
    }

    /// The list under the rail — "Up next", or every running match while the card "All
    /// running" applies.
    public var list: [SportEvent] {
        filter == .running ? division.running : division.upcoming
    }

    /// The row whose press found no channel — the view says why (AP96, S4).
    @Published public private(set) var silentPress: String?

    /// What the stations of the open channel picker show according to the guide, keyed by
    /// station identifier (AP96, M1).
    @Published public private(set) var pickerProgrammes: [String: Programme] = [:]

    /// The filter choice from the Keychain — **once per load**.
    ///
    /// It used to live in ``availableKinds`` and was therefore reread on every focus step.
    /// The section is loaded on entering (the view's `.task`), and one gets back from the
    /// settings only by entering again — a change there therefore takes effect just as
    /// immediately as before.
    private var filterSelection = SportFilterSettings()

    private let library: LiveLibrary
    private let store: KeyValueStore
    private let noteStore: SportReminderListStore
    private let calendar: Calendar
    /// The clock — injected, not taken.
    ///
    /// **The reason is a gap, not a preference** (E3, 2026-08-29): The model read the time at
    /// three places directly from `Date()`, and with that the day cut — the calculation in
    /// which the finding "only one entry for today" lives — could not be recalculated. A
    /// test would have measured something different at midnight than at noon. With the
    /// injected clock every number in ``SportModelTests`` is fixed, and on the TV nothing
    /// changes: the default value is `Date()`.
    private let clock: @Sendable () -> Date

    /// - Parameter zettelablage: where the watch list lives — in the app the Keychain per
    ///   profile (``Core/SportReminderListStore/tv(profile:)``: the file store falls
    ///   back to `Caches` on the TV), in the tests one in working memory.
    public init(
        library: LiveLibrary,
        store: KeyValueStore = SecureStore(),
        noteStore: SportReminderListStore = .tv(),
        calendar: Calendar = .current,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.library = library
        self.store = store
        self.noteStore = noteStore
        self.calendar = calendar
        self.clock = clock
        readAt = clock()
        span = SportsSchedule.window(now: readAt)
        memory = noteStore.read()
        filterSelection = SportFilterSettings.load(from: store)
    }

    /// The section's window — the one place where "now" becomes a time span.
    ///
    /// **Stored, not recalculated each time** (acceptance 2026-08-29): It first stood here as a
    /// computed property with `clock()` in it, and with that the view calculated against a
    /// different window than the cut that let the row in.
    private(set) var span: SportWindow.Span

    /// The clock reading with which it was last read.
    ///
    /// **The time reference calculates against it and not against the running clock.**
    /// The difference becomes visible as soon as the section stays open while midnight
    /// passes: The list is still the one from before, a freshly read clock would already
    /// be from today — and then a row at 18:30 would suddenly carry a "yesterday" that the
    /// list refutes. Measured in ``SportModelTests`` ("The time reference calculates
    /// against the reading that let the row in").
    private(set) var readAt: Date

    /// Fetches the guide, on demand.
    ///
    /// **The second trigger at all.** Until 2026-08-29. `syncGuide()` had exactly one in the
    /// whole project: the refresh button of a single channel list under Settings. Anyone
    /// who found the schedule empty had no way to fill it — except through a place that
    /// nobody would suspect from here.
    public func fetch() async {
        guard !isFetching else { return }
        isFetching = true
        let count = await library.syncGuide()
        Diagnostics.probe("Schedule: guide fetched on demand — \(count) broadcasts stored")
        isFetching = false
        await load()
    }

    /// **Fetches the guide by itself when it is old** — on entering the section (AP96, S3).
    ///
    /// The rule is ``Flows/SportsSchedule/refreshesByItself(lastFetched:lastFailure:now:isPlaying:isFetching:)``:
    /// older than six hours, nothing playing, not already fetching. The view shows "being
    /// refreshed" while ``isFetching`` is set; the button stays.
    ///
    /// - Parameter isPlaying: whether a channel is playing — then the
    ///   provider's only connection is taken.
    ///
    /// **The fetch belongs to the model, not to the view** (Gegenprüfung MUSS-1, SOLL-3): it is
    /// held in ``autoFetch`` and survives leaving the section — over a thin line a fetch tied
    /// to the view's task started anew on every visit and never got through. And it is
    /// **cancelled when a channel starts** (``stopFetch()``, called by `MainView` on
    /// `playing`): the fetch is 75 MiB over the provider's only connection, and until then it
    /// kept loading beside the stream the viewer had just started from this very section.
    public func refreshIfOld(isPlaying: Bool) {
        guard autoFetch == nil,
            SportsSchedule.refreshesByItself(
                lastFetched: fetchStatus?.lastFetched, lastFailure: fetchStatus?.lastFailedAttempt,
                now: clock(), isPlaying: isPlaying, isFetching: isFetching)
        else { return }
        Diagnostics.probe("Schedule: guide older than 6 h — refreshing on entry")
        autoFetch = Task { [weak self] in
            await self?.fetch()
            self?.autoFetch = nil
        }
    }

    /// **Entering the section: "All"** (requirement 2026-08-16 — whoever opens the section
    /// wants to see the day). The view calls it once per visit; Max's earlier decision stands
    /// until he decides otherwise (Gegenprüfung SOLL-13).
    public func enter() {
        filter = .all
    }

    /// The self-started fetch — cancellable (``stopFetch()``).
    private(set) var autoFetch: Task<Void, Never>?

    /// **Stops the self-started fetch** — a channel starts playing (Gegenprüfung MUSS-1). The
    /// cancellation reaches ``PlaylistKit/LiveLibrary/syncGuide()``, which ends early without
    /// clearing anything. A fetch the viewer asked for with the button stays.
    public func stopFetch() {
        guard let autoFetch else { return }
        autoFetch.cancel()
        self.autoFetch = nil
        Diagnostics.probe("Schedule: self-refresh cancelled — a channel is playing")
    }

    /// The age of the guide in words (M7) and whether it stands in the warning colour.
    public var age: (words: String, isStale: Bool)? {
        guard let fetchStatus else { return nil }
        let now = clock()
        return (
            SportsSchedule.ageWords(SportsSchedule.age(of: fetchStatus.lastFetched, now: now)),
            SportsSchedule.isStale(fetchStatus.lastFetched, now: now)
        )
    }

    public func load() async {
        loadOperation?.cancel()
        let operation = Task { [weak self] in
            await self?.read()
            return ()
        }
        loadOperation = operation
        await operation.value
    }

    /// The running load — cancellable when a second one is triggered.
    private var loadOperation: Task<Void, Never>?

    private func read() async {
        state = events.isEmpty ? .loading : state
        filterSelection = SportFilterSettings.load(from: store)
        memory = noteStore.read()
        let now = clock()
        // The window comes from ``SportWindow`` — the same calculation that the probe
        // measures and ``SportModelTests`` recalculates. The two-day lookback is built in:
        // the first broadcast has to be read along, so that it swallows its repeats.
        let window = SportsSchedule.window(now: now)

        // **Five numbers instead of two, and always.**
        //
        // The previous line hung behind ``Diagnostics/verbose`` — that is, behind the debug
        // switch — and derived its verdict "prefetch empty or carrying" from the number of
        // *results*. That made an empty prefetch indistinguishable from a filter that eats
        // everything. Exactly this confusion already sent a troubleshooting session in the
        // wrong direction once on 2026-08-16. ("61,026 in the prefetch").
        //
        // Now the line asks the prefetch itself and states: what it holds in total, how much
        // of that lies in the window, how many sports events resulted, how many of those are
        // still upcoming — and when the guide was last fetched. That way it separates, in one
        // line, the three cases that used to look alike.
        let downloads = await library.downloadsState(from: window.readAlongFrom, to: window.readUntil)
        // From here on every result belongs to the window that applied when it was triggered.
        // If the operation is cancelled, a different one has long been on screen.
        if Task.isCancelled { return }
        fetchStatus = downloads

        // From here the window is fixed — and with it the clock reading against which the
        // time column later calculates its time reference.
        span = window
        readAt = now

        let found = await library.sportEvents(from: window.readAlongFrom, to: window.readUntil)
        if Task.isCancelled { return }

        // Past items and the lookback drop out; what is running right now stays in by itself.
        // The rule is stated at ``SportWindow/list(_:span:now:)``.
        let upcoming = SportsSchedule.inWindow(found, span: window, now: now)

        var channels: [String: [Channel]] = [:]
        let ids = Array(Set(upcoming.flatMap(\.epgIDs)))
        let foundChannels = await library.channels(withEPGIDs: ids)
        if Task.isCancelled { return }
        for channel in foundChannels {
            // League Pass channels have no programme identifier — their event carries the channel
            // identifier, so it is filed under that.
            if let epg = channel.epgID, !epg.isEmpty {
                channels[epg, default: []].append(channel)
            } else {
                channels[channel.id, default: []].append(channel)
            }
        }

        // Bookmarked matches that are no longer in the window drop off the list — otherwise it
        // grows forever (``Core/SportReminderList/cleanUp(to:)``).
        var watchlist = memory
        if watchlist.cleanUp(to: Set(upcoming.map(\.id))) {
            noteStore.write(watchlist)
            memory = watchlist
        }
        events = upcoming
        channelsByEPG = channels
        channelsByEvent = Self.groupByEvent(upcoming, channels: channels)
        // A reload inside the visit keeps the chip — unless nothing stands behind it any more.
        // Entering sets "All" (``enter()``).
        filter = SportsSchedule.validated(
            filter, in: SportsSchedule.filtered(upcoming, choice: filterSelection),
            watchlist: memory, now: now)
        updateView()

        state = Self.state(downloads: downloads, sportsEvents: found.count, inWindow: upcoming.count)

        // **The sealed rows are included** (on-device finding 2026-08-29: no content at all in the
        // "confirmed" filter). Without this number it could not be decided from the submitted
        // diagnostics whether the filter ran empty or the viewer had not chosen it at all —
        // the filter choice itself appears nowhere in the trace. It is cheap: a count over a
        // list that has just been built anyway.
        let verifiedCount = upcoming.count(where: \.isVerified)
        let row =
            "Schedule 24 h: downloads \(downloads.broadcasts) broadcasts, "
            + "\(downloads.inWindow) in window, \(found.count) sports events, "
            + "\(upcoming.count) upcoming in window, of which \(verifiedCount) verified · "
            + "span \(Self.stockSpan(downloads)) · "
            + "guide \(Self.ageForTrace(downloads.lastFetched, now: now))"
        if upcoming.isEmpty {
            // **As a defect, not as a note.** An empty schedule is exactly the case the line was
            // built for — and without the debug switch `probe` stores nothing.
            Diagnostics.playbackProblem(row, since: nil)
        } else {
            Diagnostics.probe(row)
        }
    }

    /// The bundled channels per event — as a pure calculation so that it can be tested.
    ///
    /// The bundling itself lives in ``ChannelVariants``; here things are only assigned.
    /// Kept separate because the assignment has its own trap: an event carries **several**
    /// programme identifiers, and the channels from them belong together in **one**
    /// bundle — otherwise the same station would appear twice in the row because it is
    /// listed under two identifiers.
    static func groupByEvent(
        _ events: [SportEvent], channels: [String: [Channel]]
    ) -> [String: [ChannelVariants.VariantGroup]] {
        Dictionary(
            uniqueKeysWithValues: events.map { event in
                (event.id, ChannelVariants.bundles(event.epgIDs.flatMap { channels[$0] ?? [] }))
            })
    }

    /// Which of the four states applies — as a pure calculation so that it can be tested.
    ///
    /// **The order is the statement.** It runs from cause to effect: first no prefetch at
    /// all, then a prefetch without this window, then a window without sport. Whoever
    /// reverses it blames the filter for an empty prefetch — and exactly this confusion
    /// was behind "only one entry for today" on 2026-08-29.
    static func state(
        downloads: LiveLibrary.DownloadsState, sportsEvents: Int, inWindow: Int
    ) -> State {
        if sportsEvents > 0 && inWindow > 0 { return .ready }
        // The shared rule — the phone asks the same (Gegenprüfung SOLL-10).
        switch SportsSchedule.emptyReason(broadcasts: downloads.broadcasts, inWindow: downloads.inWindow) {
        case .noGuide: return .noGuide
        case .noWindow: return .noWindow
        case .noSport: return .noSport
        }
    }

    static func stockSpan(_ downloads: LiveLibrary.DownloadsState) -> String {
        guard let old = downloads.oldest, let youngest = downloads.newest else { return "leer" }
        let f = DateFormatter()
        f.dateFormat = "dd.MM. HH:mm"
        return "\(f.string(from: old)) – \(f.string(from: youngest))"
    }

    /// The age for the diagnostic line — English like every trace line; what the viewer reads
    /// is ``age`` (AP96, M7: until then this German sentence stood in the header too).
    static func ageForTrace(_ timestamp: Date?, now: Date = Date()) -> String {
        switch SportsSchedule.age(of: timestamp, now: now) {
        case .never: "never fetched"
        case .underAnHour: "less than an hour ago"
        case .hours(let hours): "\(hours) h ago"
        case .days(let days): "\(days) days ago"
        }
    }

    /// Recalculates ``shown`` and ``availableKinds`` — the one place where that happens.
    ///
    /// It is called by the three events that determine the result: a new list
    /// (``load()``), a different filter (`didSet` on ``filter``) and a changed watch list
    /// (``toggleTeam(_:)``, ``toggleCompetition(_:)``). Whoever adds a fourth source has
    /// to register it here — otherwise the TV shows a list that does not match its filter.
    /// The rules themselves are unchanged.
    ///
    /// **Filter from the settings, ordering and sports are calculated by ``Flows/SportsSchedule``**
    /// (AP58 R5, finding L4) — the same rules as on the phone. The schedule filter filters
    /// the list and not just the chips (open decision 4 of the concept, 2026-09-02).
    ///
    /// **Since AP96 the order is per part** (``Flows/SportsSchedule/divide(_:now:remembered:)``):
    /// a remembered match is pulled forward inside "running" or "up next", never above a
    /// running match (M2).
    private func updateView() {
        let now = max(readAt, clock())
        let allowed = SportsSchedule.filtered(events, choice: filterSelection)
        division = divided(allowed, now: now)
        shown = division.running + division.upcoming
        chips = SportsSchedule.chips(allowed, watchlist: memory, now: now, selected: filter)
        availableKinds = SportsSchedule.sports(in: events, choice: filterSelection)
    }

    private func divided(_ allowed: [SportEvent], now: Date) -> SportsSchedule.Division {
        let watchlist = memory
        let filter = filter
        let filtered = allowed.filter {
            SportsSchedule.applies(filter, to: $0, watchlist: watchlist, now: now)
        }
        return SportsSchedule.divide(filtered, now: now) { watchlist.marks($0) }
    }

    /// Moves the division on with the clock — a match that kicks off moves onto the rail, one
    /// that is over leaves it. Called by the view's half-minute tick; without it the rail would
    /// be the state of the moment of entering. **Publishes only when something moved**, so the
    /// tick does not redraw the section for nothing.
    public func tick() {
        let allowed = SportsSchedule.filtered(events, choice: filterSelection)
        guard divided(allowed, now: max(readAt, clock())) != division else { return }
        updateView()
    }

    /// The sports that exist and are not switched off — the chip row shows them from two on.
    @Published public private(set) var availableKinds: [SportKind] = []

    /// What the time of a row refers to — today, tomorrow, yesterday or earlier.
    ///
    /// The view only looks up its words for this; the calculation happens here, against
    /// exactly the clock reading that let the row in (``readAt``, stored on reading).
    /// A `Date()` of its own in the view — and likewise a clock freshly read here — could
    /// pass a different verdict over midnight than the cut.
    public func dayWord(of event: SportEvent) -> String? {
        SportsSchedule.dayWord(start: event.start, now: readAt, calendar: calendar)
    }

    /// The same reference as a value — what ``dayWord(of:)`` puts into words.
    public func timeRelation(of event: SportEvent) -> SportWindow.TimeRelation {
        SportWindow.timeRelation(start: event.start, now: readAt, calendar: calendar)
    }

    /// The channels of an event, in the order of its identifiers.
    public func channels(of event: SportEvent) -> [Channel] {
        event.epgIDs.flatMap { channelsByEPG[$0] ?? [] }
    }

    /// The channels of an event as stations — several feeds of the same channel are
    /// **one** entry (viewer finding 2026-08-29: for Waubedaut–Kafausko, 10 channels are shown).
    public func sportChannels(of event: SportEvent) -> [ChannelVariants.VariantGroup] {
        channelsByEvent[event.id] ?? []
    }

    /// The stations of an event, proven ones first, with their assignment and country
    /// (AP96, M1) — ``Flows/SportsSchedule/stations(_:for:)``, the same order as on the phone.
    public func stations(of event: SportEvent) -> [SportsSchedule.Station] {
        SportsSchedule.stations(sportChannels(of: event), for: event)
    }

    /// The two teams of a row — from the rule, not from the view (AP96, K1).
    public func teams(of event: SportEvent) -> [String] {
        SportsSchedule.teams(of: event)
    }

    /// Where a crest is loaded from — the file the sync stored, otherwise the web address
    /// (AP96, ``PlaylistKit/SportCrestStore``).
    public func crest(_ remote: String?) -> URL? {
        SportCrestStore.shared.address(for: remote)
    }

    /// The conference the event belongs to, among everything in the window.
    public func conference(of event: SportEvent) -> SportConference.Group? {
        SportsSchedule.conference(of: event, in: events)
    }

    /// Reads what the stations of an event show according to the guide — when the channel
    /// picker opens, not per row (AP96, M1).
    public func loadPicker(for event: SportEvent) async {
        let stations = stations(of: event)
        let moment = SportsSchedule.pickerMoment(for: event, now: clock())
        let listings = await library.storedProgrammes(
            for: stations.flatMap(\.bundle.variants), at: moment)
        var found: [String: Programme] = [:]
        for station in stations {
            found[station.id] = SportsSchedule.programme(of: station, in: listings, at: moment)
        }
        pickerProgrammes = found
    }

    // MARK: - Pressing

    /// What a press on a row does — decided here, so the view only follows (AP96, S4).
    public enum PressOutcome: Equatable {
        /// No station: nothing plays, and the view says why.
        case silent
        case play(ChannelVariants.VariantGroup)
        case choose
    }

    /// The outcome of a press — and for a silent one the mark the view shows its reason by.
    ///
    /// **Until AP96 the silent press ended in an empty `break`** — on the TV a press that does
    /// nothing looks like a broken button, and the row looked like every other one.
    public func press(_ event: SportEvent) -> PressOutcome {
        let stations = stations(of: event)
        switch stations.count {
        case 0:
            silentPress = event.id
            Diagnostics.probe("Schedule: press without a channel — \(event.title)")
            return .silent
        case 1:
            silentPress = nil
            return .play(stations[0].bundle)
        default:
            silentPress = nil
            return .choose
        }
    }

    /// Takes back the reason for a silent press — when the focus moves on.
    public func clearSilentPress() {
        if silentPress != nil { silentPress = nil }
    }

    // MARK: - Remembering

    /// The watch list orders the list: bookmarked items stand at the top within their
    /// section, and the "Bookmarked" filter lives entirely off it.
    public func toggleTeam(_ name: String) {
        update { $0.toggleTeam(name) }
    }

    public func toggleCompetition(_ name: String) {
        update { $0.toggleCompetition(name) }
    }

    /// Bookmark a single match — **which until 2026-09-26 only the phone could do**
    /// (B5).
    public func toggleMatch(_ event: SportEvent) {
        update { $0.toggleMatch(event.id) }
    }

    private func update(_ mutate: (inout SportReminderList) -> Void) {
        var fresh = noteStore.read()
        mutate(&fresh)
        noteStore.write(fresh)
        memory = fresh
        updateView()
    }
}

/// Keeps the schedule model alive across section changes.
///
/// **Visible load time only on first opening** (requirement 2026-08-16): Changing section
/// tears the view down, and a new model would start at "loading" every time. With the
/// kept model the list is there immediately on return — `load()` then refreshes it in
/// the background, and the state stays `ready` as long as events are present.
public final class SportKeeper: ObservableObject {

    private var kept: SportModel?

    public init() {}

    /// The one model — built on the first call, reused afterwards.
    public func model(for library: LiveLibrary) -> SportModel {
        if let kept { return kept }
        let model = SportModel(library: library)
        kept = model
        return model
    }

    /// Stops the kept model's self-refresh, if one runs — a channel starts (AP96, MUSS-1).
    public func stopFetch() {
        kept?.stopFetch()
    }
}

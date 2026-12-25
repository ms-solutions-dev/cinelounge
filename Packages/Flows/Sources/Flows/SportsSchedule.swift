import Core
import Foundation
import Sport

/// **What the schedule shows — one window, one filter, one ordering for both devices**
/// (AP58 R5, finding L4, 2026-09-26).
///
/// **Until then each device calculated on its own**, and the phone was off in two places:
///
/// - **The window.** The phone read from two hours back until five in the morning; the
///   TV reads, per ``SportWindow``, the next 24 hours **and two days back**. The look-back
///   is not a bonus: only by reading the first broadcast too can the schedule recognise
///   its repeats as repeats (first-wins rule in ``SportPlan``). The phone therefore saw
///   Friday's match on Sunday as a new broadcast.
/// - **The filter.** The phone wrote its choice under a key of its own, which its
///   schedule never read until 2026-09-26; the TV reads ``SportFilterSettings``. Now both
///   read the same one, and it filters the list on both (decision 4 of the sports
///   concept, 2026-09-02).
///
/// **Calculations and no state**, for the same reason as ``LiveCatalog``: the two
/// schedule models are built differently (a filter bar on the TV, chip rows with
/// counts on the phone). **Since B5 (decision 27) there is one watchlist for both**
/// (``Core/SportReminderList``: follow a club or competition **and** mark a single match).
/// **Since AP96 both devices are built the same** (variant B): one chip row (``Chip``), the
/// division into running and upcoming (``divide(_:now:remembered:)``), the rail
/// (``rail(_:)``) and the age of the guide (``GuideAge``) are calculated here.
public nonisolated enum SportsSchedule {

    // MARK: - The window

    /// The window for "now" — ``SportWindow/span(now:)``, on both devices.
    ///
    /// Reading runs from ``SportWindow/Span/readAlongFrom`` to
    /// ``SportWindow/Span/readUntil``; what is shown is ``inWindow(_:span:now:)``.
    public static func window(now: Date) -> SportWindow.Span {
        SportWindow.span(now: now)
    }

    /// The beat at which an open view reloads — **the full hour in which the read window
    /// jumps.**
    ///
    /// Until 2026-09-26 the phone tied its reload to the broadcast day (five o'clock in the
    /// morning); with a rolling window that would, after a long evening, cut off exactly the
    /// matches that start after midnight. Reading more often than hourly would gain
    /// nothing: ``SportWindow/cadence`` is the step in which the read window changes at all,
    /// and with it the key of the result cache.
    public static func readInterval(um now: Date) -> Date {
        window(now: now).readAlongFrom.addingTimeInterval(SportWindow.lookback)
    }

    /// What of it may appear in the window — ``SportWindow/list(_:span:now:)``: not
    /// over, and no look-back.
    public static func inWindow(
        _ events: [SportEvent], span: SportWindow.Span, now: Date
    ) -> [SportEvent] {
        SportWindow.list(events, span: span, now: now)
    }

    // MARK: - The filter from the settings

    /// The events whose sport is not switched off.
    public static func filtered(
        _ events: [SportEvent], choice: SportFilterSettings
    ) -> [SportEvent] {
        events.filter { choice.isEnabled($0.kind) }
    }

    /// The sports that exist and are not switched off — **in the order of their first
    /// appearance.**
    public static func sports(
        in events: [SportEvent], choice: SportFilterSettings
    ) -> [SportKind] {
        var seen: [SportKind] = []
        for event in events where choice.isEnabled(event.kind) {
            if !seen.contains(event.kind) { seen.append(event.kind) }
        }
        return seen
    }

    // MARK: - The chips

    /// **One chip row on both devices: All / Mine / one per sport** (AP96).
    ///
    /// Until AP96 the TV had "All / Marked / Confirmed / sports" without numbers, the phone
    /// two rows with numbers — sports and channels. "Confirmed" answered a question of the
    /// development and not of the viewer; its information now stands at the row ("Sender
    /// vermutet", ``Core/SportEvent/channelsAreAssumed``). The channel row of the phone is gone,
    /// so that both devices show the same chips.
    ///
    /// The chips are mutually exclusive — one press selects one, "All" clears.
    public enum Chip: Hashable, Sendable {
        case all
        /// What is marked or whom one follows (``Core/SportReminderList/marks(_:)``).
        case mine
        /// Only what is running — set by the card "All running" at the end of the rail, not by
        /// a chip of its own; while it applies, the chip row shows it so that it can be seen.
        case running
        case kind(SportKind)

        /// The label of the chip — the sport's own label for a sport.
        public var key: String {
            switch self {
            case .all: "common.all"
            case .mine: "sport.mine"
            case .running: "sport.now"
            case .kind(let kind): kind.labelKey
            }
        }

        /// A stable identifier — for the focus on the TV and for tests.
        public var id: String {
            switch self {
            case .all: "all"
            case .mine: "mine"
            case .running: "running"
            case .kind(let kind): kind.rawValue
            }
        }
    }

    /// Whether an event passes a chip.
    public static func applies(
        _ chip: Chip, to event: SportEvent, watchlist: SportReminderList, now: Date
    ) -> Bool {
        switch chip {
        case .all: true
        case .mine: watchlist.marks(event)
        case .running: event.isRunning(at: now)
        case .kind(let kind): event.kind == kind
        }
    }

    /// A chip with the number a press on it delivers.
    public struct ChipCount: Hashable, Sendable {
        public let chip: Chip
        public let count: Int

        public init(chip: Chip, count: Int) {
            self.chip = chip
            self.count = count
        }
    }

    /// **The chip row and its numbers** — the same on both devices.
    ///
    /// - "All" always.
    /// - "Mine" only with something behind it or while it is selected — a chip with zero
    ///   delivers nothing (the phone's rule since B6).
    /// - "Running" only while it is selected (see ``Chip/running``).
    /// - The sports only when there are at least two — a switch with one position is none.
    public static func chips(
        _ events: [SportEvent], watchlist: SportReminderList, now: Date, selected: Chip
    ) -> [ChipCount] {
        var row = [ChipCount(chip: .all, count: events.count)]
        let mine = events.count(where: { watchlist.marks($0) })
        if mine > 0 || selected == .mine { row.append(ChipCount(chip: .mine, count: mine)) }
        if selected == .running {
            row.append(ChipCount(chip: .running, count: events.count(where: { $0.isRunning(at: now) })))
        }
        var kinds: [SportKind] = []
        var tally: [SportKind: Int] = [:]
        for event in events {
            if tally[event.kind] == nil { kinds.append(event.kind) }
            tally[event.kind, default: 0] += 1
        }
        let selectedKindIsShown = kinds.count > 1 || { if case .kind = selected { true } else { false } }()
        if selectedKindIsShown {
            row += kinds.map { ChipCount(chip: .kind($0), count: tally[$0] ?? 0) }
        }
        return row
    }

    /// The chip that applies after a reload — **the chosen one, as long as it still exists**.
    ///
    /// **On entering, both devices stand on "All"** (requirement 2026-08-16: whoever opens the
    /// section wants to see the day; AP96, K6 after the Gegenprüfung, SOLL-13). Inside a visit
    /// a reload — the minute, the refresh — keeps the chip; only one that no longer has anything
    /// behind it (the sport is gone, nothing runs any more) falls back to "All".
    public static func validated(
        _ chip: Chip, in events: [SportEvent], watchlist: SportReminderList, now: Date
    ) -> Chip {
        switch chip {
        case .all: return .all
        case .mine, .running, .kind:
            return events.contains { applies(chip, to: $0, watchlist: watchlist, now: now) } ? chip : .all
        }
    }

    // MARK: - Running, soon, later

    /// What counts as "soon" — the first hour.
    public static let soonSpan: TimeInterval = 3600

    /// **The three parts of the schedule** — until AP96 only in the phone model, now here for
    /// both devices (AP96).
    ///
    /// Variant B shows ``running`` as the rail and ``upcoming`` as the list "Up next"; the
    /// order inside each part is ``arrange(_:remembered:)``.
    public struct Division: Equatable, Sendable {
        public let running: [SportEvent]
        public let soon: [SportEvent]
        public let later: [SportEvent]

        /// The list under the rail — soon first, then later, each sorted by itself.
        public var upcoming: [SportEvent] { soon + later }

        /// Nothing in any part — the state before the first load.
        public static let empty = Division(running: [], soon: [], later: [])
    }

    /// Divides the events into running, soon and later — **remembered items are pulled forward
    /// only inside their own part** (AP96, M2).
    ///
    /// Until AP96 the TV sorted remembered items over the whole list: whoever followed a club
    /// had tomorrow's 18:00 match above five matches that were running right now. What is over
    /// appears nowhere — the schedule is a question about this evening, not a chronicle.
    public static func divide(
        _ events: [SportEvent], now: Date, remembered: (SportEvent) -> Bool
    ) -> Division {
        let soonUntil = now.addingTimeInterval(soonSpan)
        var running: [SportEvent] = []
        var soon: [SportEvent] = []
        var later: [SportEvent] = []
        for event in events {
            if event.isRunning(at: now) {
                running.append(event)
            } else if event.start > now, event.start <= soonUntil {
                soon.append(event)
            } else if event.start > soonUntil {
                later.append(event)
            }
        }
        return Division(
            running: arrange(running, remembered: remembered),
            soon: arrange(soon, remembered: remembered),
            later: arrange(later, remembered: remembered))
    }

    // MARK: - The rail "Running now"

    /// At most this many cards — on a Saturday 21 matches run at 15:30 (measured in the
    /// concept), that would be five screen widths.
    public static let railLimit = 8

    /// The rail: the first ``railLimit`` running matches (remembered first, they come sorted
    /// from ``divide(_:now:remembered:)``) and how many did not fit.
    public struct Rail: Equatable, Sendable {
        public let cards: [SportEvent]
        /// How many running matches are not on the rail — then the card "All running" ends it.
        public let hidden: Int

        public var endsWithAllCard: Bool { hidden > 0 }
    }

    /// The rail for the running matches — **empty when nothing runs**, then it is not drawn.
    public static func rail(_ running: [SportEvent]) -> Rail {
        Rail(cards: Array(running.prefix(railLimit)), hidden: max(0, running.count - railLimit))
    }

    // MARK: - The order

    /// **Marked first, then by kick-off, with equal times by title.**
    ///
    /// The last tiebreaker is not decoration: `sorted` is not stable, and without it
    /// simultaneous events swapped places on redraw (on-device finding 2026-08-16: the sort
    /// order did not seem to work cleanly). On the phone it was missing until
    /// 2026-09-26.
    ///
    /// **Applied per part** (``divide(_:now:remembered:)``), never over the whole list.
    public static func arrange(
        _ events: [SportEvent], remembered: (SportEvent) -> Bool
    ) -> [SportEvent] {
        events.sorted { links, right in
            let leftBookmarked = remembered(links)
            let rightBookmarked = remembered(right)
            if leftBookmarked != rightBookmarked { return leftBookmarked }
            if links.start != right.start { return links.start < right.start }
            return links.title < right.title
        }
    }

    // MARK: - Teams and crests

    /// **The two teams of a row** — for the follow menu and the two-line card (AP96, K1).
    ///
    /// Until AP96 both views called ``Core/SportPlan/pairing(in:)`` themselves; the concept
    /// forbids sport rules in a view (section 4). Empty when the title carries no pairing (a
    /// race, a tournament day).
    public static func teams(of event: SportEvent) -> [String] {
        guard let pairing = SportPlan.pairing(in: event.title) else { return [] }
        return [pairing.home, pairing.away]
    }

    /// The stand-in for a missing crest: up to two initials of the club name.
    ///
    /// "Westfalia Erzfeld" → "WE", "Lumen" → "LU". Filler words of the club (``SportPlan``'s
    /// affixes such as "FC", "SV") are skipped, so that "FC Lumen" does not become "FL".
    public static func initials(_ team: String) -> String {
        let words = team.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        let significant = words.filter { !SportPlan.clubAffixes.contains($0.lowercased()) }
        let chosen = significant.isEmpty ? words : significant
        switch chosen.count {
        case 0: return "?"
        case 1: return String(chosen[0].prefix(2)).uppercased()
        default: return (String(chosen[0].prefix(1)) + String(chosen[1].prefix(1))).uppercased()
        }
    }

    // MARK: - Countdown

    /// Hours and minutes until a kickoff — never negative.
    public static func countdown(until start: Date, now: Date) -> (hours: Int, minutes: Int) {
        let minutes = max(0, Int(start.timeIntervalSince(now) / 60))
        return (minutes / 60, minutes % 60)
    }

    // MARK: - The conference

    /// **The conference a match belongs to** — several matches of the same competition kicking
    /// off together (AP96, M1).
    ///
    /// On a Bundesliga Saturday all five matches get the same placeholder channels; the
    /// channel picker then says "5 matches at the same time" instead of letting the viewer
    /// guess why every match lists the same channels. `nil` for a match on its own.
    public static func conference(of event: SportEvent, in events: [SportEvent]) -> SportConference.Group? {
        for entry in SportConference.grouped(events.sorted { $0.start < $1.start }) {
            if case .conference(let group) = entry, group.matches.contains(where: { $0.id == event.id }) {
                return group
            }
        }
        return nil
    }

    // MARK: - Stations for the channel picker

    /// A station of a row with what is known about it (AP96, M1 and S5).
    public struct Station: Identifiable, Equatable, Sendable {
        /// The feeds of the station, the best first (``Core/ChannelVariants``).
        public let bundle: ChannelVariants.VariantGroup
        /// How the station got onto the row — the strongest of its feeds.
        public let assignment: SportEvent.Assignment
        /// The country code of the programme identifier ("DE", "TR") — `nil` without one.
        public let country: String?

        public var id: String { bundle.id }
    }

    /// The order of the assignments in the picker — proof first, expectation last.
    static func rank(_ assignment: SportEvent.Assignment) -> Int {
        switch assignment {
        case .broadcastPlan: 0
        case .magazine: 1
        case .channelName: 2
        case .guide: 3
        case .placeholder: 4
        case .board: 5
        }
    }

    /// The key under which a channel stands in ``Core/SportEvent/epgIDs`` — the programme
    /// identifier, otherwise its own (League Pass channels).
    public static func key(of channel: Channel) -> String {
        if let epg = channel.epgID, !epg.isEmpty { return epg }
        return channel.id
    }

    /// **The stations of a row, proven ones first** — the same order on both devices.
    ///
    /// Until AP96 the picker listed the names in the order of the identifiers, and the sure
    /// channel could stand behind two guessed ones. The order inside a rank stays that of the
    /// row (``Core/SportEvent/epgIDs``), which the matching chose deliberately.
    public static func stations(
        _ bundles: [ChannelVariants.VariantGroup], for event: SportEvent
    ) -> [Station] {
        let stations = bundles.map { bundle in
            let keys = bundle.variants.map(key(of:)).filter { event.epgIDs.contains($0) }
            let strongest =
                keys.map { event.assignment(for: $0) }.min { rank($0) < rank($1) }
                ?? event.assignment(for: key(of: bundle.best))
            return Station(
                bundle: bundle, assignment: strongest,
                country: bundle.variants.lazy.compactMap { country(of: $0) }.first)
        }
        return stations.enumerated()
            .sorted { left, right in
                let l = rank(left.element.assignment)
                let r = rank(right.element.assignment)
                return l != r ? l < r : left.offset < right.offset
            }
            .map(\.element)
    }

    /// The country code of a programme identifier: `arenaspor1.tr` → "TR" — the same rule as
    /// the broadcast plan's country check.
    ///
    /// From a fixed list of country codes, otherwise from the name in front ("DE: …") —
    /// `rasensport2.hd` is no country "HD" (Gegenprüfung SOLL-2).
    public static func country(of channel: Channel) -> String? {
        let code =
            channel.epgID.flatMap(SportBroadcastPlan.countryCode(ofEPG:))
            ?? SportBroadcastPlan.countryCode(ofName: channel.name)
        return code?.uppercased()
    }

    /// The moment the picker asks the guide about: the kickoff, or now when it is running.
    public static func pickerMoment(for event: SportEvent, now: Date) -> Date {
        max(event.start, now)
    }

    /// **What a station shows at that moment according to the guide** — from the listings
    /// keyed by channel identifier (``PlaylistKit``'s `storedProgrammes`). The first feed that
    /// knows something answers; feeds of a station share their programme.
    public static func programme(
        of station: Station, in listings: [String: [Programme]], at moment: Date
    ) -> Programme? {
        for channel in station.bundle.variants {
            if let found = listings[channel.id]?.first(where: { $0.start <= moment && $0.end > moment }) {
                return found
            }
        }
        return nil
    }

    // MARK: - Why the schedule is empty

    /// Why a schedule shows nothing — **the same three causes on both devices** (AP96,
    /// Gegenprüfung SOLL-10). Until then the phone knew only "no stock" and "empty", and with an
    /// old stock it said "programmes for today, but no live sport" — which was false.
    public enum EmptyReason: Equatable, Sendable {
        /// No guide in the stock — fetch it first.
        case noGuide
        /// A stock, but none of it in the window — the guide is old (it reaches about a day).
        case noWindow
        /// Broadcasts in the window, none of them live sport.
        case noSport
    }

    /// **The order is the statement**: from cause to effect — first no stock at all, then a
    /// stock without this window, then a window without sport.
    ///
    /// - Parameter inWindow: how many broadcasts of the stock fall into the window; `nil` when
    ///   the source cannot say (then a filled stock counts as covering it).
    public static func emptyReason(broadcasts: Int, inWindow: Int?) -> EmptyReason {
        if broadcasts == 0 { return .noGuide }
        if inWindow == 0 { return .noWindow }
        return .noSport
    }

    // MARK: - The age of the guide

    /// From which age the guide refreshes itself when the section is opened (AP96, S3).
    public static let refreshAfter: TimeInterval = 6 * 3600
    /// From which age the age stands in the warning colour, rows or not (concept, section 5).
    public static let staleAfter: TimeInterval = 24 * 3600

    /// How old the guide is — **as a value, the words are the view's** (AP96, M7).
    ///
    /// Until AP96 the TV model returned fixed German sentences ("vor 3 h", "nie geholt"), and
    /// the Turkish and English interface showed German there.
    public enum GuideAge: Equatable, Sendable {
        case never
        case underAnHour
        case hours(Int)
        case days(Int)
    }

    public static func age(of lastFetched: Date?, now: Date) -> GuideAge {
        guard let lastFetched else { return .never }
        let hours = Int(now.timeIntervalSince(lastFetched) / 3600)
        if hours < 1 { return .underAnHour }
        if hours < 48 { return .hours(hours) }
        return .days(hours / 24)
    }

    /// The age in the words of the language that applies (M7) — the same sentence on both
    /// devices.
    public static func ageWords(_ age: GuideAge) -> String {
        switch age {
        case .never: AppLanguageSetting.text("sport.age.never")
        case .underAnHour: AppLanguageSetting.text("sport.age.recent")
        case .hours(let hours): AppLanguageSetting.text("sport.age.hours \(hours)")
        case .days(let days): AppLanguageSetting.text("sport.age.days \(days)")
        }
    }

    /// "in 2 h 5 min" — the countdown in words (M3: until AP96 only on the TV).
    public static func countdownWords(until start: Date, now: Date) -> String {
        let left = countdown(until: start, now: now)
        if left.hours > 0 {
            return String(format: AppLanguageSetting.text("sport.inHours"), left.hours, left.minutes)
        }
        return String(format: AppLanguageSetting.text("sport.inMinutes"), left.minutes)
    }

    /// The day above the time — "Tomorrow", "yesterday", a date, or `nil` for today (M3: until
    /// AP96 the phone showed tomorrow's 10:30 as a bare "10:30").
    public static func dayWord(start: Date, now: Date, calendar: Calendar) -> String? {
        switch SportWindow.timeRelation(start: start, now: now, calendar: calendar) {
        case .today: nil
        case .tomorrow: AppLanguageSetting.text("sport.tomorrow")
        case .yesterday: AppLanguageSetting.text("sport.yesterday")
        case .earlier: start.formatted(.dateTime.day().month())
        }
    }

    /// Where a station's assignment comes from, in a word for the picker (M1).
    public static func assignmentWords(_ assignment: SportEvent.Assignment) -> String {
        switch assignment {
        case .broadcastPlan: AppLanguageSetting.text("sport.origin.plan")
        case .magazine, .guide: AppLanguageSetting.text("sport.origin.guide")
        case .channelName: AppLanguageSetting.text("sport.origin.name")
        case .placeholder, .board: AppLanguageSetting.text("sport.origin.assumed")
        }
    }

    /// Whether the age stands in the warning colour.
    public static func isStale(_ lastFetched: Date?, now: Date) -> Bool {
        guard let lastFetched else { return false }
        return now.timeIntervalSince(lastFetched) >= staleAfter
    }

    /// **Whether opening the section fetches the guide by itself** (AP96, S3).
    ///
    /// Until AP96 the guide was fetched only on a press, and the section aged silently: it
    /// reaches about +24 h, so whoever had not pressed for a day saw a thinned-out list. The
    /// fetch takes minutes over a thin line and holds the provider's only connection — it
    /// therefore never runs while a channel is playing, and not for a guide that was never
    /// fetched (that is a setup, the button says so).
    ///
    /// **After a sync that nobody answered it pauses** for ``retryPause`` (Gegenprüfung SOLL-3):
    /// without a network every entry into the section started a new attempt.
    public static func refreshesByItself(
        lastFetched: Date?, lastFailure: Date? = nil, now: Date, isPlaying: Bool, isFetching: Bool
    ) -> Bool {
        guard let lastFetched, !isPlaying, !isFetching else { return false }
        if let lastFailure, lastFailure > lastFetched, now.timeIntervalSince(lastFailure) < retryPause {
            return false
        }
        return now.timeIntervalSince(lastFetched) >= refreshAfter
    }

    /// How long the self-refresh waits after a sync that nobody answered.
    public static let retryPause: TimeInterval = 30 * 60
}

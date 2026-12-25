import Foundation
import Testing

@testable import Core
@testable import Sport

/// **The foundation of the sports redesign** (AP96): the end of a match, the broadcast plan
/// per country, the watch list by team cores and the assignment per channel. All clubs and
/// competitions are invented.
@Suite("Sports foundation (AP96)")
struct SportFoundationTests {

    private let kickoff = Date(timeIntervalSinceReferenceDate: 820_000_000)

    private func programme(_ title: String, epg: String, offset: TimeInterval = 0) -> Programme {
        Programme(
            id: "\(epg)-\(title)", channelID: epg, title: title,
            start: kickoff.addingTimeInterval(offset),
            end: kickoff.addingTimeInterval(offset + 3 * 3600))
    }

    private func fixture(
        _ home: String, _ away: String, kind: SportKind = .football,
        state: SportFixture.State? = nil, stateAt: Date? = nil
    ) -> SportFixture {
        SportFixture(
            id: "77", kind: kind, league: "Nordliga", home: home, away: away, start: kickoff,
            state: state, stateAt: stateAt)
    }

    // MARK: - S1 · The end of a match

    @Test("A basketball game is still running 130 minutes after tip-off (S1)")
    func basketballOutlastsTwoHours() throws {
        let events = SportMatch.events(
            fixtures: [fixture("Dünenkamp Gulls", "Torvik Basket", kind: .basketball)],
            programmes: [programme("Dünenkamp Gulls - Torvik Basket", epg: "korbsport.de")])
        let event = try #require(events.first)
        #expect(event.isRunning(at: kickoff.addingTimeInterval(130 * 60)) == true)
        #expect(event.end == kickoff.addingTimeInterval(SportKind.basketball.typicalDuration))
    }

    @Test("The duration follows the sport: football 2 h, basketball 2 h 45, American football 3 h 30")
    func durationPerSport() {
        #expect(SportKind.football.typicalDuration == 2 * 3600 + 15 * 60)
        #expect(SportKind.basketball.typicalDuration == 2 * 3600 + 45 * 60)
        #expect(SportKind.iceHockey.typicalDuration == 2 * 3600 + 45 * 60)
        #expect(SportKind.americanFootball.typicalDuration == 3 * 3600 + 30 * 60)
    }

    @Test("A match the source saw live outlasts the table; a finished one ends at the report")
    func stateFromTheSource() {
        let lateReport = kickoff.addingTimeInterval(2 * 3600 + 10 * 60)
        let extraTime = fixture("Hafenstadt 04", "SV Lindental", state: .live, stateAt: lateReport)
        #expect(extraTime.expectedEnd == lateReport.addingTimeInterval(SportFixture.liveGrace))

        let earlyReport = kickoff.addingTimeInterval(100 * 60)
        let over = fixture("Hafenstadt 04", "SV Lindental", state: .finished, stateAt: earlyReport)
        #expect(over.expectedEnd == earlyReport)

        let planned = fixture("Hafenstadt 04", "SV Lindental", state: .scheduled, stateAt: kickoff)
        #expect(planned.expectedEnd == kickoff.addingTimeInterval(2 * 3600 + 15 * 60))
    }

    // MARK: - S2 · The broadcast plan replaces only its own country

    @Test("A German channel that names the match stays next to the plan's Turkish channel (S2)")
    func planKeepsOtherCountries() throws {
        let channels = [
            SportChannel(id: "1", name: "TR: Kanal Tribüne", epgID: "kanaltribune.tr"),
            SportChannel(id: "2", name: "DE: Rasen Sport 1", epgID: "rasensport1.de"),
            SportChannel(id: "3", name: "TR: Kanal Stadyum", epgID: "kanalstadyum.tr"),
        ]
        let slot = SportBroadcastPlan.BroadcastSlot(
            match: "Westfalia Erzfeld - Elbhafener SV", home: "Westfalia Erzfeld",
            away: "Elbhafener SV", kickoff: kickoff, channels: ["Kanal Tribüne"], land: "tr")
        let events = SportMatch.events(
            fixtures: [fixture("Westfalia Erzfeld", "Elbhafener SV")],
            programmes: [
                programme("Nordliga: Westfalia Erzfeld - Elbhafener SV", epg: "rasensport1.de"),
                // The same country as the plan: the plan replaces it.
                programme("Westfalia Erzfeld - Elbhafener SV", epg: "kanalstadyum.tr"),
            ],
            channels: channels, broadcastPlan: [slot])

        let event = try #require(events.first)
        #expect(event.epgIDs == ["kanaltribune.tr", "rasensport1.de"])
        #expect(event.evidence == .broadcastPlan)
        #expect(event.assignment(for: "kanaltribune.tr") == .broadcastPlan)
        #expect(event.assignment(for: "rasensport1.de") == .magazine)
    }

    /// **Identifiers without a country** (Gegenprüfung SOLL-2): a channel whose ID says no
    /// country stays unless its name puts it into the plan's country; `.hd` is no country.
    @Test("Without a country code the name decides, and .hd is no country (S2)")
    func planReadsTheNameWhenTheIDSaysNothing() throws {
        let channels = [
            SportChannel(id: "1", name: "TR: Kanal Tribüne", epgID: "kanaltribune.tr"),
            SportChannel(id: "2", name: "Rasen Sport 1", epgID: "RasenSport1"),
            SportChannel(id: "3", name: "TR: Kanal Stadyum", epgID: "KanalStadyum"),
            SportChannel(id: "4", name: "TR: Kanal Tribün 2", epgID: "kanaltribun2.hd"),
        ]
        let slot = SportBroadcastPlan.BroadcastSlot(
            match: "Westfalia Erzfeld - Elbhafener SV", home: "Westfalia Erzfeld",
            away: "Elbhafener SV", kickoff: kickoff, channels: ["Kanal Tribüne"], land: "tr")
        let events = SportMatch.events(
            fixtures: [fixture("Westfalia Erzfeld", "Elbhafener SV")],
            programmes: [
                programme("Westfalia Erzfeld - Elbhafener SV", epg: "RasenSport1"),
                programme("Westfalia Erzfeld - Elbhafener SV", epg: "KanalStadyum"),
                programme("Westfalia Erzfeld - Elbhafener SV", epg: "kanaltribun2.hd"),
            ],
            channels: channels, broadcastPlan: [slot])

        let event = try #require(events.first)
        #expect(event.epgIDs == ["kanaltribune.tr", "RasenSport1"])
        #expect(SportBroadcastPlan.countryCode(ofEPG: "rasensport2.hd") == nil)
        #expect(SportBroadcastPlan.countryCode(ofName: "KIES: Pusula Sport") == nil)
        #expect(SportBroadcastPlan.countryCode(ofName: "DE | Rasen Sport") == "de")
    }

    // MARK: - M1 · Assignment per channel, "Sender vermutet"

    @Test("A placeholder channel is assumed, a title proof is not")
    func assumedChannels() {
        let placeholder = SportEvent(
            id: "fixture#1", kind: .football, competition: "Nordliga", title: "A - B",
            start: kickoff, end: kickoff, epgIDs: ["x.de"], competitionPath: "soccer/ger.1",
            assignments: ["x.de": .placeholder])
        #expect(placeholder.channelsAreAssumed)

        let proven = SportEvent(
            id: "fixture#2", kind: .football, competition: "Nordliga", title: "A - B",
            start: kickoff, end: kickoff, epgIDs: ["x.de", "y.de"], isVerified: true,
            assignments: ["x.de": .placeholder, "y.de": .magazine])
        #expect(!proven.channelsAreAssumed)

        // Stored before AP96: no assignments, derived from the evidence.
        let legacy = SportEvent(
            id: "fixture#3", kind: .football, competition: nil, title: "A - B", start: kickoff,
            end: kickoff, epgIDs: ["x.de"])
        #expect(legacy.assignment(for: "x.de") == .placeholder)
        let heuristic = SportEvent(
            id: "football#a-b#1", kind: .football, competition: nil, title: "A - B",
            start: kickoff, end: kickoff, epgIDs: ["x.de"])
        #expect(heuristic.assignment(for: "x.de") == .guide)
        #expect(!heuristic.channelsAreAssumed)
    }

    // MARK: - M4 · Kickoff or broadcast start

    @Test("Rows from a fixture or the plan carry the kickoff, heuristic rows the broadcast start (M4)")
    func kickoffOrBroadcast() {
        func event(_ id: String) -> SportEvent {
            SportEvent(
                id: id, kind: .football, competition: nil, title: "A - B", start: kickoff,
                end: kickoff, epgIDs: [])
        }
        #expect(event("fixture#espn#1").startIsKickoff)
        #expect(event("sendeplan#a-b#1").startIsKickoff)
        #expect(!event("football#nordliga#ab#1").startIsKickoff)
    }

    // MARK: - M5 · Following by team cores

    private func match(_ title: String) -> SportEvent {
        SportEvent(
            id: title, kind: .football, competition: nil, title: title, start: kickoff,
            end: kickoff, epgIDs: [])
    }

    @Test("A followed club does not hit clubs that merely contain its name (M5)")
    func followingIsNotASubstring() {
        var watchlist = SportReminderList()
        watchlist.toggleTeam("Lumen")
        #expect(watchlist.follows(match("Lumen - Varda Spor")))
        #expect(!watchlist.follows(match("FC Lumenthal - Brisa")))
        #expect(!watchlist.follows(match("Lumen Harbour - Orlo City")))
    }

    @Test("A club followed in the source's spelling is found in German and Turkish (M5)")
    func followingAcrossLanguages() {
        var watchlist = SportReminderList()
        watchlist.toggleTeam("Bergland Munich")
        #expect(watchlist.follows(match("Bergland München - Elbhafen")))
        #expect(watchlist.follows(match("B. Münih - Elbhafen")))
        #expect(!watchlist.follows(match("Elbhafen - Torvik")))
    }

    @Test("The same-team rule: every word of the side belongs to the followed club")
    func sameTeamRule() {
        #expect(SportMatch.isSameTeam("Bergland München", as: "Bergland Munich"))
        #expect(SportMatch.isSameTeam("Bergland Munich", as: "Bergland München"))
        #expect(!SportMatch.isSameTeam("Lumen Harbour", as: "Lumen"))
        #expect(!SportMatch.isSameTeam("Varda Spor", as: "Lumen"))
    }

    /// **A generic word is no licence** (Gegenprüfung MUSS-2): the cores drop "real", "ac" and
    /// "fc", and the city that remained hit the other club of the same city. Invented clubs of
    /// the same make first, then the real pairs from the finding — ESPN writes them so.
    @Test("Same city, other club: no hit (MUSS-2)")
    func sameCityOtherClub() {
        #expect(!SportMatch.isSameTeam("Real Corvana", as: "Atletico Corvana"))
        #expect(!SportMatch.isSameTeam("AC Velmora", as: "Inter Velmora"))
        #expect(!SportMatch.isSameTeam("Varnes FC", as: "Varnes Saint-Aubin"))

        #expect(!SportMatch.isSameTeam("real madrid", as: "Atletico Madrid"))
        #expect(!SportMatch.isSameTeam("Atletico Madrid", as: "real madrid"))
        #expect(!SportMatch.isSameTeam("AC Milan", as: "Inter Milan"))
        #expect(!SportMatch.isSameTeam("Inter", as: "AC Milan"))
        #expect(!SportMatch.isSameTeam("Paris FC", as: "Paris Saint-Germain"))
        #expect(!SportMatch.isSameTeam("PSG", as: "Paris FC"))
    }

    /// The other half: short forms and the source's full names find each other.
    ///
    /// Club names in lower case on purpose: the comparison folds case, and the public export
    /// replaces some of the capitalised ones with invented names that no table knows.
    @Test("Short form and full name: a hit (MUSS-2)")
    func shortFormAndFullName() {
        #expect(SportMatch.isSameTeam("PSG", as: "Paris Saint-Germain"))
        #expect(SportMatch.isSameTeam("Paris Saint-Germain", as: "PSG"))
        #expect(SportMatch.isSameTeam("man united", as: "manchester united"))
        #expect(SportMatch.isSameTeam("man utd", as: "manchester united"))
        #expect(SportMatch.isSameTeam("Inter", as: "Internazionale"))
        #expect(SportMatch.isSameTeam("Inter Milan", as: "Internazionale"))
        #expect(SportMatch.isSameTeam("athletic bilbao", as: "athletic club"))
        #expect(SportMatch.isSameTeam("real madrid", as: "real madrid"))
        #expect(SportMatch.isSameTeam("FC Bergland München", as: "Bergland Munich"))
        #expect(SportMatch.isSameTeam("B. Münih", as: "Bergland Munich"))
    }

    /// Through the watch list, as the chip "Mine" asks it.
    @Test("Following Atletico does not put Real under “Mine” (MUSS-2)")
    func followingThroughTheList() {
        var watchlist = SportReminderList()
        watchlist.toggleTeam("Atletico Madrid")
        #expect(watchlist.follows(match("Atletico Madrid - Sevilla")))
        #expect(!watchlist.follows(match("real madrid - Valencia")))
        watchlist.toggleTeam("Atletico Madrid")
        watchlist.toggleTeam("Paris Saint-Germain")
        #expect(watchlist.follows(match("PSG - Lyon")))
        #expect(!watchlist.follows(match("Paris FC - Lyon")))
    }
}

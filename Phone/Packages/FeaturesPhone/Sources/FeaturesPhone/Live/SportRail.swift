import Core
import DesignSystemPhone
import Flows
import PlaylistKit
import Sport
import SwiftUI

/// The rail "Running now" — **the recognition mark of both devices** (AP96, variant B).
///
/// At most eight cards, remembered matches first (``Flows/SportsSchedule/rail(_:)``), then a
/// card "All running" that sets the chip. The phone swipes it, the TV focuses it; the cards
/// carry the same parts: competition and LIVE on top, the two crests with the pairing,
/// "since 20:30", the first station. With nothing running the rail is not there at all.
struct SportRail: View {

    let rail: SportsSchedule.Rail
    let stations: (SportEvent) -> [SportsSchedule.Station]
    let watchlist: SportReminderList
    let matches: (SportEvent) -> Void
    let memorize: (SportEvent) -> Void
    let followClub: (String) -> Void
    let followCompetition: (String) -> Void
    let showAll: () -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: Metrics.targetSpacing) {
                ForEach(rail.cards) { event in
                    card(event)
                }
                if rail.endsWithAllCard {
                    allCard
                }
            }
            .padding(.horizontal, MetricsBoard.phone.margin)
            .padding(.vertical, 4)
        }
    }

    private func card(_ event: SportEvent) -> some View {
        let stations = stations(event)
        return Button {
            matches(event)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Text(verbatim: competitionWords(event).uppercased())
                        .font(TypeLevel.lowercased.font)
                        .foregroundStyle(ColorRole.textQuiet.color)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    LiveBadge()
                }
                SportPairing(event: event)
                    .padding(.top, 10)
                Text(verbatim: sinceWords(event))
                    .font(TypeLevel.lowercased.font)
                    .foregroundStyle(ColorRole.textMatt.color)
                    .padding(.top, 8)
                    .padding(.bottom, 6)
                SportStationLine(event: event, stations: stations)
            }
            .padding(14)
            .frame(width: 236, alignment: .topLeading)
            .background(ColorRole.surface.color, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .opacity(stations.isEmpty ? 0.6 : 1)
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(spoken(event, stations: stations))
        .contextMenu {
            SportFollowMenu(
                event: event, watchlist: watchlist, memorize: { memorize(event) },
                followClub: followClub, followCompetition: followCompetition)
        }
    }

    /// The card at the end of a full rail — it sets the chip "running".
    private var allCard: some View {
        Button(action: showAll) {
            VStack(spacing: 6) {
                Image(systemName: "rectangle.stack")
                    .font(TypeLevel.section.font)
                Text(appKey: "sport.allRunning")
                    .font(TypeLevel.label.font.weight(.semibold))
                    .multilineTextAlignment(.center)
                Text(verbatim: (rail.cards.count + rail.hidden).formatted())
                    .font(TypeLevel.lowercased.font)
                    .foregroundStyle(ColorRole.textQuiet.color)
                    .monospacedDigit()
            }
            .foregroundStyle(ColorRole.textMatt.color)
            .frame(width: 120)
            .frame(maxHeight: .infinity)
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(ColorRole.line.color, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func competitionWords(_ event: SportEvent) -> String {
        event.competition ?? AppLanguageSetting.text(String.LocalizationValue(event.kind.labelKey))
    }

    /// "since 20:30" — or "on air since 20:15" for a row that carries the start of a broadcast
    /// and not the kickoff (AP96, M4).
    private func sinceWords(_ event: SportEvent) -> String {
        let time = event.start.formatted(date: .omitted, time: .shortened)
        return event.startIsKickoff
            ? AppLanguageSetting.text("sport.since \(time)")
            : AppLanguageSetting.text("sport.onAirSince \(time)")
    }

    private func spoken(_ event: SportEvent, stations: [SportsSchedule.Station]) -> String {
        [
            AppLanguageSetting.text("live.mark"), event.title, competitionWords(event), sinceWords(event),
            SportStationLine.words(event: event, stations: stations),
        ].joined(separator: ", ")
    }
}

/// The pairing in two lines, each with its crest — or the title next to the sport's symbol
/// when there is no pairing (AP96). The teams come from the shared rule (K1).
struct SportPairing: View {

    let event: SportEvent

    var body: some View {
        let teams = SportsSchedule.teams(of: event)
        if teams.count == 2 {
            VStack(alignment: .leading, spacing: 6) {
                line(teams[0], crest: event.homeCrest)
                line(teams[1], crest: event.awayCrest)
            }
        } else {
            HStack(spacing: 8) {
                Image(systemName: event.kind.symbol)
                    .font(TypeLevel.label.font)
                    .foregroundStyle(ColorRole.textQuiet.color)
                    .frame(width: SportCrestPhone.size, height: SportCrestPhone.size)
                    .background(ColorRole.reason.color, in: Circle())
                Text(verbatim: event.title)
                    .font(TypeLevel.footer.font.weight(.semibold))
                    .foregroundStyle(ColorRole.text.color)
                    .lineLimit(2)
            }
        }
    }

    private func line(_ team: String, crest: String?) -> some View {
        HStack(spacing: 8) {
            SportCrestPhone(url: SportCrestStore.shared.address(for: crest), team: team)
            Text(verbatim: team)
                .font(TypeLevel.footer.font.weight(.semibold))
                .foregroundStyle(ColorRole.text.color)
                .lineLimit(1)
        }
    }
}

/// A club crest from ESPN — **stored by the sync, otherwise the web address** — and without
/// one the initials in a circle (AP96). A grey hole where a crest should be reads as an error.
struct SportCrestPhone: View {

    static let size: CGFloat = 24

    let url: URL?
    let team: String

    /// Whether the crest stands — until then, and when it never comes, the initials do
    /// (Gegenprüfung: a crest that did not load left an empty circle).
    @State private var crestShown = false

    var body: some View {
        ZStack {
            if !crestShown {
                Circle().fill(ColorRole.reason.color)
                Text(verbatim: SportsSchedule.initials(team))
                    .font(TypeLevel.lowercased.font.weight(.bold))
                    .foregroundStyle(ColorRole.textMatt.color)
            }
            if let url {
                // Crests are cut-outs with transparency — not filling, or they crop themselves.
                RemoteImage(
                    source: url, longestEdge: Self.size, withColor: false, isFilling: false,
                    onLoaded: { crestShown = true })
            }
        }
        .frame(width: Self.size, height: Self.size)
        .accessibilityHidden(true)
        .onChange(of: url) { _, _ in crestShown = false }
    }
}

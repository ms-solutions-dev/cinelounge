import Core
import DesignSystemPhone
import Flows
import Sport
import SwiftUI

/// A row of "Up next" — **the TV's row on 393 points** (AP96, variant B).
///
/// Time column with the day above it ("Tomorrow") and below it either LIVE, the countdown
/// ("in 2 h 5 min") or "on air" for a time that is the start of a broadcast and not the kickoff
/// (M3, M4). Next to it the competition, the pairing with seal and follow mark, and the first
/// station with "+2 more channels" — stations, not feeds (S5). A row whose stations are all
/// guessed says "channel assumed"; a row without any says why nothing plays (S4).
///
/// **Without remaining time — and that is not an omission but a finding.** The end of a
/// match is an expectation (``Core/SportFixture/expectedEnd``), not a broadcast slot; "14 min
/// left" would be an invented number.
///
/// **The star is a target of its own.** Two actions in one row need two areas; a star that
/// were part of the play button would open a match when you miss, instead of marking it.
///
/// **A long press follows club and competition** (decision 27, B5) — the same menu as on the
/// TV and the same watchlist behind it. The teams come from the shared rule (K1).
struct SportRow: View {

    let event: SportEvent
    let stations: [SportsSchedule.Station]
    let watchlist: SportReminderList
    let now: Date
    let matches: () -> Void
    let memorize: () -> Void
    let followClub: (String) -> Void
    let followCompetition: (String) -> Void

    /// What the star shows — **only the marking of this match**, since only that is what it
    /// toggles (check Live, finding 2, 2026-09-27).
    var bookmarked: Bool { watchlist.isBookmarked(event) }

    /// Whether the row is remembered via a followed club or competition — a separate,
    /// **non-pressable** symbol next to the pairing; unfollowing goes through the long press.
    var isFollowed: Bool { watchlist.follows(event) }

    private var isRunning: Bool { event.isRunning(at: now) }

    var body: some View {
        HStack(spacing: MetricsBoard.phone.gutter) {
            Button(action: matches) {
                HStack(alignment: .top, spacing: MetricsBoard.phone.gutter) {
                    timeColumn
                    midpoint
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(spokenText)
            .contextMenu {
                SportFollowMenu(
                    event: event, watchlist: watchlist, memorize: memorize,
                    followClub: followClub, followCompetition: followCompetition)
            }

            star
        }
        .padding(.horizontal, MetricsBoard.phone.margin)
        .padding(.vertical, 12)
        .frame(minHeight: Metrics.channelRow)
        // **A row without a station looks different** (AP96, S4) — dimmed, with its reason in
        // words instead of a channel name.
        .opacity(stations.isEmpty ? 0.6 : 1)
    }

    /// The day, the time and the state — **left-aligned at a fixed width**, so that the
    /// pairings stand on one edge.
    private var timeColumn: some View {
        VStack(alignment: .leading, spacing: 3) {
            // The sport's symbol on top, as on the TV (Gegenprüfung SOLL-11).
            Image(systemName: event.kind.symbol)
                .font(TypeLevel.label.font)
                .foregroundStyle(ColorRole.textQuiet.color)
                .accessibilityHidden(true)
            if let day = SportsSchedule.dayWord(start: event.start, now: now, calendar: .current) {
                Text(verbatim: day)
                    .font(TypeLevel.lowercased.font)
                    .foregroundStyle(ColorRole.textQuiet.color)
                    .lineLimit(1)
            }
            Text(verbatim: event.start.formatted(date: .omitted, time: .shortened))
                .font(TypeLevel.footer.font.weight(.semibold))
                .foregroundStyle(ColorRole.text.color)
                .monospacedDigit()
            if !event.startIsKickoff {
                Text(appKey: "sport.onAir")
                    .font(TypeLevel.lowercased.font)
                    .foregroundStyle(ColorRole.textQuiet.color)
                    .lineLimit(1)
            }
            if isRunning {
                LiveBadge()
            } else {
                Text(verbatim: SportsSchedule.countdownWords(until: event.start, now: now))
                    .font(TypeLevel.lowercased.font)
                    .foregroundStyle(ColorRole.textQuiet.color)
                    .lineLimit(2)
            }
        }
        .frame(width: 64, alignment: .leading)
    }

    private var midpoint: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: competitionWords.uppercased())
                .font(TypeLevel.lowercased.font)
                .foregroundStyle(ColorRole.textQuiet.color)
                .lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: event.title)
                    .font(TypeLevel.footer.font.weight(.semibold))
                    .foregroundStyle(ColorRole.text.color)
                    .lineLimit(2)
                if event.isVerified {
                    Image(systemName: Glyph.seal.name)
                        .font(TypeLevel.label.font)
                        .foregroundStyle(ColorRole.textQuiet.color)
                        .accessibilityHidden(true)
                }
                if isFollowed {
                    Image(systemName: Glyph.bookmark.pair.zu(active: true))
                        .font(TypeLevel.label.font)
                        .foregroundStyle(ColorRole.progress.color)
                        .accessibilityHidden(true)
                }
            }
            SportStationLine(event: event, stations: stations)
        }
    }

    private var competitionWords: String {
        event.competition ?? AppLanguageSetting.text(String.LocalizationValue(event.kind.labelKey))
    }

    private var star: some View {
        Button(action: memorize) {
            Image(systemName: Glyph.bookmark.pair.zu(active: bookmarked))
                .font(TypeLevel.footer.font)
                .foregroundStyle(bookmarked ? ColorRole.progress.color : ColorRole.textQuiet.color)
        }
        .frame(width: Metrics.target, height: Metrics.target)
        .accessibilityLabel(Text(appKey: bookmarked ? "sport.unmark" : "sport.mark"))
    }

    private var spokenText: String {
        var split = [event.start.formatted(date: .omitted, time: .shortened)]
        if let day = SportsSchedule.dayWord(start: event.start, now: now, calendar: .current) {
            split.insert(day, at: 0)
        }
        if isRunning {
            split.append(AppLanguageSetting.text("live.mark"))
        } else {
            split.append(SportsSchedule.countdownWords(until: event.start, now: now))
        }
        split.append(event.title)
        split.append(competitionWords)
        split.append(SportStationLine.words(event: event, stations: stations))
        if event.isVerified { split.append(AppLanguageSetting.text("a11y.state.verified")) }
        if isFollowed { split.append(AppLanguageSetting.text("a11y.state.remembered")) }
        return split.joined(separator: ", ")
    }
}

/// The station line of a row or card — the first station, "+2 more channels", "channel
/// assumed", or the reason why nothing plays (AP96, S4, S5, M1).
///
/// **One line for rail and list**, so that both say the same thing in the same words.
struct SportStationLine: View {

    let event: SportEvent
    let stations: [SportsSchedule.Station]

    /// **The first station as the TV's capsule** (Gegenprüfung SOLL-11) — a guessed one with a
    /// dashed rim —, the rest in words beside it.
    var body: some View {
        if let first = stations.first {
            HStack(spacing: 6) {
                capsule(first)
                if let rest = Self.rest(event: event, stations: stations) {
                    Text(verbatim: rest)
                        .foregroundStyle(ColorRole.textQuiet.color)
                }
            }
            .font(TypeLevel.label.font)
            .lineLimit(1)
        } else {
            Text(appKey: "sport.noChannel")
                .font(TypeLevel.label.font)
                .foregroundStyle(ColorRole.progress.color)
                .lineLimit(1)
        }
    }

    private func capsule(_ station: SportsSchedule.Station) -> some View {
        let assumed = station.assignment.isAssumed
        return Text(verbatim: station.bundle.name)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(assumed ? Color.clear : ColorRole.surfaceHigh.color, in: Capsule())
            .overlay(
                Capsule().strokeBorder(
                    assumed ? ColorRole.line.color : .clear, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            )
            .foregroundStyle(assumed ? ColorRole.textQuiet.color : ColorRole.textMatt.color)
    }

    /// "+2 more channels · channel assumed" — what follows the capsule, or `nil`.
    static func rest(event: SportEvent, stations: [SportsSchedule.Station]) -> String? {
        var split: [String] = []
        if stations.count > 1 {
            split.append(AppLanguageSetting.text("sport.moreChannels \(stations.count - 1)"))
        }
        if event.channelsAreAssumed { split.append(AppLanguageSetting.text("sport.channelsAssumed")) }
        return split.isEmpty ? nil : split.joined(separator: " · ")
    }

    /// "Rasensport 1 · +2 more channels · channel assumed"
    ///
    /// Assembled and not translated as a sentence: every part can be missing.
    static func words(event: SportEvent, stations: [SportsSchedule.Station]) -> String {
        guard let first = stations.first else { return AppLanguageSetting.text("sport.noChannel") }
        var split = [first.bundle.name]
        if stations.count > 1 {
            split.append(AppLanguageSetting.text("sport.moreChannels \(stations.count - 1)"))
        }
        if event.channelsAreAssumed { split.append(AppLanguageSetting.text("sport.channelsAssumed")) }
        return split.joined(separator: " · ")
    }
}

/// The match, then the two teams, then the competition — **the TV's order** and the TV's
/// rule for the teams (``Flows/SportsSchedule/teams(of:)``, K1).
struct SportFollowMenu: View {

    let event: SportEvent
    let watchlist: SportReminderList
    let memorize: () -> Void
    let followClub: (String) -> Void
    let followCompetition: (String) -> Void

    var body: some View {
        Button(action: memorize) {
            Label {
                Text(appKey: watchlist.isBookmarked(event) ? "sport.unmark" : "sport.mark")
            } icon: {
                Image(systemName: Glyph.bookmark.pair.zu(active: watchlist.isBookmarked(event)))
            }
        }
        ForEach(SportsSchedule.teams(of: event), id: \.self) { team in
            followButton(team, isOn: watchlist.hasTeam(team)) { followClub(team) }
        }
        if let competition = event.competition {
            followButton(competition, isOn: watchlist.hasCompetition(competition)) {
                followCompetition(competition)
            }
        }
    }

    private func followButton(_ name: String, isOn: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label {
                Text(verbatim: name)
            } icon: {
                Image(systemName: Glyph.bookmark.pair.zu(active: isOn))
            }
        }
        .accessibilityValue(isOn ? Text(appKey: "a11y.state.remembered") : Text(verbatim: ""))
    }
}

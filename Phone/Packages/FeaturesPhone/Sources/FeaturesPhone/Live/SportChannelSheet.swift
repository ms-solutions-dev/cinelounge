import Core
import DesignSystemPhone
import Flows
import PlaylistKit
import Sport
import SwiftUI

/// **The stations of a match, from the bottom** (AP96, S5, M1) — the TV's channel picker on
/// the phone.
///
/// Until AP96 a tap played the first channel of the row, whichever feed that was, and there
/// was no choice at all. Now every station stands with **where its assignment comes from**
/// ("per broadcast plan · DE", "assumed") and **what the guide says it shows** at kickoff — a
/// guessed channel showing a talk show is visible before the tap. A match that belongs to a
/// conference says so in a line of its own.
struct SportChannelSheet: View {

    let event: SportEvent
    let stations: [SportsSchedule.Station]
    let programmes: [String: Programme]
    let conference: SportConference.Group?
    let play: (Channel) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: event.title)
                    .font(TypeLevel.section.font.weight(.semibold))
                    .foregroundStyle(ColorRole.text.color)
                    .lineLimit(3)
                Text(app: "sport.channelCount \(stations.count)")
                    .font(TypeLevel.label.font)
                    .foregroundStyle(ColorRole.textQuiet.color)
                    .padding(.top, 4)
                if let conference {
                    Text(app: "sport.conference \(conference.matches.count)")
                        .font(TypeLevel.label.font)
                        .foregroundStyle(ColorRole.textMatt.color)
                        .padding(.top, 2)
                }

                VStack(spacing: 0) {
                    ForEach(stations) { station in
                        row(station)
                        if station.id != stations.last?.id {
                            Divider().overlay(ColorRole.lineQuiet.color)
                        }
                    }
                }
                .padding(.top, MetricsBoard.phone.gutter)
            }
            .padding(.horizontal, MetricsBoard.phone.margin)
            .padding(.vertical, MetricsBoard.phone.gutter)
        }
    }

    private func row(_ station: SportsSchedule.Station) -> some View {
        Button {
            play(station.bundle.best)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: MetricsBoard.phone.gutter) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: station.bundle.name)
                        .font(TypeLevel.footer.font.weight(.semibold))
                        .foregroundStyle(ColorRole.text.color)
                        .lineLimit(1)
                    Text(verbatim: originWords(station))
                        .font(TypeLevel.label.font)
                        .foregroundStyle(
                            station.assignment.isAssumed
                                ? ColorRole.textQuiet.color : ColorRole.textMatt.color
                        )
                        .lineLimit(1)
                    if let programme = programmes[station.id] {
                        Text(app: "sport.showsNow \(programme.title)")
                            .font(TypeLevel.label.font)
                            .foregroundStyle(ColorRole.textQuiet.color)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: Glyph.play.name)
                    .font(TypeLevel.label.font)
                    .foregroundStyle(ColorRole.textMatt.color)
            }
            .frame(minHeight: Metrics.target)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// "per guide · DE"
    private func originWords(_ station: SportsSchedule.Station) -> String {
        [SportsSchedule.assignmentWords(station.assignment), station.country]
            .compactMap { $0 }
            .joined(separator: " · ")
    }
}

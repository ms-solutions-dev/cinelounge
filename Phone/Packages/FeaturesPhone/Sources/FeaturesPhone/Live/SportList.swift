import Core
import DesignSystemPhone
import Flows
import Sport
import SwiftUI

/// The schedule: **the rail "Running now", then the list "Up next"** (AP96, variant B).
///
/// **The headings stay pinned.** Anyone far down in the list would otherwise see a list of
/// times without context; `List` with `Section` brings pinning along by itself.
///
/// **The number stands at the heading.** "Up next 21" answers the question whether it is
/// worth scrolling on, before you scroll.
///
/// **The rail is swiped, not pinned**: it scrolls away with the list, so the list gets the
/// screen once one has looked at what runs. Under the chip "running" there is no rail — the
/// list then carries every running match under the heading "Running now".
struct SportList: View {

    let rail: SportsSchedule.Rail
    let list: [SportEvent]
    let listShowsRunning: Bool
    let stations: (SportEvent) -> [SportsSchedule.Station]
    let watchlist: SportReminderList
    let now: Date
    let matches: (SportEvent) -> Void
    let memorize: (SportEvent) -> Void
    let followClub: (String) -> Void
    let followCompetition: (String) -> Void
    let showAllRunning: () -> Void

    var body: some View {
        List {
            if !rail.cards.isEmpty {
                Section {
                    SportRail(
                        rail: rail, stations: stations, watchlist: watchlist, matches: matches,
                        memorize: memorize, followClub: followClub, followCompetition: followCompetition,
                        showAll: showAllRunning
                    )
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(ColorRole.reason.color)
                    .listRowSeparator(.hidden)
                } header: {
                    header("sport.now", count: rail.cards.count + rail.hidden)
                }
            }
            if rail.cards.isEmpty && list.isEmpty {
                // **A chip with nothing under it says so** — the TV's sentence (Gegenprüfung
                // SOLL-11); until then an empty surface stood here.
                Text(appKey: "sport.emptyWindow")
                    .font(TypeLevel.footer.font)
                    .foregroundStyle(ColorRole.textQuiet.color)
                    .padding(.horizontal, MetricsBoard.phone.margin)
                    .padding(.vertical, MetricsBoard.phone.gutter)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(ColorRole.reason.color)
                    .listRowSeparator(.hidden)
            }
            if !list.isEmpty {
                Section {
                    ForEach(list) { event in
                        SportRow(
                            event: event,
                            stations: stations(event),
                            watchlist: watchlist,
                            now: now,
                            matches: { matches(event) },
                            memorize: { memorize(event) },
                            followClub: followClub,
                            followCompetition: followCompetition
                        )
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(ColorRole.reason.color)
                        .listRowSeparatorTint(ColorRole.lineQuiet.color)
                        .alignmentGuide(.listRowSeparatorLeading) { _ in MetricsBoard.phone.margin }
                    }
                } header: {
                    header(listShowsRunning ? "sport.now" : "sport.next", count: list.count)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(ColorRole.reason.color)
    }

    private func header(_ key: String, count: Int) -> some View {
        HStack {
            Text(appKey: key)
            Spacer()
            Text(verbatim: count.formatted())
                .monospacedDigit()
        }
        .font(TypeLevel.lowercased.font)
        .textCase(.uppercase)
        .foregroundStyle(ColorRole.textQuiet.color)
        .padding(.horizontal, MetricsBoard.phone.margin)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ColorRole.reason.color)
        .listRowInsets(EdgeInsets())
    }
}

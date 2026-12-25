import Core
import DesignSystemPhone
import Flows
import SwiftUI

/// **One chip row: All, Mine, one per sport — each with its number** (AP96, variant B).
///
/// The same row as on the TV, from the same rule
/// (``Flows/SportsSchedule/chips(_:watchlist:now:selected:)``): "Mine" only with something
/// behind it, the sports only when there are at least two, "running" only while the card "All
/// running" set it. **The second row per channel is gone** — 79 channel groups made it a
/// swipe through names nobody looks for, and the station now stands in every row.
struct SportFilter: View {

    let chips: [SportsSchedule.ChipCount]
    let selected: SportsSchedule.Chip
    let select: (SportsSchedule.Chip) -> Void

    var body: some View {
        if chips.count > 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Metrics.targetSpacing) {
                    ForEach(chips, id: \.chip) { entry in
                        Chip(wording: words(entry), on: selected == entry.chip) {
                            select(entry.chip)
                        }
                    }
                }
                .padding(.horizontal, MetricsBoard.phone.margin)
            }
            .padding(.bottom, Metrics.targetSpacing)
        }
    }

    private func words(_ entry: SportsSchedule.ChipCount) -> String {
        "\(AppLanguageSetting.text(String.LocalizationValue(entry.chip.key))) \(entry.count.formatted())"
    }
}

import Core
import DesignSystemPhone
import Flows
import SwiftUI

/// "What have you watched?" — the whole series or single seasons to tick off (AP98).
///
/// The same window as on the TV: it stays open after a tap, so that several seasons go in one
/// visit. The question about the seasons before replaces the rows — two sheets on top of
/// each other cannot be closed with one thumb.
struct WatchedSheet: View {

    let model: DetailModel

    /// The season for which the question about the ones before is open.
    @State private var askingFor: WatchedSeasons.Season?

    var body: some View {
        if let board = model.watchedSeasons {
            if let season = askingFor {
                question(season, before: board.openBefore(season.id))
            } else {
                SheetFrame(
                    title: "detail.watched.title",
                    message: model.watchedMarkFailed
                        ? "detail.watched.failed" : "detail.watched.hint"
                ) {
                    row(
                        AppLanguageSetting.text("detail.watched.whole"), watched: board.watched,
                        total: board.total
                    ) {
                        mark(!board.isFinished, Set(board.seasons.map(\.id)))
                    }
                    ForEach(board.seasons) { season in
                        row(season.label, watched: season.watched, total: season.episodes.count) {
                            press(season, in: board)
                        }
                    }
                }
            }
        }
    }

    private func row(
        _ name: String, watched: Int, total: Int, action: @escaping () -> Void
    ) -> some View {
        ChoiceRow(
            name: name, number: WatchedSeasons.wording(watched: watched, total: total),
            subRow: AppLanguageSetting.text("common.episodeCount \(total)"),
            chosen: watched == total, action: action)
    }

    private func question(
        _ season: WatchedSeasons.Season, before: [WatchedSeasons.Season]
    ) -> some View {
        VStack(alignment: .leading, spacing: MetricsBoard.phone.gutter) {
            Text(appKey: "detail.watched.earlierTitle")
                .font(TypeLevel.section.font)
                .foregroundStyle(ColorRole.text.color)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            Spacer(minLength: MetricsBoard.phone.gutter)

            Button {
                askingFor = nil
                mark(true, Set(before.map(\.id) + [season.id]))
            } label: {
                Text(app: "detail.watched.earlierYes \(before.reduce(0) { $0 + $1.open })")
            }
            .buttonStyle(.loud)

            Button {
                askingFor = nil
                mark(true, [season.id])
            } label: {
                Text(appKey: "detail.watched.earlierNo")
            }
            .buttonStyle(.quiet)
        }
        .padding(.horizontal, MetricsBoard.phone.margin)
        .padding(.top, MetricsBoard.phone.section)
        .padding(.bottom, MetricsBoard.phone.margin)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func press(_ season: WatchedSeasons.Season, in board: WatchedSeasons) {
        if season.isFinished {
            mark(false, [season.id])
        } else if board.openBefore(season.id).isEmpty {
            mark(true, [season.id])
        } else {
            askingFor = season
        }
    }

    private func mark(_ isWatched: Bool, _ seasons: Set<String>) {
        Task { await model.setWatched(isWatched, seasons: seasons) }
    }
}

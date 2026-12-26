import Core
import DesignSystem
import Flows
import SwiftUI

/// "What have you watched?" — the whole series or single seasons to tick off (AP98).
///
/// The checkmark button of a series opened nothing until now: one press marked every episode
/// without asking. The window stays open after a press, so that several seasons go in one visit;
/// Menu closes it.
struct WatchedSheet: View {

    @ObservedObject var model: DetailModel
    let onClose: () -> Void

    @FocusState private var focus: String?
    /// The season for which the question about the ones before is open.
    @State private var askingFor: WatchedSeasons.Season?

    /// How tall all rows are together — a scroller takes the height it is offered, and three
    /// seasons would stand in a window made for ten.
    @State private var rowsHeight: CGFloat = 640

    private static let whole = "watched-whole"
    private static let waiting = "watched-waiting"

    var body: some View {
        ZStack {
            ColorRole.reason.color.opacity(0.82).ignoresSafeArea()

            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: model.item.title)
                    .font(TypeLevel.footer.font)
                    .foregroundStyle(ColorRole.textQuiet.color)
                    .lineLimit(1)
                Text(app: "detail.watched.title")
                    .font(TypeLevel.header.font)
                    .foregroundStyle(ColorRole.text.color)
                Text(app: model.watchedMarkFailed ? "detail.watched.failed" : "detail.watched.hint")
                    .font(TypeLevel.footer.font)
                    .foregroundStyle(ColorRole.textMatt.color)
                    .padding(.bottom, 18)
                rows
            }
            .padding(44)
            .frame(width: 900, alignment: .leading)
            .background(ColorRole.surface.color, in: RoundedRectangle(cornerRadius: 28))
        }
        .onExitCommand(perform: onClose)
        .task {
            focus = Self.waiting
            await model.loadWatchedSeasons()
            focus = model.watchedSeasons?.firstOpen?.id ?? Self.whole
        }
        .confirmationDialog(
            Text(app: "detail.watched.earlierTitle"),
            isPresented: Binding(get: { askingFor != nil }, set: { if !$0 { askingFor = nil } }),
            titleVisibility: .visible, presenting: askingFor
        ) { season in
            let before = model.watchedSeasons?.openBefore(season.id) ?? []
            Button {
                mark(true, Set(before.map(\.id) + [season.id]))
            } label: {
                Text(app: "detail.watched.earlierYes \(before.reduce(0) { $0 + $1.open })")
            }
            Button {
                mark(true, [season.id])
            } label: {
                Text(app: "detail.watched.earlierNo")
            }
            Button(role: .cancel) {
            } label: {
                Text(app: "common.cancel")
            }
        }
    }

    @ViewBuilder
    private var rows: some View {
        if let board = model.watchedSeasons {
            ScrollView {
                VStack(spacing: 12) {
                    row(
                        id: Self.whole, name: AppLanguageSetting.text("detail.watched.whole"),
                        watched: board.watched, total: board.total
                    ) {
                        mark(!board.isFinished, Set(board.seasons.map(\.id)))
                    }
                    ForEach(board.seasons) { season in
                        row(
                            id: season.id, name: season.label, watched: season.watched,
                            total: season.episodes.count
                        ) {
                            press(season, in: board)
                        }
                    }
                }
                // Room for the raised row, otherwise the scroller cuts its edge.
                .padding(14)
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.height
                } action: {
                    rowsHeight = $0
                }
            }
            .frame(height: min(rowsHeight, 640))
            .padding(-14)
        } else {
            // **It takes the focus**, otherwise the Menu button would find no one to answer it.
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: 200)
                .focusable()
                .focused($focus, equals: Self.waiting)
        }
    }

    private func row(
        id: String, name: String, watched: Int, total: Int, action: @escaping () -> Void
    ) -> some View {
        let lit = focus == id
        let isFinished = watched == total
        return Button(action: action) {
            HStack(spacing: 18) {
                Image(systemName: isFinished ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(lit ? ColorRole.reason.color : ColorRole.textMatt.color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: name)
                        .font(TypeLevel.text.font)
                        .lineLimit(1)
                    Text(app: "common.episodeCount \(total)")
                        .font(TypeLevel.footer.font)
                        .opacity(0.7)
                }
                Spacer(minLength: 20)
                Text(verbatim: WatchedSeasons.wording(watched: watched, total: total))
                    .font(TypeLevel.footer.font)
                    .opacity(0.8)
            }
            .foregroundStyle(lit ? ColorRole.reason.color : ColorRole.text.color)
            .padding(.horizontal, 26)
            .padding(.vertical, 14)
            .background(
                lit ? ColorRole.text.color : ColorRole.reason.color,
                in: RoundedRectangle(cornerRadius: 14))
        }
        .bareFocusableButton()
        .focused($focus, equals: id)
        .info(
            Text(
                verbatim: name + ", "
                    + WatchedSeasons.wording(watched: watched, total: total)),
            .chosen(isFinished))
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

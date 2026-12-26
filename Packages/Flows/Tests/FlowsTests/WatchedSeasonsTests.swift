import Testing

@testable import Flows

/// The rows of "What have you watched?" (AP98).
@Suite("Watched seasons")
struct WatchedSeasonsTests {

    private func season(_ id: String, _ seen: [Bool], isExtra: Bool = false) -> WatchedSeasons.Season {
        .init(
            id: id, label: id, isExtra: isExtra,
            episodes: seen.enumerated().map { .init(id: "\(id)-\($0.offset)", seen: $0.element) })
    }

    private var board: WatchedSeasons {
        WatchedSeasons(seasons: [
            season("extra", [false], isExtra: true), season("1", [true, true]),
            season("2", [true, false, false]), season("3", [false]), season("leer", []),
        ])
    }

    @Test("Counts per season and in total, empty seasons are left out")
    func counts() {
        #expect(board.seasons.map(\.id) == ["extra", "1", "2", "3"])
        #expect(board.total == 7)
        #expect(board.watched == 3)
        #expect(board.season("1")?.isFinished == true)
        #expect(board.firstOpen?.id == "2")
        #expect(!board.isFinished)
    }

    @Test("The question means open seasons before it, never the specials")
    func before() {
        #expect(board.openBefore("3").map(\.id) == ["2"])
        #expect(board.openBefore("2").isEmpty)
        #expect(board.openBefore("extra").isEmpty)
    }

    @Test("Marking touches only the named seasons and can be taken back")
    func marking() {
        let marked = board.marking(["2", "3"], seen: true)
        #expect(marked.firstOpen == nil)
        #expect(marked.season("extra")?.open == 1)
        #expect(!marked.isFinished)
        #expect(marked.marking(["1"], seen: false).season("1")?.watched == 0)
    }
}

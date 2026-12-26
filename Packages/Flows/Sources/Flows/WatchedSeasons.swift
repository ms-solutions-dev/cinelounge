import Core
import Foundation

/// What of a series is watched, season by season — the content of "What have you watched?" (AP98).
///
/// **One calculation for both devices:** the rows, what counts as finished and which earlier
/// seasons the follow-up question means. The views only draw it.
public nonisolated struct WatchedSeasons: Sendable, Equatable {

    public nonisolated struct Episode: Sendable, Equatable {
        public let id: String
        public var seen: Bool

        public init(id: String, seen: Bool) {
            self.id = id
            self.seen = seen
        }
    }

    public nonisolated struct Season: Sendable, Equatable, Identifiable {
        public let id: String
        public let label: String
        /// The specials (season 0). They never belong to "everything before".
        public let isExtra: Bool
        public var episodes: [Episode]

        public init(id: String, label: String, isExtra: Bool = false, episodes: [Episode]) {
            self.id = id
            self.label = label
            self.isExtra = isExtra
            self.episodes = episodes
        }

        public var watched: Int { episodes.filter(\.seen).count }
        public var open: Int { episodes.count - watched }
        public var isFinished: Bool { !episodes.isEmpty && open == 0 }
    }

    public private(set) var seasons: [Season]

    public init(seasons: [Season]) {
        self.seasons = seasons.filter { !$0.episodes.isEmpty }
    }

    public var total: Int { seasons.reduce(0) { $0 + $1.episodes.count } }
    public var watched: Int { seasons.reduce(0) { $0 + $1.watched } }
    public var isFinished: Bool { !seasons.isEmpty && seasons.allSatisfy(\.isFinished) }

    public func season(_ id: String) -> Season? { seasons.first { $0.id == id } }

    /// The seasons before this one that still have open episodes — the reason for the question.
    public func openBefore(_ id: String) -> [Season] {
        guard let index = seasons.firstIndex(where: { $0.id == id }), !seasons[index].isExtra
        else { return [] }
        return seasons[..<index].filter { !$0.isExtra && $0.open > 0 }
    }

    /// The first season in which something is still open.
    public var firstOpen: Season? { seasons.first { !$0.isExtra && $0.open > 0 } }

    /// The same board with the mark set or cleared on the named seasons.
    public func marking(_ ids: Set<String>, seen: Bool) -> WatchedSeasons {
        var new = self
        for index in new.seasons.indices where ids.contains(new.seasons[index].id) {
            for episode in new.seasons[index].episodes.indices {
                new.seasons[index].episodes[episode].seen = seen
            }
        }
        return new
    }

    /// The number on the right of a row, as finished wording.
    public static func wording(watched: Int, total: Int) -> String {
        if total > 0, watched == total { return AppLanguageSetting.text("detail.watched.all") }
        if watched == 0 { return AppLanguageSetting.text("detail.watched.none") }
        return AppLanguageSetting.text("detail.watched.some \(watched)")
    }
}

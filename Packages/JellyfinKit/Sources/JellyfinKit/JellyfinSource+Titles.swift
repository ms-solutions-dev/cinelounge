import Core
import Foundation
import JellyfinAPI

/// Single titles and what belongs to them.
extension JellyfinSource {

    // MARK: - Clientseitige Ordnung

    /// Searches across **all** libraries instead of one.
    ///
    /// Without a library given, the server returns everything that matches the term —
    /// that is exactly what is wanted here: whoever types "Blibiagraik" wants to find the
    /// hit without knowing beforehand whether it lies under series or movies.
    ///
    /// Deliberately **without episodes and seasons**: a search for a series would
    /// otherwise yield three hundred hits that all mean the same thing. Whoever is
    /// looking for a specific episode finds it through the series.
    ///
    /// Home videos are included, but at the end — they rarely have maintained titles
    /// and would push real hits down.
    public func search(term: String, limit: Int = 60) async throws -> [MediaItem] {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return [] }

        let query: [String: String] = [
            "SearchTerm": trimmed,
            "Recursive": "true",
            "Fields": Self.listFields,
            "IncludeItemTypes": "Series,Movie,Video",
            // The server ranks hits by relevance as soon as a search term
            // is present. A custom sort would discard that and put the
            // best hit somewhere in the middle.
            "Limit": String(limit),
        ]

        // Without a snapshot: search results are meant to be transient.
        return try await cachedItems(key: "search:\(trimmed):\(limit)", persisted: false) {
            let response: BaseItemDtoQueryResult = try await self.get(
                "Users/\(self.credentials.userID)/Items", query: query
            )
            let items = await self.mapped(
                (response.items ?? []).filter { !Self.isPlainFolder($0) })

            // Home videos to the back. `sorted` would be wrong — it is not
            // stable and would scramble the server's relevance order.
            return items.filter { $0.kind != .homeVideo }
                + items.filter { $0.kind == .homeVideo }
        }
    }

    public func item(id: String) async throws -> MediaItem {
        // Single titles are not kept: they contain the progress,
        // and an outdated state would be more annoying here than a short wait.
        let dto: BaseItemDto = try await get(
            "Users/\(credentials.userID)/Items/\(id)",
            query: ["Fields": Self.detailFields]
        )
        guard let item = await mapped([dto]).first else {
            throw SourceFailure.notFound
        }
        return item
    }

    public func children(of itemID: String) async throws -> [MediaItem] {
        try await cachedItems(key: "children:\(itemID)") {
            let response: BaseItemDtoQueryResult = try await self.get(
                "Users/\(self.credentials.userID)/Items",
                query: ["ParentId": itemID, "Fields": Self.listFields]
            )
            return await self.mapped(response.items ?? [])
        }
    }

    /// In progress — kept briefly, see ``resumableLifetime``.
    ///
    /// With a snapshot: on a cold start "Continue Watching" should be there immediately,
    /// not only after the slowest request of the day. After every playback
    /// the entry is discarded together with its snapshot — see
    /// ``invalidateCache(containing:)``.
    public func resumable(limit: Int) async throws -> [MediaItem] {
        try await cachedItems(key: "resumable:\(limit)", lifetime: Self.resumableLifetime) {
            let user = self.credentials.userID
            // **Three requests side by side**, not one after the other: this row is the
            // first thing the start screen waits for.
            async let resumeAnswer: BaseItemDtoQueryResult = self.get(
                "Users/\(user)/Items/Resume",
                query: ["Limit": String(limit), "Fields": Self.listFields]
            )
            async let nextUpAnswer = self.nextUpAnswer(limit: limit)
            async let playedAnswer = self.recentlyPlayedEpisodes()

            let started = await self.mapped(try await resumeAnswer.items ?? [])
                // **`/Items/Resume` is already filtered by Jellyfin's thresholds** (2026-09-28):
                // a stricter rule of our own stood here, and a movie at 1.1 % dropped out
                // while the Top Shelf showed it. Only what has been watched stays out.
                .filter { $0.progress?.isWatched != true }
            // **The next episode is an addition, never a condition** (AP95): if either
            // request fails, the row is what it was before — the started titles.
            guard let nextUpDtos = await nextUpAnswer, !nextUpDtos.isEmpty else { return started }
            let due = await self.mapped(nextUpDtos)
            let lastPlayed = Self.lastPlayedBySeries(await playedAnswer ?? [])
            return Self.continuing(started: started, due: due, lastPlayed: lastPlayed, limit: limit)
        }
    }

    /// How long a series stays in "Continue Watching" after it was last watched (AP95).
    ///
    /// The owner's choice, 2026-12-06: "30 Tage". The server applies it itself
    /// (`NextUpDateCutoff`): a series last watched earlier does not come back, also not
    /// with a new episode — but one that appears **within** the 30 days does.
    static let nextUpWindow: TimeInterval = 30 * 24 * 60 * 60

    /// `Shows/NextUp`: per series the next unwatched episode after the last watched one.
    ///
    /// `EnableResumable=false` — started episodes come from `Items/Resume` with their
    /// position; `EnableRewatching=false` — a series watched to the end is not offered
    /// again from the start. New episodes the server counts in by itself.
    func nextUpAnswer(limit: Int) async -> [BaseItemDto]? {
        let cutoff = Date.now.addingTimeInterval(-Self.nextUpWindow)
        let answer: BaseItemDtoQueryResult? = try? await get(
            "Shows/NextUp",
            query: [
                "UserId": credentials.userID,
                "Limit": String(limit),
                "NextUpDateCutoff": cutoff.ISO8601Format(),
                "EnableResumable": "false",
                "EnableRewatching": "false",
                "Fields": Self.listFields,
            ]
        )
        return answer?.items
    }

    /// The most recently finished episodes — for **when** each series was last watched.
    ///
    /// `NextUp` returns the due episode, which has never played; its own date says nothing.
    /// Without this the row would sort a series just finished behind every old start.
    func recentlyPlayedEpisodes() async -> [BaseItemDto]? {
        let answer: BaseItemDtoQueryResult? = try? await get(
            "Users/\(credentials.userID)/Items",
            query: [
                "Recursive": "true",
                "IncludeItemTypes": "Episode",
                "Filters": "IsPlayed",
                "SortBy": "DatePlayed",
                "SortOrder": "Descending",
                "Limit": "200",
                "Fields": "SeriesId",
            ]
        )
        return answer?.items
    }

    /// The newest `LastPlayedDate` per series.
    static func lastPlayedBySeries(_ episodes: [BaseItemDto]) -> [String: Date] {
        var newest: [String: Date] = [:]
        for episode in episodes {
            guard let series = episode.seriesID, let played = episode.userData?.lastPlayedDate else {
                continue
            }
            if let known = newest[series], known >= played { continue }
            newest[series] = played
        }
        return newest
    }

    /// Started titles and due next episodes as **one** row (AP95).
    ///
    /// - A series stands once: if one of its episodes is started, that one wins — it carries
    ///   the position, and the due episode is usually the very same one.
    /// - A due episode takes the date the series was last watched, so the row (which sorts
    ///   across all sources by ``MediaItem/lastWatched``) puts it where it belongs.
    /// - Newest first, at most `limit`.
    static func continuing(
        started: [MediaItem], due: [MediaItem], lastPlayed: [String: Date], limit: Int
    ) -> [MediaItem] {
        let startedIDs = Set(started.map(\.id))
        let startedSeries = Set(started.compactMap(\.seriesID))
        var row = started
        for var episode in due {
            guard !startedIDs.contains(episode.id) else { continue }
            if let series = episode.seriesID {
                guard !startedSeries.contains(series) else { continue }
                episode.lastWatched = lastPlayed[series] ?? episode.lastWatched
            }
            episode.isNextUp = true
            episode.progress = nil
            row.append(episode)
        }
        // Stable for equal dates: what Jellyfin listed first stays first.
        let ordered = row.enumerated().sorted { a, b in
            switch (a.element.lastWatched, b.element.lastWatched) {
            case (let x?, let y?) where x != y: x > y
            case (_?, nil): true
            case (nil, _?): false
            default: a.offset < b.offset
            }
        }
        return Array(ordered.prefix(limit).map(\.element))
    }

    // MARK: - Serienfreigaben

    /// Server responses become titles — **and episodes and seasons receive the rating
    /// of their series** (track K, 2026-09-25).
    ///
    /// **Every fetch that returns titles goes through here**, and that is the whole point:
    /// Jellyfin keeps no rating on episodes, and any path that did not add one
    /// would be a door through which a child sees the episodes of an FSK-16 series. That is why
    /// the addition sits not in the views but here, **before** cache
    /// and snapshot — what lies there is already completed.
    ///
    /// **Collected and kept:** all series of a list in one fetch, and a
    /// series looked up once costs nothing more in this session. A list without
    /// episodes and seasons costs none at all. If the fetch fails, the episode stays open
    /// and is locked in child mode — the reasoning is at
    /// `ParentalControls.ProtectionRule.shows(_:)`.
    func mapped(_ dtos: [BaseItemDto]) async -> [MediaItem] {
        await seriesApprovals.complete(dtos.compactMap(ItemMapping.mediaItem(from:))) { allSeries in
            try await self.seriesApprovals(forItem: allSeries)
        }
    }

    /// The collected fetch: `/Users/{id}/Items?Ids=a,b,c` with `OfficialRating`.
    ///
    /// Verified against the real server (2026-09-25): the response carries each series'
    /// rating; an unknown ID is simply missing from the response, without an error —
    /// it thus stays "not determined".
    ///
    /// **Public since AP58 R1** (finding K6): the catch-up of the downloads on the phone
    /// until then asked for each series individually, because this path was private.
    public func seriesApprovals(forItem allSeries: [String]) async throws -> [SeriesClearance] {
        let response: BaseItemDtoQueryResult = try await get(
            "Users/\(credentials.userID)/Items", query: Self.seriesRatingsQuery(allSeries))
        return (response.items ?? []).compactMap { dto in
            dto.id.map { SeriesClearance(series: $0, approval: dto.officialRating) }
        }
    }

    /// The query of the collected fetch — its own computation so that the checks can
    /// grasp it without a server.
    static func seriesRatingsQuery(_ allSeries: [String]) -> [String: String] {
        ["Ids": allSeries.joined(separator: ","), "Fields": "OfficialRating"]
    }

    // MARK: - Abschnitte und Wiedergabe

    public func segments(for itemID: String) async throws -> [MediaSegment] {
        do {
            let response: MediaSegmentDtoQueryResult = try await get("MediaSegments/\(itemID)")
            return (response.items ?? []).compactMap(ItemMapping.segment(from:))
        } catch {
            // Without the plugin on the server there are no sections —
            // that is no error, just a missing convenience.
            Diagnostics.network.info("No chapters for \(itemID, privacy: .public)")
            return []
        }
    }

    /// A related title for the offer after the end of a movie.
    ///
    /// **Collection before similar.** If the title is part of a series, the
    /// next part is the right answer — after Jeipik-Bousjinflut (2002) Jeipik-Bousjinflut 2
    /// belongs in the offer, not whatever seems similar to the server. The
    /// rule itself is tested in ``FollowUpRule``; only when it finds
    /// nothing does the `Similar` endpoint guess via ``similarItems(to:limit:)``.
    public func similarItem(to itemID: String) async throws -> MediaItem? {
        if let sequel = try? await collectionFollowUp(after: itemID) {
            return sequel
        }
        return try await similarItems(to: itemID, limit: 3).first
    }

    /// The next part of the series, if the title is part of a collection.
    ///
    /// The reverse question "which collection contains X?" is unknown to the server
    /// — it runs forward over the (cached) collection lists. All
    /// collections are checked, not just the first with a hit: a title
    /// can be in several series, and "last part of one" does not
    /// mean the other has nothing left.
    func collectionFollowUp(after itemID: String) async throws -> MediaItem? {
        for box in try await collections() {
            let parts = try await collectionItems(in: box.id)
            if let next = FollowUpRule.nextPart(after: itemID, in: parts) {
                return next
            }
        }
        return nil
    }

    /// Related titles via the server's `Similar` endpoint.
    ///
    /// The server makes the choice: it knows collections, genres and keywords —
    /// everything that would have to be rebuilt here. The response is kept only
    /// in memory: it hangs on the title, not on the catalog, and a snapshot
    /// on disk would hold on to recommendations that nobody asks for any more.
    public func similarItems(to itemID: String, limit: Int) async throws -> [MediaItem] {
        try await cachedItems(key: "similar:\(itemID):\(limit)", persisted: false) {
            let response: BaseItemDtoQueryResult = try await self.get(
                "Items/\(itemID)/Similar",
                query: [
                    "Limit": String(limit),
                    "UserId": self.credentials.userID,
                    "Fields": Self.listFields,
                ]
            )
            return await self.mapped(response.items ?? [])
                .filter { $0.id != itemID }
        }
    }

    /// All episodes of a series, across all seasons, in broadcast order.
    ///
    /// **One** fetch via `Shows/{id}/Episodes` instead of one per season: the
    /// card "More episodes" in the player needs the list in one piece, and
    /// for series with season structure ``children(of:)`` returns only seasons.
    /// Sorting happens here and is not taken on faith from the server — the order carries
    /// the season change, and a silently different one would be a
    /// jump into the middle of the series in the panel.
    public func episodes(of seriesID: String) async throws -> [MediaItem] {
        try await cachedItems(key: "episodes:\(seriesID)") {
            let response: BaseItemDtoQueryResult = try await self.get(
                "Shows/\(seriesID)/Episodes",
                query: [
                    "UserId": self.credentials.userID,
                    "Fields": Self.listFields,
                ]
            )
            return Self.inBroadcastOrder(await self.mapped(response.items ?? []))
        }
    }

    /// Orders episodes by season and number — the broadcast order.
    ///
    /// Episodes without a number go at the end: they are usually extras, and in the
    /// middle of the count they would be an offer nobody expects. On a tie
    /// the ID decides, so that the order stays stable across two fetches.
    static func inBroadcastOrder(_ episodes: [MediaItem]) -> [MediaItem] {
        episodes.sorted { left, right in
            let l = (left.seasonNumber ?? Int.max, left.episodeNumber ?? Int.max, left.id)
            let r = (right.seasonNumber ?? Int.max, right.episodeNumber ?? Int.max, right.id)
            return l < r
        }
    }

    // MARK: - Sammlungen

    /// The key under which the collection list is stored — snapshot like
    /// every library.
    public static let collectionsKey = "boxsets"

    /// The key for the parts of a collection.
    public nonisolated static func collectionKey(_ boxSetID: String) -> String {
        "boxset:\(boxSetID)"
    }

    /// The server's collections (BoxSets), as an ordinary list in the cache.
    ///
    /// Via the list cache including snapshot: the shelf on Home
    /// should be there immediately on a cold start, and the reconciliation runs through the same
    /// change stream as with every library.
    public func collections() async throws -> [MediaItem] {
        try await cachedItems(key: Self.collectionsKey) {
            let response: BaseItemDtoQueryResult = try await self.get(
                "Users/\(self.credentials.userID)/Items",
                query: [
                    "IncludeItemTypes": "BoxSet",
                    "Recursive": "true",
                    "Fields": Self.listFields,
                ]
            )
            return await self.mapped(response.items ?? [])
        }
    }

    /// The parts of a collection, ordered by release date.
    ///
    /// By date and not alphabetically — "Jeipik-Bousjinflut 2" belongs before
    /// "Jeipik-Bousjinflut 3" and not after "Jeipik-Bousjinflut: Kleibe". The reverse query
    /// "which collection contains title X?" is unknown to the server; whoever needs the
    /// mapping builds it client-side from these lists.
    public func collectionItems(in boxSetID: String) async throws -> [MediaItem] {
        try await cachedItems(key: Self.collectionKey(boxSetID)) {
            let response: BaseItemDtoQueryResult = try await self.get(
                "Users/\(self.credentials.userID)/Items",
                query: [
                    "ParentId": boxSetID,
                    "Fields": Self.listFields,
                ]
            )
            return Self.byPremiereDate(await self.mapped(response.items ?? []))
        }
    }

    /// The titles marked as favorites, flat across all libraries.
    ///
    /// **No cache.** The list changes exactly when the viewer
    /// has just marked something — serving it from a two-minute-old state
    /// would mean withholding their own input from them.
    ///
    /// Folders stay out: the server also lists libraries and seasons as
    /// entries, and those do not belong in a favorites list.
    public func favorites() async throws -> [MediaItem] {
        let response: BaseItemDtoQueryResult = try await get(
            "Users/\(credentials.userID)/Items",
            query: [
                "Filters": "IsFavorite",
                "Recursive": "true",
                "Fields": Self.listFields,
                "SortBy": "SortName",
                "IncludeItemTypes": "Movie,Series,Episode,Video",
            ]
        )
        return await mapped(response.items ?? [])
    }

    // MARK: - Trailer, next episode, scrub preview

    public func trailer(for itemID: String) async throws -> MediaItem? {
        // The response is a **bare array** of titles, not an object with
        // `Items` like almost everything else at the server — parsing with `BaseItemDtoQueryResult`
        // fails. If no trailer is attached, `[]` comes back with status
        // 200; also for an unknown ID, not 404. Both verified
        // against the server.
        //
        // Explicitly only the local trailers. `RemoteTrailers` contains
        // YouTube links, and on tvOS there is neither a YouTube player nor
        // a web view in which they could be opened.
        let dtos: [BaseItemDto]
        do {
            dtos = try await get("Users/\(credentials.userID)/Items/\(itemID)/LocalTrailers")
        } catch {
            // A trailer is an extra. A failure when asking is, for the UI,
            // indistinguishable from "no trailer present",
            // and a propagated error would force every call site into handling
            // for which there is no action.
            Diagnostics.network.info("No trailer for \(itemID, privacy: .public)")
            return nil
        }

        // The trailer is a title of its own with its own container and its own
        // tracks — on the test server MKV with HEVC, where the movie itself is MP4.
        // That is why it is mapped completely, including ``MediaSource``: the
        // engine choice hangs on it, and with that of the movie it would play black.
        // `MediaSources` the server returns here without `Fields`.
        return await mapped(Array(dtos.prefix(1))).first
    }

    /// The episode that follows this one — not the next unwatched.
    ///
    /// Built on `Shows/{seriesID}/Episodes` with `AdjacentTo`. The server returns
    /// **three** titles in broadcast order: the previous episode, the
    /// requested one itself, the next. Verified against the server, as are the edges.
    ///
    /// Why not `Shows/NextUp`: it returns the next **unwatched** episode.
    /// Whoever watches a series for the second time would, in the credits, not be offered
    /// the episode after, but some episode a hundred further on.
    ///
    /// Why not fetch all episodes and count yourself: for a long series
    /// that is several hundred titles for one piece of information that
    /// concerns a single one — and in the credits, where it has to be fast.
    ///
    /// **The server itself crosses the season boundary.** After the last
    /// episode of a season, the first of the next one is in the response
    /// (verified: S1E25 → S2E1). That is also what is wanted: for the viewer
    /// the season boundary is no break, and an offer that stops there
    /// looks like the end of the series.
    public func nextEpisode(after itemID: String) async throws -> MediaItem? {
        // The series ID is not in the request but has to come from the
        // title itself. A movie or home video has none — then there is
        // no next episode either.
        guard let seriesID = try await item(id: itemID).seriesID else { return nil }

        let response: BaseItemDtoQueryResult = try await get(
            "Shows/\(seriesID)/Episodes",
            query: [
                "UserId": credentials.userID,
                "AdjacentTo": itemID,
                "Fields": Self.listFields,
            ]
        )
        guard let following = Self.episodeFollowing(itemID, in: response.items ?? []) else {
            return nil
        }
        return await mapped([following]).first
    }

    /// Finds the episode **after** the requested one in the group of three.
    ///
    /// Deliberately by ID and not by position: for the first episode
    /// of a series only two titles come, and the requested one is then at the front instead of
    /// in the middle. Whoever stubbornly takes the second entry offers, after the last
    /// episode, the one just watched again — it is the second entry there.
    ///
    /// If the server does not return the requested episode at all, the response
    /// cannot be interpreted and there is nothing to offer. That happens: if
    /// `AdjacentTo` points at an episode of a **different** series, the server answers
    /// with the first episode of the requested series instead of an error.
    static func episodeFollowing(_ itemID: String, in episodes: [BaseItemDto]) -> BaseItemDto? {
        guard let position = episodes.firstIndex(where: { $0.id == itemID }) else { return nil }
        let next = episodes.index(after: position)
        guard next < episodes.endIndex else { return nil }
        return episodes[next]
    }

    public func trickplay(for itemID: String) async throws -> Trickplay? {
        // `Trickplay` is not in ``detailFields`` but is requested individually:
        // only the scrub bar needs the data and nobody else,
        // and carrying it in every list response would be one more
        // dictionary for every tile.
        let dto: BaseItemDto
        do {
            dto = try await get(
                "Users/\(credentials.userID)/Items/\(itemID)",
                query: ["Fields": "Trickplay"]
            )
        } catch {
            // The preview images are generated by the server only if it is set
            // up for it. Without them nothing is shown while scrubbing.
            Diagnostics.network.info("No scrub preview for \(itemID, privacy: .public)")
            return nil
        }

        return ItemMapping.trickplay(
            from: dto,
            serverURL: credentials.serverURL,
            accessToken: credentials.accessToken
        )
    }

    // MARK: - Bilder

    /// The address of an image at the desired width.
    ///
    /// The width is passed explicitly so that a tile does not load a
    /// full-screen image — for a row with twenty posters that makes the
    /// difference between smooth and stuttering.
    /// - Parameter tag: The ID of the image, as the server delivers it in `ImageTags`.
    ///
    ///   **Without it the image cache is practically ineffective, and this is measured on the
    ///   server:**
    ///
    ///       without tag  ->  Cache-Control: public
    ///       with    tag  ->  Cache-Control: public, max-age=31536000
    ///
    ///   Without `max-age`, `URLCache` has no freshness information. It then asks for every image
    ///   again on the next launch; the answer is "304, unchanged", but
    ///   the way there is a full request over the network. With fifty tiles
    ///   behind six connections that is fifty round trips before the first tile
    ///   is up — on a line where a small request needs eight seconds to the
    ///   first byte, that is exactly the reported "images appear late".
    ///
    ///   A one-year lifetime is no risk here but the precondition
    ///   for discarding to work correctly at all: if the image changes on the
    ///   server, its tag changes — and with it the address.
    public nonisolated func imageURL(
        itemID: String,
        kind: ImageKind = .primary,
        width: Int,
        tag: String? = nil
    ) -> URL? {
        var components = URLComponents(
            url: credentials.serverURL.appending(path: "Items/\(itemID)/Images/\(kind.rawValue)"),
            resolvingAgainstBaseURL: false
        )
        var query = [
            URLQueryItem(name: "maxWidth", value: String(width)),
            URLQueryItem(name: "quality", value: "85"),
        ]
        if let tag { query.append(URLQueryItem(name: "tag", value: tag)) }
        components?.queryItems = query
        return components?.url
    }

    /// The preview image of a chapter marker.
    ///
    /// A path of its own instead of ``ImageKind``: chapter images hang on the title **and**
    /// the running index — `Items/{id}/Images/Chapter/{index}` — and only with the tag
    /// the server assigned on extraction. Without a tag there is no image,
    /// and an address into nothing would be a 404 in the log for every card.
    public nonisolated func chapterImageURL(
        itemID: String,
        index: Int,
        tag: String?,
        width: Int
    ) -> URL? {
        guard let tag else { return nil }
        var components = URLComponents(
            url: credentials.serverURL.appending(path: "Items/\(itemID)/Images/Chapter/\(index)"),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = [
            URLQueryItem(name: "maxWidth", value: String(width)),
            URLQueryItem(name: "quality", value: "85"),
            URLQueryItem(name: "tag", value: tag),
        ]
        return components?.url
    }

    static let detailFields = listFields + ",MediaSources,People,Taglines"
}

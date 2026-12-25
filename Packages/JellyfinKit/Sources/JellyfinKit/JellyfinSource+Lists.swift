import Core
import Foundation
import JellyfinAPI

/// Libraries, lists and the cache in front of them.
extension JellyfinSource {

    // MARK: - Bibliotheken

    /// The libraries — kept, deduplicated and secured as a snapshot.
    ///
    /// Previously not stored, although three places need them on launch: the
    /// prewarm, Home and the first library switch each asked on their own —
    /// two waits in a row for the same answer.
    public func libraries() async throws -> [Core.Library] {
        if let held = libraryList {
            if !held.fromSnapshot, held.stored.duration(to: .now) < cacheLifetime {
                return held.libraries
            }
            // The old data immediately, the fresh data in the background — as with the lists.
            refreshLibraries()
            return held.libraries
        }
        if let running = inFlightLibraries {
            return try await running.value
        }
        if let stored = snapshots.load([Core.Library].self, key: Self.librariesKey) {
            libraryList = (stored, .now, fromSnapshot: true)
            refreshLibraries()
            return stored
        }

        let task = Task { try await self.fetchLibraries() }
        inFlightLibraries = task
        defer { inFlightLibraries = nil }
        let libraries = try await task.value
        libraryList = (libraries, .now, fromSnapshot: false)
        snapshots.save(libraries, key: Self.librariesKey)
        return libraries
    }

    static let librariesKey = "libraries"

    func fetchLibraries() async throws -> [Core.Library] {
        let response: BaseItemDtoQueryResult = try await get(
            "Users/\(credentials.userID)/Views"
        )
        return (response.items ?? []).compactMap(ItemMapping.library(from:))
    }

    /// Fetches the library list anew without anyone waiting for it.
    func refreshLibraries() {
        guard inFlightLibraries == nil else { return }
        let task = Task { try await self.fetchLibraries() }
        inFlightLibraries = task
        Task {
            // Errors bewusst still: the old data is already on screen,
            // and the next access tries again.
            let libraries = try? await task.value
            inFlightLibraries = nil
            guard let libraries else { return }
            let changed = libraryList?.libraries != libraries
            libraryList = (libraries, .now, fromSnapshot: false)
            snapshots.save(libraries, key: Self.librariesKey)
            if changed { notifyListsChanged() }
        }
    }

    // MARK: - Titel

    /// The titles of a library — **the whole catalog is fetched once**,
    /// ordering happens here.
    ///
    /// Before, the complete request was part of the cache key.
    /// That sounded thorough and was the opposite: every sort pill, every
    /// Home shelf ("Recently added, 20 items") and the prewarm on
    /// launch asked with a different sort order — different key, guaranteed
    /// miss, complete refetch of the same library. With home videos
    /// the prewarm **never** hit the view, because the view asks
    /// descending by date added.
    ///
    /// Now there is **one** entry per library and kind list with the
    /// full catalog, and sort order and cap are a calculation on what
    /// is already there — as category and unwatched filter have long demonstrated.
    /// Only the search stays the server's business: it ranks hits by relevance, and
    /// that cannot be rebuilt from the catalog.
    public func items(in library: Core.Library.ID, filter: Core.ItemFilter) async throws -> [MediaItem] {
        if let term = filter.searchTerm, !term.isEmpty {
            var query: [String: String] = [
                "ParentId": library,
                "Recursive": "true",
                "Fields": Self.listFields,
                "SortBy": Self.sortField(filter.sortBy),
                "SortOrder": filter.ascending ? "Ascending" : "Descending",
                "SearchTerm": term,
            ]
            if !filter.kinds.isEmpty {
                let types = filter.kinds.compactMap(Self.itemType)
                if !types.isEmpty { query["IncludeItemTypes"] = types.joined(separator: ",") }
            }
            if let limit = filter.limit {
                query["Limit"] = String(limit)
            }
            // Search results without a snapshot: they are meant to be transient, and
            // yesterday's state for today's query helps nobody.
            return try await cachedItems(
                key: Self.listCacheKey(library: library, filter: filter),
                persisted: false
            ) { [query] in
                let response: BaseItemDtoQueryResult = try await self.get(
                    "Users/\(self.credentials.userID)/Items", query: query
                )
                return await self.mapped(
                    (response.items ?? []).filter { !Self.isPlainFolder($0) })
            }
        }

        var query: [String: String] = [
            "ParentId": library,
            "Recursive": "true",
            "Fields": Self.listFields,
            // Fixed by sort title: the key no longer depends on the
            // sort order, so the request must not either — otherwise
            // the luck of the first call would decide in which order the catalog lies.
            "SortBy": "SortName",
            "SortOrder": "Ascending",
        ]
        if !filter.kinds.isEmpty {
            let types = filter.kinds.compactMap(Self.itemType)
            if !types.isEmpty { query["IncludeItemTypes"] = types.joined(separator: ",") }
        }

        let stock = try await cachedItems(
            key: Self.listCacheKey(library: library, filter: filter)
        ) { [query] in
            let response: BaseItemDtoQueryResult = try await self.get(
                "Users/\(self.credentials.userID)/Items", query: query
            )
            // Filter out only real directories, not everything the
            // server lists as a folder: **series are folders too**, because
            // they contain seasons. A filter on `isFolder` therefore deleted all
            // series along with them — the row was simply empty.
            return await self.mapped(
                (response.items ?? []).filter { !Self.isPlainFolder($0) })
        }
        return Self.arrange(stock, by: filter)
    }

    /// How many titles a library holds.
    ///
    /// **`Limit: 0` and not `1`.** The server then answers with an empty list and
    /// the total count — the request costs one round trip and no payload. With `1`
    /// a complete entry including image tags would come along, which nobody looks at.
    ///
    /// **No cache.** A number shown in the registry should state the catalog as of
    /// now; the list snapshot beneath it deliberately holds a state from a moment
    /// ago. Both together would yield a number that matches the displayed list and
    /// not the server.
    public func itemCount(
        in library: Core.Library.ID, filter: Core.ItemFilter
    ) async throws
        -> Int?
    {
        var query: [String: String] = [
            "ParentId": library,
            "Recursive": "true",
            "Limit": "0",
        ]
        if !filter.kinds.isEmpty {
            let types = filter.kinds.compactMap(Self.itemType)
            if !types.isEmpty { query["IncludeItemTypes"] = types.joined(separator: ",") }
        }
        return try await cachedCount(key: Self.countCacheKey(library: library, filter: filter)) {
            [query] in
            let response: BaseItemDtoQueryResult = try await self.get(
                "Users/\(self.credentials.userID)/Items", query: query)
            return response.totalRecordCount
        }
    }

    /// The key of a count — **the same rule as ``listCacheKey``:** library
    /// and kinds, nothing else. Sort order and cap change no number.
    public nonisolated static func countCacheKey(
        library: Core.Library.ID, filter: Core.ItemFilter
    ) -> String {
        let kinds = filter.kinds.map(\.rawValue).sorted().joined(separator: ",")
        return "count:\(library):\(kinds)"
    }

    /// A count from memory, snapshot or network — in this order.
    ///
    /// The same mechanics as ``cachedItems(key:lifetime:persisted:load:)``, for a
    /// number instead of a list. A background replacement reports through
    /// ``listChanges()`` — the number sits on screen next to the list, and whoever
    /// reloads the list reads the number along with it.
    func cachedCount(
        key: String,
        persisted: Bool = true,
        load: @escaping @Sendable () async throws -> Int?
    ) async throws -> Int? {
        if let held = counts[key] {
            if !held.fromSnapshot, held.stored.duration(to: .now) < cacheLifetime {
                return held.value
            }
            refreshCount(key: key, persisted: persisted, load: load)
            return held.value
        }
        if let running = inFlightCounts[key] {
            return try await running.value
        }
        if persisted, let stored = snapshots.load(Int.self, key: key) {
            counts[key] = CachedCount(value: stored, stored: .now, fromSnapshot: true)
            refreshCount(key: key, persisted: persisted, load: load)
            return stored
        }

        let task = Task { try await load() }
        inFlightCounts[key] = task
        defer { inFlightCounts[key] = nil }
        let value = try await task.value
        counts[key] = CachedCount(value: value, stored: .now, fromSnapshot: false)
        if persisted, let value { snapshots.save(value, key: key) }
        return value
    }

    /// Fetches a count anew without anyone waiting for it.
    func refreshCount(
        key: String, persisted: Bool, load: @escaping @Sendable () async throws -> Int?
    ) {
        guard inFlightCounts[key] == nil else { return }
        let task = Task { try await load() }
        inFlightCounts[key] = task
        Task {
            // Errors bewusst still: the old data is already on screen,
            // and the next access tries again. **`Result` and not `try?`:**
            // the result is itself optional, and `try?` turned "no number" and
            // "failure" into the same `nil`.
            let result = await task.result
            inFlightCounts[key] = nil
            guard case .success(let value) = result else { return }
            let changed = counts[key]?.value != value
            counts[key] = CachedCount(value: value, stored: .now, fromSnapshot: false)
            if persisted, let value { snapshots.save(value, key: key) }
            if changed { notifyListsChanged() }
        }
    }

    /// The key under which a list response is stored.
    ///
    /// **Deliberately without sort order, direction and cap** — that is the whole
    /// point: every view, every pill and the prewarm hit the same entry.
    /// Only a search term makes its own key, because then no complete library
    /// lies beneath it but a hit list from the server.
    ///
    /// Public so that the checks can hold prewarm and views against each other —
    /// exactly the congruence that was silently missing before.
    public nonisolated static func listCacheKey(
        library: Core.Library.ID,
        filter: Core.ItemFilter
    ) -> String {
        let kinds = filter.kinds.map(\.rawValue).sorted().joined(separator: ",")
        if let term = filter.searchTerm, !term.isEmpty {
            return "search-in:\(library):\(kinds):\(term):\(filter.limit ?? 0)"
        }
        return "items:\(library):\(kinds)"
    }

    /// Discards the cached lists that contain this title.
    ///
    /// **Without this, the detail page shows the earlier state.** The lists are kept for two
    /// minutes so that paging between views does not wait every time —
    /// and they carry the progress. Whoever watches an episode and then goes to the
    /// series page is in exactly this window: there it then said "S1 E1
    /// play" instead of "Continue Watching", although Home already listed the title under
    /// "Continue Watching". Two views, two answers, both from the same
    /// app — from the outside it looks as if the detail page did not have the progress
    /// at all.
    ///
    /// Discarding is targeted: only lists in which the title appears. Throwing
    /// everything away would mean refetching the whole library for one changed title
    /// — and this cache exists precisely against that.
    ///
    /// Two additions, since the lists survive the session:
    ///
    /// - **The snapshot goes along.** If it stayed, the old
    ///   progress would come back from the file on the next launch — the same bug
    ///   as back then on the detail page, just one restart later.
    /// - **"Continue Watching" is always dropped**, even if the title was not in it:
    ///   whoever **starts** a movie was precisely not in the list beforehand —
    ///   that is exactly why it has to be fetched anew.
    func invalidateCache(containing itemID: String) {
        for (key, entry) in cache {
            let affected =
                key.hasPrefix("resumable:")
                // **Also the lists that carry this ID in their key.**
                // Only the content comparison stood here, and it does not work for a
                // series: the season list (`children:`) holds seasons,
                // not the episode that just played — its unwatched counter therefore
                // stayed, and with it the season the page
                // opens on.
                || key == "children:\(itemID)" || key == "episodes:\(itemID)"
                || entry.items.contains { $0.id == itemID }
            guard affected else { continue }
            cache[key] = nil
            snapshots.remove(key: key)
        }
    }

    /// After a playback: discard what it changed and wake the listeners.
    ///
    /// **The report to the server is not the same as a fresh list.**
    /// When the player closes, the state goes out; but what the app shows comes
    /// from its cache, and that knows nothing about it. Whoever comes straight
    /// back therefore sees the state from before — the finding from the
    /// test report of 2026-08-11.
    ///
    /// Discarding is targeted and not everything: an empty cache would mean reloading every
    /// view afterwards, and over a thin line that is the
    /// wait this cache exists against.
    /// Discards "Continue Watching" together with its snapshot — the next fetch asks the server.
    public func reloadContinueWatching() async {
        for key in cache.keys where key.hasPrefix("resumable:") {
            cache[key] = nil
            snapshots.remove(key: key)
        }
    }

    public func refreshAfterPlayback(ids: [String]) async {
        guard !ids.isEmpty else { return }
        for id in ids { invalidateCache(containing: id) }
        notifyListsChanged()
    }

    /// Which kinds a library of this sort contains.
    ///
    /// **The board has been in `Core` since AP58 R6** (``Core/Library/Kind/overviewKinds``) —
    /// the same one Home and library ask for; see ``prewarm()``.
    public nonisolated static func itemKinds(for kind: Core.Library.Kind) -> [MediaItem.Kind] {
        kind.overviewKinds
    }

    /// Discards everything remembered — memory **and** snapshots — and passes the word on.
    ///
    /// For the button "Sync now" in Settings: without it a
    /// newly added title would stay invisible for up to an hour, and there would be no
    /// way to shorten that. The notification at the end makes the open
    /// views reload — their next fetch then necessarily goes to the
    /// server, because nothing lies here any more.
    public func forgetCachedLists() {
        cache.removeAll()
        libraryList = nil
        counts.removeAll()
        snapshots.removeAll()
        notifyListsChanged()
    }

    /// Serves from the cache — and waits only if there is really nothing there.
    ///
    /// The order is the concept, which is why it is spelled out here:
    ///
    /// 1. **Fresh entry** → return immediately.
    /// 2. **Expired entry** → return immediately anyway, and fetch fresh
    ///    in the background; if the result differs, ``listChanges()`` fires.
    /// 3. **Running fetch** for the same key → attach instead of asking twice.
    /// 4. **Snapshot from disk** → like an expired entry: show
    ///    immediately, confirm in the background. This is the cold-start case — the
    ///    view is up before the server has sent the first byte.
    /// 5. Only with no stock at all is there a wait.
    ///
    /// The fetch runs as a task of its own, detached from the waiter: if the
    /// viewer switches the area, their view cancels — the fetch runs to completion
    /// and fills the cache for next time.
    ///
    /// Not `private` so that the checks can play through deduplication and expiry behavior
    /// without a server.
    func cachedItems(
        key: String,
        lifetime: Duration? = nil,
        persisted: Bool = true,
        load: @escaping @Sendable () async throws -> [MediaItem]
    ) async throws -> [MediaItem] {
        let maxAge = lifetime ?? cacheLifetime

        if let entry = cache[key] {
            if !entry.fromSnapshot, entry.stored.duration(to: .now) < maxAge {
                return entry.items
            }
            refreshList(key: key, persisted: persisted, load: load)
            return entry.items
        }
        if let running = inFlightLists[key] {
            return try await running.value
        }
        if persisted, let stored = snapshots.load([MediaItem].self, key: key) {
            // The read blocks the actor for milliseconds — measured against the
            // network with seconds to the first byte, that is the cheap way.
            cache[key] = CachedList(items: stored, stored: .now, fromSnapshot: true)
            refreshList(key: key, persisted: persisted, load: load)
            return stored
        }

        let task = Task { try await load() }
        inFlightLists[key] = task
        defer { inFlightLists[key] = nil }
        let items = try await task.value
        cache[key] = CachedList(items: items, stored: .now, fromSnapshot: false)
        if persisted { snapshots.save(items, key: key) }
        return items
    }

    /// Fetches a list anew without anyone waiting for it.
    func refreshList(
        key: String,
        persisted: Bool,
        load: @escaping @Sendable () async throws -> [MediaItem]
    ) {
        guard inFlightLists[key] == nil else { return }
        let task = Task { try await load() }
        inFlightLists[key] = task
        Task {
            // Errors bewusst still: the old data is already on screen,
            // the next access tries again — a message about a
            // failed sync that nobody triggered would only confuse.
            let items = try? await task.value
            inFlightLists[key] = nil
            guard let items else { return }
            let changed = cache[key]?.items != items
            cache[key] = CachedList(items: items, stored: .now, fromSnapshot: false)
            if persisted { snapshots.save(items, key: key) }
            if changed { notifyListsChanged() }
        }
    }

    // MARK: - Wer vom stillen Austausch erfahren will

    /// Reports when a list was replaced in the background.
    ///
    /// **The missing piece of the cache-first path.** Whoever was served immediately from the
    /// snapshot sees an old state — somebody has to tell them
    /// that something new has arrived in the meantime. The views' models listen
    /// here and then reload from the (now fresh) cache; a network fetch
    /// no longer results from it.
    ///
    /// `bufferingNewest(1)`: when four libraries are confirmed one after
    /// the other on launch, the message "there were changes" is enough for the listener —
    /// four queued repetitions of it would be four superfluous rebuilds.
    ///
    /// **`async`, although nothing waits here** — and that is not cosmetic
    /// but the lesson from the finding of 2026-08-13. (spelled out at
    /// ``ContentSource/listChanges()``): when `async` was absent here, the call
    /// on the concrete type deviated to the contract's default of the same name
    /// — a stream that ends immediately. The signature must match the contract to the
    /// letter, otherwise with two candidates the wrong one wins.
    public func listChanges() async -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let id = UUID()
            listObservers[id] = continuation
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                Task { await self.removeListObserver(id) }
            }
        }
    }

    func removeListObserver(_ id: UUID) {
        listObservers[id] = nil
    }

    func notifyListsChanged() {
        for continuation in listObservers.values {
            continuation.yield()
        }
    }

    /// Discards the cache — after a playback, for instance, the
    /// progress changes, and then the old state must not appear.
    /// The snapshots go along, for the same reason.
    public func invalidateCache() {
        cache.removeAll()
        libraryList = nil
        counts.removeAll()
        snapshots.removeAll()
    }

    /// Which fields the server should deliver along.
    ///
    /// `ParentBackdropImageTags` and `ParentThumbImageTag` are indispensable:
    /// episodes carry no backdrop of their own, only the series. Without this
    /// parameter the header area of Home stays empty — that was exactly the case.
    /// `SortName` was added when ordering became client-side: the server
    /// sorts titles by this name (articles stripped), and whoever orders on their own
    /// needs the same key — otherwise "The Prouklaus" would be filed under T.
    static let listFields = [
        "Overview", "Genres", "ProductionYear", "CommunityRating", "CriticRating",
        "ProviderIds", "ImageTags", "BackdropImageTags", "UserData", "RunTimeTicks",
        "OfficialRating", "Studios", "ParentBackdropItemId", "ParentBackdropImageTags",
        "ParentLogoItemId", "ParentThumbItemId", "SeriesId", "IsFolder",
        "DateCreated", "PremiereDate", "ChildCount", "RecursiveItemCount", "SortName",
        // **`PrimaryImageAspectRatio` has to be requested** — measured on 2026-09-08:
        // without this field it is missing in **22 of 22** responses, with it it is in
        // all of them. It carries the image format and thus the frame in which a tile
        // is drawn; see ``ItemMapping/wideImage(_:)``.
        "PrimaryImageAspectRatio",
    ].joined(separator: ",")
    static func sortField(_ sortBy: Core.ItemFilter.SortBy) -> String {
        switch sortBy {
        case .title: "SortName"
        case .dateAdded: "DateCreated"
        case .dateCreated: "PremiereDate,ProductionYear"
        case .rating: "CommunityRating"
        // The media server has no notion of "as delivered" — it delivers what it
        // sorts. For it the usual order stays; `.natural` belongs to the
        // portals, whose lists bring an order of their own.
        case .natural: "SortName"
        }
    }

    /// Whether an entry is a pure directory — as opposed to series and
    /// seasons, which the server also lists as folders.
    static func isPlainFolder(_ dto: BaseItemDto) -> Bool {
        switch dto.type {
        case .folder, .collectionFolder, .userView, .aggregateFolder, .playlistsFolder:
            true
        default:
            false
        }
    }

    /// What the media server calls this kind — `nil` if it does not know it.
    ///
    /// **Explicitly `nil` and not the empty string.** `.separator`
    /// is a subheading from a portal; the server knows nothing
    /// like it. An empty value in `IncludeItemTypes` there would mean
    /// not "nothing" but **"everything"** — a query for an
    /// entry type that does not exist would thus return the whole catalog.
    static func itemType(_ kind: MediaItem.Kind) -> String? {
        switch kind {
        case .series: "Series"
        case .season: "Season"
        case .episode: "Episode"
        case .movie: "Movie"
        case .homeVideo: "Video"
        case .channel: "TvChannel"
        case .collection: "BoxSet"
        // The server manages folders itself — see ``isPlainFolder``.
        case .folder: "Folder"
        case .separator: nil
        }
    }
}

import Core
import Foundation
import JellyfinAPI

/// The playback session and the state of a title on the server.
extension JellyfinSource {

    // MARK: - Wiedergabesitzung

    /// Fetches the session for this title from the server: `POST /Items/{id}/PlaybackInfo`.
    ///
    /// Whether a title ID recognisably does **not** come from this server.
    ///
    /// Jellyfin issues IDs as 32 hex digits. The Xtream provider builds
    /// its own from parts with hash signs in between (`…#movie#339501#mkv`), and a
    /// hash sign never occurs in a server ID. More precision is not needed:
    /// the question is "does this belong here", not "whom does it belong to".
    public static func isForeignItemID(_ itemID: String) -> Bool {
        itemID.contains("#")
    }

    /// If the handshake fails, playback starts anyway — with its
    /// own ID and the title ID as media source, which is the same
    /// at Jellyfin. This is deliberately not an abort: a server that does not answer the request
    /// often delivers the file nonetheless, and a movie that plays while
    /// the session limps is better than none at all.
    func establishSession(for itemID: String) async -> PlaybackSession {
        // **A foreign title does not belong here at all, and that should be visible.**
        //
        // The same mix-up slipped through twice (2026-08-15 and 2026-08-23):
        // a call site passed along the media server even though the title came from the
        // IPTV provider. The log then showed only `badRequest` next to an
        // address — correct, but silent about the fact that the **source** was wrong
        // and not the request. This line says it.
        if Self.isForeignItemID(itemID) {
            Diagnostics.playbackProblem(
                "Wrong source: \(itemID) is a provider identifier, but the Jellyfin server "
                    + "was asked — the call site passes on the wrong "
                    + "``ContentSource`` on",
                since: nil
            )
        }

        let fallback = PlaybackSession(
            itemID: itemID,
            playSessionID: UUID().uuidString,
            mediaSourceID: itemID
        )

        var components = URLComponents(
            url: credentials.serverURL.appending(path: "Items/\(itemID)/PlaybackInfo"),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = [URLQueryItem(name: "UserId", value: credentials.userID)]
        guard let url = components?.url else {
            activeSession = fallback
            return fallback
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(authorization, forHTTPHeaderField: "Authorization")

        let established: PlaybackSession
        do {
            request.httpBody = try JSONEncoder().encode(PlaybackHandshake.Body.standard())
            let (data, response) = try await load(request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode)
            else { throw SourceFailure.badRequest }

            let info = try decoder.decode(PlaybackHandshake.Reply.self, from: data)
            established = PlaybackSession(
                itemID: itemID,
                playSessionID: info.playSessionId ?? fallback.playSessionID,
                mediaSourceID: info.mediaSources.first?.id ?? itemID
            )
            Diagnostics.success(url, step: "Request session", detail: established.playSessionID)
            // The result of the handshake as a whole — when troubleshooting, what counts
            // is which version the server chose and how many it offered.
            Diagnostics.verbose(
                "PlaybackInfo: session \(established.playSessionID), "
                    + "source \(established.mediaSourceID), "
                    + "\(info.mediaSources.count) versions"
            )
        } catch {
            Diagnostics.failure(url, step: "Request session", error: error)
            established = fallback
        }

        activeSession = established
        return established
    }

    /// Ends the running encoding on the server: `DELETE /Videos/ActiveEncodings`.
    ///
    /// Belongs at every end and every fresh start — on a seek via the server the
    /// old ffmpeg would otherwise keep running and read the disk in parallel with the new one. The
    /// server needs both IDs for this: the device and the session.
    func discardActiveEncoding() async {
        guard let active = activeSession else { return }
        activeSession = nil

        var components = URLComponents(
            url: credentials.serverURL.appending(path: "Videos/ActiveEncodings"),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = [
            URLQueryItem(name: "deviceId", value: deviceID),
            URLQueryItem(name: "playSessionId", value: active.playSessionID),
        ]
        guard let url = components?.url else { return }

        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.setValue(authorization, forHTTPHeaderField: "Authorization")

        // The response does not count: if no encoding was running — for instance after
        // unchanged delivery — the server answers with an error, and exactly that is
        // meaningless here.
        _ = try? await load(request)
    }

    /// The session for this title, if it is still the current one.
    func currentSession(for itemID: String) -> PlaybackSession? {
        guard let active = activeSession, active.itemID == itemID else { return nil }
        return active
    }

    public func report(progress: PlaybackProgress, for itemID: String, isPaused: Bool) async throws {
        invalidateCache(containing: itemID)
        // The session ID belongs in every report: otherwise the server does not assign the state
        // to any encoding and considers it orphaned after a short deadline —
        // then it deletes its data, and the player runs into nothing.
        let playback = currentSession(for: itemID)
        await announce(
            "Sessions/Playing/Progress",
            body: ProgressReport(
                itemId: itemID,
                positionTicks: Self.ticks(progress.position),
                isPaused: isPaused,
                playSessionId: playback?.playSessionID,
                mediaSourceId: playback?.mediaSourceID
            ),
            step: "Report progress"
        )
    }

    public func beginSession(for itemID: String) async throws {
        // Without this report the server does not track the session: in its
        // web interface the device does not appear at all, and the progress that
        // follows has nothing it could attach to.
        //
        // `CanSeek` is part of it so that the web interface's remote
        // offers a scrub bar instead of a locked bar.
        let playback = currentSession(for: itemID)
        await announce(
            "Sessions/Playing",
            body: PlaybackStartReport(
                itemId: itemID,
                positionTicks: 0,
                canSeek: true,
                playSessionId: playback?.playSessionID,
                mediaSourceId: playback?.mediaSourceID
            ),
            step: "Register session"
        )
    }

    // MARK: - Protokoll an den Server

    /// Sends a log to the server, where it is stored as a file.
    ///
    /// **The only way to get a diagnostic off the TV.** tvOS has neither
    /// mail nor a share sheet — both exist only on iOS and macOS. And collecting a
    /// log from the device is refused by macOS over the network ("Device not
    /// configured"); with a cable you are tied to the spot.
    ///
    /// Jellyfin accepts client logs for exactly this purpose and stores them with its
    /// own. They can be picked up in the web interface under Dashboard → Logs.
    /// No additional service, no credentials in the app, and the server is
    /// there anyway.
    ///
    /// The server can switch off acceptance (`AllowClientLogUpload`). It then answers
    /// with 403, and the error is passed on instead of swallowed: a button that does
    /// nothing and reports success is worse than one that complains.
    ///
    /// What comes back is the file name **that the server assigned.** It is the
    /// only information with which the file can be found again in the web interface
    /// — a self-invented name would exist on the TV and nowhere
    /// else, and that is exactly how it once was here.
    public func uploadLog(_ text: String) async throws -> String {
        let url = credentials.serverURL.appending(path: "ClientLog/Document")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        request.httpBody = Data(text.utf8)

        do {
            let (data, response) = try await load(request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode)
            else {
                throw SourceFailure.badRequest
            }
            let name = Self.uploadedLogName(from: data) ?? "(name unknown)"
            Diagnostics.success(url, step: "Send log", detail: name)
            return name
        } catch {
            Diagnostics.failure(url, step: "Send log", error: error)
            throw error
        }
    }

    /// Reads the file name from the response to `ClientLog/Document`.
    ///
    /// The server answers with `{"fileName": "…"}` — depending on the version also in its
    /// usual capitalisation as `FileName`. Both are accepted instead of committing
    /// to one: a field name is not a contract on which sending
    /// should fail. A response without a name is therefore not an error either,
    /// just one without information — the caller gets `nil` and says so honestly.
    static func uploadedLogName(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return (json["fileName"] ?? json["FileName"]) as? String
    }

    // MARK: - Gesehen und Favorit

    /// Sets or deletes the watched mark.
    ///
    /// Two endpoints instead of one with a payload: the server distinguishes by the
    /// **method**, not by the body — `POST` sets, `DELETE` deletes.
    public func setPlayed(_ isPlayed: Bool, for itemID: String) async throws {
        try await mark("PlayedItems", itemID: itemID, on: isPlayed, step: "Watched mark")
    }

    /// **One request for the container** — the server passes the mark on to every episode below.
    ///
    /// The lists that hold the episodes are dropped as well: ``mark(_:itemID:on:step:)`` knows
    /// only the container, and the episode list of a series does not contain its season.
    public func setPlayed(
        _ isPlayed: Bool, forEpisodes episodes: [String], of series: String,
        container: String?
    ) async throws {
        guard let container else {
            for episode in episodes { try await setPlayed(isPlayed, for: episode) }
            return
        }
        try await setPlayed(isPlayed, for: container)
        for episode in episodes { invalidateCache(containing: episode) }
    }

    /// **Only the position to zero** — `POST /UserItems/{id}/UserData` (Jellyfin 10.9+, verified on
    /// server 12.1). The unwatched mark would have done the same for "Continue Watching",
    /// but would also have touched "watched"; Apple removes only the row on removal.
    public func removeFromContinueWatching(_ itemID: String) async throws {
        invalidateCache(containing: itemID)
        var address = URLComponents(
            url: credentials.serverURL.appending(path: "UserItems/\(itemID)/UserData"),
            resolvingAgainstBaseURL: false)
        address?.queryItems = [URLQueryItem(name: "userId", value: credentials.userID)]
        guard let url = address?.url else { throw SourceFailure.badRequest }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(#"{"PlaybackPositionTicks":0}"#.utf8)
        do {
            let (_, response) = try await load(request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode)
            else {
                throw SourceFailure.badRequest
            }
            Diagnostics.success(url, step: "From Continue Watching", detail: "position reset to zero")
        } catch {
            Diagnostics.failure(url, step: "From Continue Watching", error: error)
            throw error
        }
    }

    public func setFavorite(_ isFavorite: Bool, for itemID: String) async throws {
        try await mark("FavoriteItems", itemID: itemID, on: isFavorite, step: "Favorite mark")
    }

    /// Common path for both marks.
    ///
    /// **The cache is discarded, and that is no extra here.** Both
    /// marks appear in the same lists that are kept for two minutes. Without
    /// discarding you would not see your own keypress: you mark a title,
    /// go back, and it stands there unmarked — the same bug as with progress,
    /// just on a different mark.
    func mark(_ path: String, itemID: String, on: Bool, step: String) async throws {
        invalidateCache(containing: itemID)

        let url = credentials.serverURL.appending(
            path: "Users/\(credentials.userID)/\(path)/\(itemID)"
        )
        var request = URLRequest(url: url)
        request.httpMethod = on ? "POST" : "DELETE"
        request.setValue(authorization, forHTTPHeaderField: "Authorization")

        do {
            // **A 401 is not a success** (AP6 · Q5, expert review 2026-08-24).
            // `_ = try await session.data(for: request)` stood here, and that
            // throws only on a transport error: on a rejected
            // request the trace wrote "✓ set", the optimistically set
            // checkmark stayed, the rollback never took effect — and on the next
            // load the mark was gone without anything recording it.
            //
            // In the same type `uploadLog` and `handshake` have long done it
            // right; here the three lines were missing.
            let (_, response) = try await load(request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode)
            else {
                throw SourceFailure.badRequest
            }
            Diagnostics.success(url, step: step, detail: on ? "set" : "cleared")
        } catch {
            Diagnostics.failure(url, step: step, error: error)
            throw error
        }
    }

    /// What the server says about this account.
    ///
    /// **Read and displayed, not trusted** — the core sentence of parental controls. The
    /// server filters more reliably than any app because it does not release blocked titles
    /// in the first place; but it knows nothing of Xtream, nothing of the portals and nothing of
    /// the device the app runs on. That is why both are asked and the stricter
    /// one applies.
    ///
    /// **`Users/Me` and not `Users/<ID>`.** Both answer the same; the first
    /// form asks for the account that belongs to the access token — and that is exactly
    /// the question. After a move or a swapped access, the second would use the
    /// remembered ID, and the answer would be that of a different person.
    public func userPolicy() async throws -> UserPolicy {
        let reply: UserResponse = try await get("Users/Me")
        return reply.accessPolicy
    }

    public func endSession(for itemID: String, at position: TimeInterval) async throws {
        // Here too, and not only on the running report: whoever aborts a title
        // without anything having been reported in between would otherwise leave playback with the old state
        // — and meet it again on the detail page.
        invalidateCache(containing: itemID)
        // If the sign-off is omitted, the session stays at the server as
        // "running" — until its own cleanup deadline. On the TV this is not
        // noticeable; in the web interface it shows for hours a movie that
        // ended long ago.
        let playback = currentSession(for: itemID)
        await announce(
            "Sessions/Playing/Stopped",
            body: PlaybackStopReport(
                itemId: itemID,
                positionTicks: Self.ticks(position),
                playSessionId: playback?.playSessionID,
                mediaSourceId: playback?.mediaSourceID
            ),
            step: "Unregister session"
        )
        // And the encoding afterwards: the server does stop by itself at some point,
        // but until then ffmpeg keeps reading the file — on a disk
        // whose read rate demonstrably collapses under a second reader.
        if playback != nil {
            await discardActiveEncoding()
        }

        // **And discard once more, just before the report.** The discarding at the very
        // top alone is not enough: between it and this line lie the sign-off
        // and the cleanup of the encoding — seconds in which the
        // wrapper already refreshes the views once (``PlaybackRefresh``).
        // What comes in then is the state from **before** the sign-off, and it
        // lands as a fresh entry in the cache. The report right below it
        // would then hit a cache that insists on the old state for two
        // minutes — "Continue Watching" would stay empty although the server long since
        // knows.
        invalidateCache(containing: itemID)

        // **Only after the sign-off, not on the discarding above:** the listeners
        // reload immediately on this report — before it, the server would not yet know the
        // end position, and "Continue Watching" would come back with the old state.
        // That was exactly the finding of the test days: the Home shelf
        // learned of the end of playback only on the next app restart.
        notifyListsChanged()
    }
}

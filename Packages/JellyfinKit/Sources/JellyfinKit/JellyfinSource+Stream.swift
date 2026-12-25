import Core
import Foundation
import JellyfinAPI
import MediaContainers

/// The address of a stream and its subtitles.
extension JellyfinSource {

    public func streamURL(for itemID: String, decision: PlaybackDecision) async throws -> URL {
        // **Clean up first, then sign in, then build the address.**
        //
        // Clean up: if an encoding is still running for an earlier address, it is
        // explicitly ended at the server. Without this, ffmpeg keeps reading the old file
        // while the new one starts — two readers on the same disk, and
        // that is exactly what once suffocated a playback here.
        //
        // Sign in: the handshake via `PlaybackInfo` fetches the session ID
        // that the **server** issues. The self-rolled UUID from before was unknown to
        // it; it considered the encoding orphaned and deleted its data after ten
        // seconds — the player ran into a 404.
        //
        // **Both at once, not one after the other** (AP75, 2026-10-11): the cleanup clears
        // the old session, the sign-in fetches the new one — two requests that need nothing
        // from each other. One after the other they cost two round trips to the server on
        // Continue Watching instead of one; `discardActiveEncoding` takes the old
        // ID before it waits, and `establishSession` sets the new one only at the end.
        async let cleanedUp: Void = discardActiveEncoding()
        let playback = await establishSession(for: itemID)
        await cleanedUp

        // **HLS goes on a path of its own: the playlist.** `main.m3u8`
        // covers the full runtime; Apple's engine fetches the segments itself
        // and jumps within it wherever it wants. Everything else is a continuous
        // file — either unchanged (`stream`, with range access: for Apple's engine
        // **and** for our own remuxer, see ``wantsUntouchedFile(_:)``)
        // or repackaged by the server (`stream.mp4`, now only for VLC: Apple's engine
        // fundamentally cannot open a growing stream without range access,
        // see ``Delivery/hls``).
        if decision.delivery == .hls {
            var playlist = URLComponents(
                url: credentials.serverURL.appending(
                    path: Self.hlsPlaylistPath(for: decision, itemID: itemID)),
                resolvingAgainstBaseURL: false
            )
            playlist?.queryItems = Self.hlsQuery(
                for: decision,
                accessToken: credentials.accessToken,
                deviceID: deviceID,
                playback: playback
            )
            guard let url = playlist?.url else { throw SourceFailure.badRequest }
            Diagnostics.verbose(
                "Stream URL \(Diagnostics.loggable(url)) — delivery \(decision.delivery.rawValue)"
            )
            return url
        }

        let path =
            Self.wantsUntouchedFile(decision.delivery)
            ? "Videos/\(itemID)/stream"
            : "Videos/\(itemID)/stream.mp4"
        var components = URLComponents(
            url: credentials.serverURL.appending(path: path),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = Self.streamQuery(
            for: decision,
            accessToken: credentials.accessToken,
            deviceID: deviceID,
            playback: playback
        )

        guard let url = components?.url else { throw SourceFailure.badRequest }
        // Only the path, without the query part — the access token would be in it. When
        // looking for a playback error this line is the anchor: it shows
        // whether the request was raw, remuxed or transcoded.
        Diagnostics.verbose(
            "Stream URL \(Diagnostics.loggable(url)) — delivery \(decision.delivery.rawValue)"
        )
        return url
    }

    /// Whether this delivery path needs the file **untouched** — path `stream`
    /// and `static=true`.
    ///
    /// **Two paths want the same thing, and one of them was never asked for.** With
    /// ``Delivery/directPlay`` Apple's engine reads the file itself, with
    /// ``Delivery/remuxInApp`` our own remuxer reads it — both via
    /// partial fetches, both on the raw bytes. But in two places only
    /// `directPlay` was asked for, and so the remuxer got `stream.mp4` with
    /// `static=false`.
    ///
    /// **The consequence was not an error but a silent regression** (on-device test
    /// 2026-08-11): the server remuxed on its own — its log lists the run as
    /// `FFmpeg.Remux` — and such a stream arrives without range access and
    /// without length. ``HTTPByteRangeSource`` needs both, ``MatroskaFileSession``
    /// therefore threw, and the player fell back to VLC as designed. What the
    /// viewer saw: picture and sound start, then the picture freezes and the sound
    /// keeps going — VLC starved on the same progressive stream. The
    /// diagnostics said `native/remuxInApp`, what played was `vlc/directPlay`.
    ///
    /// Hence a named question here instead of the same comparison twice: whoever
    /// adds a third raw delivery path changes one place and not two
    /// — and the second was the one that got forgotten.
    static func wantsUntouchedFile(_ delivery: Delivery) -> Bool {
        switch delivery {
        case .directPlay, .remuxInApp, .renderInApp: true
        case .hls, .remux, .transcode: false
        }
    }

    /// The query parts of the playback address.
    ///
    /// Extracted and stateless so that address building can be tested without
    /// asking a server. Two bugs lay exactly here that showed up on the device
    /// only as "looks bad" and "picture is washed out" respectively —
    /// both symptoms that cannot be traced from the surface.
    ///
    /// The three IDs are in **every** address: `PlaySessionId` and
    /// `MediaSourceId` come from the `PlaybackInfo` handshake, `DeviceId` is the
    /// device ID. Without the session ID the server treats the encoding as
    /// orphaned and deletes its data after ten seconds — the documented reason for
    /// "video hangs".
    static func streamQuery(
        for decision: PlaybackDecision,
        accessToken: String,
        deviceID: String,
        playback: PlaybackSession
    ) -> [URLQueryItem] {
        var query = [
            URLQueryItem(name: "api_key", value: accessToken),
            URLQueryItem(name: "MediaSourceId", value: playback.mediaSourceID),
            URLQueryItem(name: "PlaySessionId", value: playback.playSessionID),
            URLQueryItem(name: "DeviceId", value: deviceID),
            URLQueryItem(
                name: "static",
                value: wantsUntouchedFile(decision.delivery) ? "true" : "false"),
        ]

        switch decision.delivery {
        case .hls:
            // Does not occur here: the playlist has its own path and
            // its own query parts — see ``hlsQuery(for:accessToken:deviceID:playback:)``.
            break

        case .directPlay, .remuxInApp, .renderInApp:
            // `static=true` delivers the file unchanged. Any further
            // parameter would make the server do something after all.
            //
            // **The same holds for remuxing in the app** — and necessarily so: our own
            // remuxer reads the file as it is, with partial fetches. Anything the server
            // changes along the way would make it unreadable.
            break

        case .remux:
            // `copy` makes the server start ffmpeg with `-codec:v:0 copy
            // -codec:a:0 copy` — verified against its log, which
            // is then also called "FFmpeg.Remux" and not "FFmpeg.Transcode".
            //
            // The resulting stream arrives without range access and without length —
            // a path only VLC still takes (resuming a Matroska via the
            // server offset). Apple's engine fundamentally does not open such a thing;
            // it gets the equivalent as HLS with fMP4 segments.
            //
            // The container has to be passed along: without `container` the
            // server repackages into the **same** container (verified: the response
            // came as `video/x-matroska`), and the whole effort would
            // be for nothing.
            query += [
                URLQueryItem(name: "container", value: "mp4"),
                URLQueryItem(name: "videoCodec", value: "copy"),
                URLQueryItem(name: "audioCodec", value: "copy"),
            ]

        case .transcode:
            query += [
                // The container has to be passed along here too, for the same
                // reason as with remuxing and with a worse consequence: without
                // `container` the server delivers a transport stream — verified against the server,
                // the response came as `video/mp2t`. Apple's engine does not open that
                // outside HLS. And the pairing "native engine
                // plus transcoding" is no special case: it arises with Dolby
                // Vision as soon as a bandwidth limit is set. What remained was
                // a black picture, triggered by a setting that was made three
                // layers away.
                URLQueryItem(name: "container", value: "mp4"),
                URLQueryItem(name: "videoCodec", value: "h264"),
                URLQueryItem(name: "audioCodec", value: "aac"),
            ]

            // Before, 1500000 and 1280 were hardcoded here. As a result every
            // transcoded title looked like it was on mobile data even on the home network, and the
            // viewer's setting (see ``StreamQuality``) had no
            // effect — it was bypassed without anything missing anywhere.
            //
            // Without a set limit none may appear in the address: the server
            // otherwise takes the given number as a cap and transcodes down a
            // better picture that it could also deliver uncut.
            if let bitrate = decision.maxBitrate {
                query.append(URLQueryItem(name: "videoBitRate", value: String(bitrate)))
            }
            if let width = decision.maxWidth {
                query.append(URLQueryItem(name: "maxWidth", value: String(width)))
            }
        }

        // **The server-side start point for VLC used to be here** — dropped with
        // the VLC removal (AP8, 2026-09-02): with unchanged delivery the server
        // answers range requests, and Apple's engine resumes on its own. For HLS the spot
        // lives on in ``hlsQuery``, with a different job — reasoning at
        // ``PlaybackDecision/startAt``.

        return query
    }

    /// Always the single media playlist — the documented path since 2026-08-01.
    ///
    /// For three days a switch to the master playlist (`master.m3u8`) stood here for
    /// the subtitle side track. It was deliberately removed again: on
    /// Dolby Vision titles the master playlist declares the copy wrongly and
    /// puts transcoding fallbacks next to it — on the device the picture stayed black,
    /// it could not be turned off on the server, and even a playlist repaired
    /// client-side did not fix it (05./2026-08-06). Since then the app
    /// draws subtitles itself; see ``subtitleCues(for:index:)``.
    static func hlsPlaylistPath(for decision: PlaybackDecision, itemID: String) -> String {
        "Videos/\(itemID)/main.m3u8"
    }

    /// Fetches a text subtitle track as a finished list of lines.
    ///
    /// The server converts embedded tracks to WebVTT (`Stream.vtt`) — on the
    /// **first** fetch per file it extracts them from the whole container for this,
    /// which can take a while for large files; after that it sits in the server cache
    /// and comes back in milliseconds.
    /// - Parameter format: How the track exists in the file.
    ///
    ///   **ASS is fetched raw and not converted.** The conversion to
    ///   WebVTT loses the position — and with it the distinction between
    ///   dialogue (bottom) and sign (top). That was exactly why ASS previously
    ///   needed the second engine.
    public func subtitleCues(
        for itemID: String, index: Int, format: MediaSource.SubtitleFormat? = nil
    ) async throws -> [SubtitleCue] {
        let isASS = format == .ass || format == .ssa
        let url = credentials.serverURL.appending(
            path: "Videos/\(itemID)/\(itemID)/Subtitles/\(index)/Stream.\(isASS ? "ass" : "vtt")"
        )
        var request = URLRequest(url: url)
        // The extraction on first fetch takes time — the usual short deadline
        // would abort exactly when the server is still working.
        request.timeoutInterval = 60
        request.setValue(authorization, forHTTPHeaderField: "Authorization")

        let (data, response) = try await load(request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
            let text = String(data: data, encoding: .utf8)
        else { throw SourceFailure.badRequest }

        // **Recognised by content and not only by the declaration.** Older server versions
        // answer `Stream.ass` with converted WebVTT; whoever then stubbornly uses the
        // ASS reader gets zero lines and no hint.
        if isASS, !text.hasPrefix("WEBVTT") {
            let cues = ASSSubtitles.parse(text)
            if !cues.isEmpty { return cues }
        }
        return WebVTTSubtitles.parse(text)
    }

    /// A PGS subtitle track as decoded images — for our own renderer.
    ///
    /// The server delivers the track **raw** (`Stream.pgssub`, "PG" segments,
    /// verified on our own server); it cannot convert it, and it answers the VTT request
    /// for image tracks permanently with an error. On the first fetch
    /// per file it first extracts the track — the same wait as with text,
    /// the same patience on the caller's side.
    /// - Parameter format: PGS or VobSub — the two image formats
    ///   take different paths through the same server.
    ///
    ///   **For VobSub the roadmap contained a wrong statement.** It said
    ///   the DVD image formats could be "neither converted nor delivered raw; every
    ///   request ends immediately in an error". The first is true — the server
    ///   answers `.vtt` and `.idx` with 400. The second is not: **it delivers `.sub`
    ///   without complaint** (measured on 2026-08-10, 92 kilobytes for one track).
    public func subtitleImageCues(
        for itemID: String, index: Int, format: MediaSource.SubtitleFormat = .pgs
    ) async throws
        -> [SubtitleImageCue]
    {
        let suffix = format == .vobsub ? "sub" : "pgssub"
        let url = credentials.serverURL.appending(
            path: "Videos/\(itemID)/\(itemID)/Subtitles/\(index)/Stream.\(suffix)"
        )
        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        request.setValue(authorization, forHTTPHeaderField: "Authorization")

        let (data, response) = try await load(request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode)
        else { throw SourceFailure.badRequest }

        let cues =
            format == .vobsub
            ? VobSubSubtitles.parse(data) : PGSSubtitles.parse(data)
        guard !cues.isEmpty else { throw SourceFailure.badRequest }
        return cues
    }

    /// The query parts of the playlist — the path for Apple's engine.
    ///
    /// The values are those with which Swiftfin and jellyfin-web coax a playable
    /// stream out of the same server:
    ///
    /// - `PlaySessionId` and `MediaSourceId` come **from the handshake**, not
    ///   from our own dice rolling. Without the server's ID it considered the
    ///   encoding orphaned, ended it after about ten seconds and deleted
    ///   the finished segments — the player ran into a 404.
    /// - `SegmentContainer=mp4` is the fix for the actual codec error
    ///   of the first HLS period: AVFoundation requires HEVC in fMP4 segments; in
    ///   MPEG-TS the picture stayed black.
    /// - `VideoCodec`/`AudioCodec` name what may arrive. The server copies
    ///   what fits and transcodes the rest — it answers the question of what the device can do
    ///   better than the client.
    /// - `MinSegments=1` lets playback start as soon as **one** piece
    ///   is ready. **From two to one** (F-004, 2026-09-03): "Return" (Hi10P, the
    ///   server transcodes) needed 6.3 s until "ready" — the ffmpeg startup plus
    ///   two finished pieces of three seconds. With one piece half
    ///   the wait disappears; whether the VAAPI server then stays ahead of the player is up to
    ///   the next measurement. If it does not, two is right again.
    /// - **No `StartTimeTicks`.** The playlist covers the full runtime and
    ///   would start at zero despite the parameter — the documented bug on which the old
    ///   resume failed. The player seeks on its own after opening.
    /// - `VideoBitrate` is **always** in the address, not only when a
    ///   limit is set — see ``fallbackVideoBitrate``.
    static func hlsQuery(
        for decision: PlaybackDecision,
        accessToken: String,
        deviceID: String,
        playback: PlaybackSession
    ) -> [URLQueryItem] {
        var query = [
            URLQueryItem(name: "api_key", value: accessToken),
            URLQueryItem(name: "MediaSourceId", value: playback.mediaSourceID),
            URLQueryItem(name: "PlaySessionId", value: playback.playSessionID),
            URLQueryItem(name: "DeviceId", value: deviceID),
            URLQueryItem(name: "VideoCodec", value: "h264,hevc"),
            // **E-AC-3 is no longer copied — a targeted trial (2026-08-05).**
            // The on-device test shows clearly offset audio in the chunked stream on an E-AC-3 title
            // (Dolby Digital Plus with Atmos), while AC-3 and AAC ran cleanly.
            // Suspicion: the priming handling of E-AC-3 in fMP4 segments. Without `eac3`
            // in the list the server transcodes exactly this track to multichannel AAC —
            // the video track stays a copy. If the test confirms sync, it stays that way and the
            // roadmap records it; if not, the format was not the cause.
            URLQueryItem(name: "AudioCodec", value: "aac,ac3"),
            // **Eight, not six** (review agent 2026-08-23): the device profile
            // promises eight channels, but the number in the playback address
            // wins — every 7.1 title was silently downmixed to 5.1.
            URLQueryItem(name: "MaxAudioChannels", value: "8"),
        ]
        // **No start position in the HLS address — learned for the second time**
        // (F-014, 2026-09-04): the attempt from F-013 to pass `StartTimeTicks`
        // so that ffmpeg starts at that position broke
        // "Continue Watching" completely. The segment addresses of the playlist inherit
        // the query part, and the segment endpoint throws it back:
        // `ArgumentException: StartTimeTicks is not allowed` for
        // `hls1/main/-1.mp4`, HTTP 400, the engine gives up after 0.1 s. That
        // was exactly "the documented bug of the first HLS period" that once stood in this
        // comment. The thirty seconds on resume
        // thus remain the server waiting for its own remuxing;
        // ``PlaybackDecision/startAt`` carries the position onward, for a
        // path that needs it elsewhere.
        query += [
            URLQueryItem(name: "SegmentContainer", value: "mp4"),
            URLQueryItem(name: "TranscodingContainer", value: "mp4"),
            URLQueryItem(name: "TranscodingProtocol", value: "hls"),
            URLQueryItem(name: "MinSegments", value: "1"),
            URLQueryItem(name: "BreakOnNonKeyFrames", value: "True"),
        ]
        // **The eight-bit condition belongs in THIS address** (F-015, 2026-09-05,
        // Woujeinspes Skutgro: "does not play smoothly, picture and sound out of sync").
        // It had been in the device profile for `PlaybackInfo` since 2026-08-15 — but
        // the app builds the playlist itself, and the server decides from its
        // query parts: without `MaxVideoBitDepth` it copied the
        // ten-bit H.264 into the chunking (`FFmpeg.Remux`, `-codec:v:0 copy`),
        // and the Apple TV decoded 1080p Hi10P in software. Only for this
        // reason — for HEVC at ten bits (HDR) the limit would be wrong, since
        // the hardware decodes that.
        if decision.reason == .videoNeedsSoftwareDecoder {
            query.append(URLQueryItem(name: "MaxVideoBitDepth", value: "8"))
        }

        // **The selected tracks, as the server's numbers.** Without them it packs
        // its default choice; with them exactly the requested track. The subtitle
        // arrives as a separate WebVTT track on the playlist (`SubtitleMethod=Hls`)
        // — for that the address has to point to `master.m3u8`, because only the
        // master playlist carries side tracks; see ``hlsPlaylistPath(for:itemID:)``.
        if let audio = decision.audioStreamIndex {
            query.append(URLQueryItem(name: "AudioStreamIndex", value: String(audio)))
        }
        // No `SubtitleMethod` in the address any more: the app draws subtitles
        // itself (``subtitleCues(for:index:)``) — the stream stays unaffected by it,
        // and a switch costs no rebuild.

        // The limit moves into the same list — the server transcodes down within the
        // chunking, and the engine does not notice the switch. Without a
        // set limit the default stands here, because without any number
        // real transcoding fails — see ``fallbackVideoBitrate``.
        query.append(
            URLQueryItem(
                name: "VideoBitrate",
                value: String(decision.maxBitrate ?? Self.fallbackVideoBitrate)
            )
        )
        if let width = decision.maxWidth {
            query.append(URLQueryItem(name: "MaxWidth", value: String(width)))
        }

        // **The display's brightness ranges belong in the address.**
        //
        // Without them the server copies Dolby Vision HEVC with the tag
        // `hvc1` — the Apple TV then reads the stream as ordinary HEVC, and
        // the embedded DV metadata shows through as brightness flashes
        // lasting milliseconds (on-device test 08/2026, profile 5 title). With
        // a declared DOVI capability it tags the same copy as `dvh1`,
        // and the device plays real Dolby Vision. Verified on the server:
        // same address, the only difference this parameter — once
        // `-tag:v:0 hvc1`, once `-tag:v:0 dvh1`, both times `copy`.
        //
        // Only for an HDR-capable display: without the declaration the previous
        // behavior stays, and an SDR device is not told anything it
        // cannot deliver.
        if decision.displaySupportsHDR {
            query.append(
                URLQueryItem(
                    name: "hevc-rangetype",
                    value: "SDR,HDR10,HLG,DOVI,DOVIWithHDR10"
                )
            )
        }
        return query
    }

    /// The cap on the frame rate when the viewer has not set one.
    ///
    /// **Without any number, real transcoding fails on the server — verified on our own
    /// catalog.** As long as it only copies, the parameter does not matter; only the
    /// home video from the DivX era forced it to really transcode, and its ffmpeg
    /// aborted immediately: without `VideoBitrate` Jellyfin starts the VAAPI encoder
    /// with `-rc_mode VBR -b:v 0`, the encoder refuses ("Bitrate must be set
    /// for VBR RC mode", exit code 234) — and on top of that the target width had collapsed to 416
    /// pixels, because the size choice also started from the zero. On the device this looked
    /// like "nothing arrives", without any error message
    /// from the server to the client.
    ///
    /// That is why a number is always in the address — the same default
    /// with which jellyfin-web asks on the home network. It is deliberately so high that
    /// it never becomes the reason to transcode anything down: what the server can
    /// copy it still copies, because every source in the catalog lies
    /// far below it.
    static let fallbackVideoBitrate = 120_000_000

    /// The address of an arbitrary movie against which throughput can be measured.
    ///
    /// **On a real title and not on an invented file.** Only then
    /// is the server's disk part of the picture — and that is what fluctuates here between 52 and 452
    /// Mbit/s, depending on whether a second reader happens to be active.
    public func probeStreamURL() async -> URL? {
        let filter = Core.ItemFilter(kinds: [.movie], sortBy: .dateAdded, ascending: false, limit: 1)
        guard let libraries = try? await libraries(),
            let library = libraries.first(where: { $0.kind == .movies }),
            let item = try? await items(in: library.id, filter: filter).first
        else { return nil }

        var components = URLComponents(
            url: credentials.serverURL.appending(path: "Videos/\(item.id)/stream"),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = [
            URLQueryItem(name: "static", value: "true"),
            URLQueryItem(name: "api_key", value: credentials.accessToken),
        ]
        return components?.url
    }

    /// Fetches everything once that the overviews need and puts it in the
    /// cache.
    ///
    /// **So that not every view makes its own fetch when it is opened
    /// for the first time.** Before, "Movies" loaded on entering, "Series" on entering, and
    /// both again as soon as the cache expired after two minutes — on
    /// a line where a request can stall for six seconds, that is every
    /// time a wait in front of an empty screen.
    ///
    /// Runs **sequentially** on launch and not concurrently: simultaneous fetches
    /// are exactly what this connection does not tolerate — in the report, under
    /// load three of twelve requests did not arrive at all.
    ///
    /// - Parameter delay: How long to wait before the first fetch.
    ///
    ///   **Home goes first.** It fires its fetches in the first
    ///   moments; if the prewarm started at the same time, both would fight over
    ///   the same line — and Home is the one someone is looking at.
    ///   Thanks to deduplication the wait is no loss anyway: what Home
    ///   has already requested, the prewarm finds as a running
    ///   or finished fetch and attaches to it.
    public func prewarm(delayedBy delay: Duration = .seconds(2)) async {
        try? await Task.sleep(for: delay)
        guard let libraries = try? await libraries() else { return }
        for library in libraries {
            // **Exactly the key that the views hit.** Previously the view's
            // sort order had to be guessed for this — and for
            // home videos that went wrong because they ask descending by date added.
            // Since the key consists only of library and kinds,
            // the sort order does not matter; `PrewarmTests` keeps holding the kinds
            // against the version in `Features`.
            let kinds = Self.itemKinds(for: library.kind)
            // Without kinds (music, live) no view asks — a fetch without
            // `IncludeItemTypes` would fetch the complete catalog there for nothing.
            guard !kinds.isEmpty else { continue }
            _ = try? await items(in: library.id, filter: Core.ItemFilter(kinds: kinds))
        }
        _ = try? await resumable(limit: 12)
    }
}

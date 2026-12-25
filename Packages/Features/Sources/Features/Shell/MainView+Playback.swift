import Combine
import Core
import DesignSystem
import Flows
import Household
import JellyfinKit
import MediaContainers
import ParentalControls
import Playback
import PlaylistKit
import PortalKit
import ProfileKit
import RatingsKit
import SwiftUI

/// Opening a title and starting playback.
extension MainView {

    /// Turns a title into a playback target and starts it.
    ///
    /// **This bridge was missing, and that is why the library played nothing although Live
    /// worked.** The path via the channel list delivers a finished ``PlaybackTarget``; a
    /// title from Jellyfin, by contrast, is only a ``MediaItem``. In between lie three steps
    /// that nobody took: choose the engine, request the address from the server, and
    /// assemble both into a target.
    ///
    /// The details about the file are the reason why this does not work in passing: without
    /// ``MediaSource``, ``PlaybackEngineSelector`` would know nothing about containers and
    /// tracks and would send an MKV file to the system player — black picture. If they do
    /// not come along in the list, the title is fetched completely once.
    /// - Parameter provider: The source that delivers title and address — the media
    ///   server by default; the IPTV library passes its own along. Everything used is part
    ///   of the contract of ``ContentSource``.
    func startPlayback(
        of item: MediaItem,
        fromStart: Bool = false,
        at fixedStart: TimeInterval? = nil,
        via provider: (any ContentSource)? = nil
    ) async {
        // **Without a source there is nothing to play.** The case arises only without a media
        // server and with a title that brings no source of its own — and such a title does not
        // exist then.
        guard let provider: any ContentSource = provider ?? source else { return }

        // **A press on "Play" needs an answer, and immediately** (AP5 · B1, expert walkthrough
        // 2026-08-24). Until the player appears, up to **two network round trips** lie in between —
        // the file details and the stream address —, and during that time nothing at all
        // happened on the screen. Whoever considers a press without effect presses again: the
        // walkthrough counts 13 of 54 selection presses that were repeated within two seconds.
        //
        // `defer` and not at the end: this function returns at nine places, and forgetting one
        // of them would leave the spinner standing — worse than none at all.
        isStartingPlayback = true
        // **By origin, not by the shape of the identifier** (2026-10-01). An Xtream identifier
        // also has three parts with `|` (`xtream|iptvhost.example|…#movie#…`) — `PortalItemID` accepted
        // it, and Laitkrutbai Gezougros showed "The CL-Server is fetching …".
        isStartingViaPortal = Origin.forItem(identifier: item.id) == .portals
        defer { isStartingPlayback = false }

        var full = item
        if full.source == nil {
            full = (try? await provider.item(id: item.id)) ?? item
        }
        guard var media = full.source else {
            // **The silent case** (viewer finding 2026-08-29: "selected videos do not open at all,
            // without an error message or the like").
            //
            // It ended exactly here: `Diagnostics.network` is a pure logger, the diagnostics never
            // saw this message, and nothing happened on the screen. A portal hands out file details
            // only for episodes and films (``BridgeReply/fileDetails(forItem:)``) — if the press
            // hits anything else, the viewer stood in front of a wall without a sign.
            Diagnostics.playbackProblem(
                "Not playable: “\(full.title)” carries no file details — "
                    + "kind \(full.kind), identifier \(full.id), source \(provider.displayName)",
                since: nil
            )
            playbackRefusal = AppLanguageSetting.text("player.noFile")
            return
        }

        // **Engine, delivery path, start tracks and start position from a single hand** (AP58
        // R4, ``Core/PlaybackPlan``). The preferences are read by
        // ``Core/PlaybackPlan/Preference/effective(interfaceLanguage:device:)`` from the person's
        // compartment; the start position follows
        // ``PlaybackProgress/startPoint(fixed:state:length:)`` — a fixed position beats the
        // saved state, "from the start" omits it. The phone does the same calculation.
        //
        // **As a closing step and not as a one-off expression** (AP3 · V3c): the decision hangs
        // on the container, and that may turn out wrong in a moment — then planning is done
        // again with the corrected source.
        let preference = PlaybackPlan.Preference.effective(interfaceLanguage: languages.currentCode)
        // **Only a media server chunks** — asked at the source itself, also through the filter
        // of a child profile (``Core/PlaybackPlan/Source/init(_:)``).
        let scheduleSource = PlaybackPlan.Source(provider)
        let title = full
        let plane: @MainActor (MediaSource) -> PlaybackPlan.Plan = { source in
            PlaybackPlan.build(
                title: title, media: source, source: scheduleSource, preference: preference,
                device: .thisDevice, reason: .start(fixed: fixedStart, fromStart: fromStart))
        }
        let plan = plane(media)
        let resumeAt = plan.startAt
        var decision = plan.decision

        // **Into the trace, not only into the system log** (on-device finding 2026-08-23):
        // `Diagnostics.network` is a pure logger — only `playbackProblem` creates an entry that
        // the viewer can submit. The diagnostics therefore never received this message. And the
        // `try?` compressed "access denied" and "response not understandable" into a single
        // meaningless sentence.
        var url: URL
        do {
            url = try await provider.streamURL(for: full.id, decision: decision)
        } catch {
            Diagnostics.playbackProblem(
                "No address for “\(full.title)”: \(provider.displayName) reports "
                    // `explain` instead of the raw error: for a provider title this is a `URLError` over
                    // the Xtream response, and that carries user and password in the query part.
                    + "\(Diagnostics.explain(error)) — identifier \(full.id), delivery path \(decision.delivery)",
                since: nil
            )
            // **And to the TV — but in its language** (AP5 · B6).
            //
            // ``Diagnostics/explain(_:)`` used to be here, and it writes for the trace: error codes,
            // and for a transport-security error an instruction to the developer ("Is
            // NSAllowsArbitraryLoads in the Info.plist …") — printed into the living room. The
            // viewer does not want the code but the direction: their network, the server or the
            // provider. The whole line is still in the trace, two lines further up.
            //
            // **Since G4 via ``DisruptionInterpretation`` and not directly via ``ErrorSummary``.** The
            // difference is the source: `ErrorSummary` knows only the error and therefore says
            // "network error" for every provider drop, while the situation is "the one allowed
            // connection is occupied". Where the interpretation knows nothing more precise than
            // "the network", `ErrorSummary` still applies — it distinguishes there between timeout,
            // name resolution and certificate, and that distinction should not be lost.
            playbackRefusal = AppLanguageSetting.message(
                DisruptionInterpretation.rejection(forItem: error, origin: Self.sourceKind(from: provider)))
            return
        }

        // **The container from the bytes, not from the name** (AP3 · V3c).
        //
        // The Xtream response names an extension, and that is a claim. If it is wrong, a
        // Matroska goes as `.mp4` into direct delivery — AVFoundation never opens it, and the
        // viewer sees a black picture for no reason. It is asked only where the answer can
        // change something (``ContainerProbe/isWorthwhile(claimed:hasMediaServer:)``), and a
        // failure of the probe changes nothing.
        // **No third connection against the one-connection account** (AP69): if the beginning
        // lies in the file-header store, it is read; otherwise the probe goes out with the
        // identifier the provider demands, and remembers the answer.
        if ContainerProbe.isWorthwhile(
            claimed: media.container, hasMediaServer: scheduleSource.isMediaServer),
            let measured = await ContainerProbe.read(
                url, start: HeadCache.shared.start(HeadCache.key(forItem: url)),
                headers: ["User-Agent": LiveRemuxSession.userAgent]),
            measured != media.container
        {
            Diagnostics.playbackProblem(
                "Container corrected: the provider says \(media.container), the bytes "
                    + "say \(measured) — the engine choice is decided again",
                since: nil)
            media.container = measured
            decision = plane(media).decision
            // The address once more: for a provider it is the same, for a path via the server it
            // depends on the delivery path — and the correction changes exactly that.
            if let corrected = try? await provider.streamURL(
                for: full.id, decision: decision)
            {
                url = corrected
            }
        }

        // **A dead end is stated and not played** (AP32, 2026-09-11).
        //
        // ``PlaybackDecision/isDeadEnd`` means: no media server, Apple's engine does not
        // know the container or the picture codec, and our own repackager does not take it.
        // Until here this went **unchanged** to the engine — it opened the file, showed nothing
        // and reported nothing. The choice knew all along and delivered anyway.
        //
        // **Before the player and not in it:** a player that opens just to show a refusal
        // immediately is a screen change for nothing — and the way back costs one more press.
        if decision.isDeadEnd {
            Diagnostics.playbackProblem(
                "No way for “\(full.title)”: container \(media.container), picture "
                    + "\(media.videoCodec ?? "?") — Apple's engine does not know it, the "
                    + "remuxer does not take it, and without a media server nobody "
                    + "transcodes it",
                since: nil)
            playbackRefusal = AppLanguageSetting.text("player.unplayableCodec")
            return
        }

        // **What is about to be played belongs in the trace** — independent of the source.
        // "Stream address" used to exist only for the media server; for the three provider
        // films of 2026-08-23 the whole diagnostics contained not a single address, no container,
        // no source. The comparison of why one played and the other did not therefore had to
        // be rebuilt from outside.
        Diagnostics.playbackStep(
            "Target “\(full.title)”: \(provider.displayName), container "
                + "\(media.container), remote host \(url.host ?? "?"), "
                + "delivery path \(decision.delivery), partial fetch from offset "
                + "\(provider.canStartAtOffset ? "yes" : "no")",
            since: nil
        )

        // The player inherits the title's source — rationale at the handoff in
        // ``PlayerScreen``.
        playingSource = provider
        playing = PlaybackTarget(
            itemID: full.id,
            title: full.title,
            subtitle: full.parentTitle,
            url: url,
            decision: decision,
            // **The player jumps by itself** (AP8): the server-side start point went away with the
            // VLC removal, and the switch "both together would jump twice" with it.
            startAt: resumeAt,
            duration: full.runtime,
            seriesID: full.seriesID,
            // For the track choice with chunked delivery: the player shows the tracks from this
            // metadata and makes a switch to the new request.
            media: media,
            chapters: full.chapters ?? [],
            // For engines that choose within the stream themselves (VLC, unchanged delivery): there
            // is no track number in the address, and the player applies the wish once after the
            // start.
            preferredAudioLanguage: plan.audioLanguage,
            preferredSubtitleLanguage: plan.subtitleLanguage
        )
    }

    func contentSource(forItem origin: Origin) -> (any ContentSource)? {
        switch origin {
        case .jellyfin: source
        case .provider: vodSource
        case .portals: portalSource
        }
    }

    /// The filter that the player receives for its own offers — see ``PlayerModel`` (finding 1
    /// of the check of 2026-09-25).
    ///
    /// **The state and not its rule from a moment ago:** the player lives beyond a profile
    /// switch (Picture-in-Picture), and a captured rule would then be that of the person
    /// before.
    var mayPlay: @MainActor (MediaItem) -> Bool {
        let lock = lock
        return { lock.rule.scope.opens($0) }
    }

    /// What falls on every change of the rule state, **except the path**: the
    /// Picture-in-Picture window and the channel catalog through which the player switches
    /// (check 2026-09-25, finding 2).
    ///
    /// Both survived a profile switch. The window kept playing the adult's film in the child
    /// profile and came back to full screen on a press; the catalog was the unfiltered one of
    /// the person before.
    func discardRunning() {
        PictureInPictureKeeper.shared.discard()
        liveChannels = []
    }

    /// The return from the Picture-in-Picture window — **only through the filter**
    /// (``ParentalControls/ChildScope/returnTarget(_:title:origin:channels:isVisible:)``);
    /// otherwise the window is discarded.
    func restore(_ target: PlaybackTarget) async {
        var title: MediaItem?
        if target.kind != .live, let identifier = target.itemID {
            let originSource: (any ContentSource)? = playingSource ?? source
            title = try? await originSource?.item(id: identifier)
        }
        let isAllowed = rule.scope.returnTarget(
            target, title: title, channels: liveChannels,
            isVisible: LivePreferences.load(from: ProfileStore.playback))
        guard isAllowed else {
            PictureInPictureKeeper.shared.discard()
            return
        }
        playing = target
    }

    /// - Parameter spieleAb: A start position — then the title **plays** instead of showing its
    ///   detail page (AP50, 2026-09-24).
    ///
    ///   **`nil` and `0` are not the same.** `nil` means "show the detail page" and is the path
    ///   of every press in the interface; `0` means "play from the start" and comes from
    ///   ``SecondScreen/Command/spieleTitel(identifier:origin:from:)``. Whoever taps "continue watching
    ///   on the TV" on the phone does not want to see a page.
    ///
    ///   **And that is why this path goes through ``open`` and not past it.** This method is the
    ///   only funnel into a detail page and the place of the last filter (G3); a second path
    ///   directly into the player would be a path **around the filter** — and a child could send
    ///   a locked title from the phone to the TV. The roadmap left both open; that is the reason
    ///   for this choice.
    /// A provider title from Favorites or Search: films and episodes play, a **series leads to
    /// its page at the provider**.
    ///
    /// On-device finding 2026-09-30. (diagnosis F-046): "Laitkrutbai Gezougros |TR" carries no file details —
    /// kind series. Both paths still followed the rule from before 2026-08-22, when provider titles
    /// had no detail page; a series, however, has no file. Since that day the VOD grid opens
    /// series on their page (``vodProviderArea(provider:)``), and this path is the same: the
    /// provider's place, the provider's source — otherwise the detail page would ask the media
    /// server for an identifier it has never seen.
    ///
    /// - Parameter bleibIn: The caller's own stack, if it can carry detail pages of other
    ///   origins (Search, see ``detailContentSource(forItem:area:)``) — then Back leads there again.
    ///   `nil` switches to the provider's area.
    func openProviderTitle(
        _ item: MediaItem, via vod: any ContentSource, stayIn location: Spot? = nil
    ) {
        if item.kind == .series,
            let list = XtreamVOD.Reference(itemID: item.id)?.playlistID
        {
            if let location {
                open(item, in: location, using: vod)
            } else {
                destination = .vodProvider(list)
                open(item, in: Spot(area: .vod, id: list), using: vod)
            }
            return
        }
        Task { await startPlayback(of: item, via: vod) }
    }

    func open(
        _ item: MediaItem, in location: Spot, using detailSource: (any ContentSource)? = nil,
        playFrom: TimeInterval? = nil, resume: Bool = false, toSeries: Bool = false
    ) {
        // **The only funnel into a detail page — and therefore the place for the last filter**
        // (G3). The filter from stage 2 filters lists; it does not filter paths. Whoever calls a
        // title through the Top Shelf mark, a deep link (`cinelounge://item/…`) or a remembered path
        // gets past every list — the title would be visible nowhere and yet openable.
        //
        // **Origin and scope belong in it** (counter-check AP45, B3) — the rationale is at
        // ``ParentalControls/ChildScope/opens(_:origin:)``.
        guard rule.scope.opens(item) else {
            lockedTitle = item
            return
        }
        if item.kind == .homeVideo {
            homeVideoChoice = item
            return
        }
        // **A start position means playing, and after the filter.** It stands up here so that it
        // overrides every branch below: for a title that plays on the press anyway (channel, flat
        // portal), the detour via the same decision would be the same path twice; for all others the
        // detail page is exactly what is not meant here.
        if let playFrom {
            let origin = Origin.forItem(identifier: item.id)
            Task {
                await startPlayback(
                    of: item, at: playFrom,
                    via: detailSource ?? contentSource(forItem: origin))
            }
            return
        }
        // **Continue Watching plays at the remembered position** (2026-10-01) — without a fixed
        // start position, so that the same decision applies as at the Resume button of the detail
        // page. Also after the filter.
        if resume {
            let origin = Origin.forItem(identifier: item.id)
            Task {
                await startPlayback(of: item, via: detailSource ?? contentSource(forItem: origin))
            }
            return
        }
        // **A channel plays on the press** (AP29, 2026-09-11). It has no detail page — no poster, no
        // cast, no episodes —, and what there is to say about it is on the tile. The same path as out
        // of Favorites.
        if item.kind == .channel {
            Task { await playChannel(item.id) }
            return
        }
        // **A flat portal plays on the press** (user request 2026-08-29: "videos from portals
        // without seasons should open directly without a detail view, since there is only one
        // source here anyway").
        //
        // The decision is made not by the portal's name but by its capability: whoever knows no
        // seasons has nothing that a detail page could show — one source, no episodes, no cast. What
        // is needed there anyway is in the grid's long press: remember favorite and reset progress.
        //
        // Folders and separator rows are excepted: a folder leads deeper, a separator row is no
        // target at all.
        //
        // **By the title's origin and not by the area** (2026-09-13). `location.area == .portals` stood
        // here, and that was right as long as portal titles stood only in the portal area. Since E77
        // Home shows all origins: a portal title from there got past this branch, ran into the detail
        // page with the **media server** as source — and it answered `animehub|…` with a fault. On the
        // device: "It is reachable but cannot answer this request right now."
        let origin = Origin.forItem(identifier: item.id)
        if origin == .portals,
            let portalSource,
            let identifier = PortalItemID(item.id),
            item.kind != .folder, item.kind != .separator
        {
            Task {
                // **The capability lies with the actor**, hence here and not up in the condition: a
                // synchronous grab at it is a break of concurrency that Swift lets through today with a
                // warning and tomorrow no longer.
                if await portalSource.supportsSeasons(portal: identifier.portal) {
                    continueOpening(item, in: location, using: portalSource)
                } else {
                    await startPlayback(of: item, via: portalSource)
                }
            }
            return
        }

        // **And the detail page asks the source of the origin** if the caller passes none — otherwise
        // the default would apply at the destination, the media server.
        continueOpening(
            item, in: location, using: detailSource ?? contentSource(forItem: origin), toSeries: toSeries)
    }

    /// Play a channel from Home.
    ///
    /// **The catalog comes from the store and is passed along** so that the player can keep
    /// switching from it — just as from the Live area and from Favorites. Without it the channel
    /// from Home would be a one-off, and the up/down button in the player would do nothing.
    ///
    /// **And it asks the filter itself** (counter-check AP45, B3 and M4): the remote calls it
    /// directly, not via ``open(_:in:using:playFrom:)``. See
    /// ``ParentalControls/ChildScope/isPlaying(_:isVisible:)``.
    func playChannel(_ identifier: String) async {
        guard let liveLibrary else { return }
        let catalog = await liveLibrary.downloadedChannels()
        let preferences = LivePreferences.load(from: ProfileStore.playback)
        // **Channel and neighbours from one calculation** (AP52) — see
        // ``ParentalControls/ChildScope/channelSelection(_:from:isVisible:)``.
        guard
            let choice = rule.scope.channelSelection(identifier, from: catalog, isVisible: preferences)
        else {
            Diagnostics.playbackStep("Channel \(identifier) locked or unknown", since: nil)
            return
        }
        let channel = choice.channel

        liveChannels = choice.nachbarn
        // A channel has no content source — see the Favorites spot.
        playingSource = nil
        playing = LiveModel.target(for: channel)
        Self.rememberChannel(channel)
    }

    /// Put the entry on the navigation path — and redirect an episode to its series beforehand.
    ///
    /// **An episode leads to its series** (user finding 2026-08-12: "from Home you don't see the
    /// episodes, only Continue Watching").
    ///
    /// The card in the "Continue Watching" shelf carries the series title, the series' image and
    /// "Season 1, Episode 64" — and opened the detail page of the **episode**. That has neither
    /// seasons nor episodes nor the series' cast: one landed on a page with a single button and
    /// reached the rest of the series only by the detour Library → Series → title.
    ///
    /// The intermediate step costs nothing noticeable: the series sits in the source's cache since
    /// Home loaded it. And where it does fail, it stays with the episode — a page that shows
    /// something is better than one that does not open at all.
    func continueOpening(
        _ item: MediaItem, in location: Spot, using detailSource: (any ContentSource)?,
        toSeries: Bool = false
    ) {
        // **"Details" from Continue Watching looks for the series where it is not attached**
        // (2026-10-01): the provider lists Laitkrutbai Gezougros as a film "5.Bölüm", and the page showed only
        // this one episode. If the source finds no series, it stays with the title's page — as
        // before.
        if toSeries, item.seriesID == nil, item.kind == .movie || item.kind == .episode,
            let originSource = detailSource ?? source
        {
            Task {
                if let seriesItem = await originSource.seriesReference(zu: item),
                    let showItem = try? await originSource.item(id: seriesItem)
                {
                    paths[location, default: []].append(showItem)
                } else {
                    paths[location, default: []].append(item)
                }
            }
            return
        }
        if item.kind == .episode, let seriesID = item.seriesID {
            Task {
                let series = try? await (detailSource ?? source)?.item(id: seriesID)
                paths[location, default: []].append(series ?? item)
            }
            return
        }
        paths[location, default: []].append(item)
    }

    /// Whom the detail page of an entry asks — **the source of its origin**, if the area brings
    /// none of its own.
    ///
    /// An area's path carries only `MediaItem` (``paths``), no source; the detail page therefore
    /// got the source of the **area**, and for Home and Search that is the media server. Both show
    /// all origins since AP29, and ``Origin/forItem(identifier:)`` reads them off the identifier — at
    /// the same spot that ``open(_:in:using:)`` uses. **Without credentials the default stays:** a
    /// title of an origin whose source is missing right now cannot be opened, and the fault page
    /// says so more honestly than an empty screen.
    func detailContentSource(
        forItem item: MediaItem, area detailSource: (any ContentSource)?
    ) -> any ContentSource {
        detailSource ?? contentSource(forItem: Origin.forItem(identifier: item.id)) ?? source
            ?? aggregateSource
    }
}

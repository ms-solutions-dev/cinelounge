import Combine
import Core
import DesignSystem
import Flows
import Household
import JellyfinKit
import ParentalControls
import Playback
import PlaylistKit
import PortalKit
import ProfileKit
import RatingsKit
import SwiftUI

/// What runs once when the shell appears.
extension MainView {

    /// The sync behind the sidebar entry: discard the stores and refill them right away.
    /// Discarding alone would be done in the blink of an eye — the viewer would see only a
    /// twitch and not know whether anything happened. Only with the refetch is the pulse
    /// an honest indicator: it stays on as long as work is really going on. The open views
    /// reload by themselves through the change stream, the images through the prewarm loop
    /// in the start `task`.
    /// Refresh — **everything that is currently set up**, not only the media server.
    ///
    /// **Viewer finding 2026-08-28:** "Currently Refresh is exclusively Jellyfin only. If I
    /// have an active channel list, it should refresh it directly too … or the portals as
    /// well, maybe I have hidden some in the meantime."
    ///
    /// The button dates from the time when there was only one source. Three have been
    /// added since, and each has its own memory — whoever does not take them along leaves
    /// the viewer guessing what the button actually does.
    ///
    /// The four run **side by side** and not one after another: the channel catalog is the
    /// slowest of them, and a refresh that waits for it before touching the portals feels
    /// like a hang. What fails, fails on its own — a provider that is not answering right
    /// now must not take the others down.
    func syncNow() {
        guard !isSyncing else { return }
        isSyncing = true
        let jellyfin = source
        let channelLibrary = liveLibrary
        Task {
            async let fromJellyfin: Void = {
                // Without a media server there is nothing to sync — the channel list below still
                // syncs.
                guard let jellyfin else { return }
                await jellyfin.forgetCachedLists()
                await jellyfin.prewarm()
            }()

            // The channel catalog is **forcibly** refetched — otherwise it would come back from
            // the cache and the button would do nothing there.
            //
            // **And the TV guide along with it** (E1 of the sports concept). Until 2026-08-29.
            // `syncGuide()` had exactly one trigger in the whole project: the button of a SINGLE
            // channel list under Settings. The general refresher fetched channels and portals,
            // but never the programme — and the schedule lives on that alone. One after another
            // and not side by side: the guide needs the channels that the preceding step
            // fetches.
            async let fromLists: Void = {
                guard let channelLibrary else { return }
                _ = await channelLibrary.load(forceReload: true)
                _ = await channelLibrary.syncGuide()
            }()

            _ = await (fromJellyfin, fromLists)

            // After that the sidebar labels — both from the catalog that was just fetched,
            // without a second request. And the portals: in the workshop one may have been
            // switched on or off while the app was running.
            await loadLiveGroups()
            await loadPortals()
            isSyncing = false
        }
    }

    /// **What happens once at startup** — as a method and not as a body in the tree.
    ///
    /// **The compiler could no longer get through** (2026-09-11, AP29): with the optional
    /// media server this body grew by a few `if let`, and the tvOS build aborted with
    /// "unable to type-check this expression in reasonable time" — at a line that had
    /// nothing to do with it. A view tree is **one** expression; what is in it is checked
    /// as a whole. A method is checked on its own.
    ///
    /// **"Who's watching?" once per program run** (shell check H3, 2026-09-27):
    /// `.id(languageDeferral…)` rebuilds this view after choosing a profile with a different
    /// language, and `onStart` then ran a second time — curtain included. Hence
    /// ``Flows/ProfilePicker/asksNow(_:protectionActive:)``, the same rule as on the
    /// phone.
    func onStart() async {
        // **"Who's watching?" comes before the library if nobody is determined** (AP45,
        // 2026-09-23). When that is the case is calculated by ``ProfileKit/StartCurtain`` — and
        // the expensive side of this decision is the false yes: a TV set to "start
        // automatically as family" should never see the question again.
        //
        // **If parental controls apply, the curtain does not come** — the same rule as at
        // ``AccountSwitcher/route(parentalControlsApply:)`` and for the same reason: a child that
        // saw the circles would see an invitation. The way out then leads through the door
        // with PIN in Settings.
        //
        // **Only after the intro** (AP51): the full screen would otherwise lie over the clip,
        // and in a multi-profile household nobody would see a frame of it. Rationale at
        // ``DrawReadiness``.
        let gate = profile.launchGate
        let book = profile.administration.activeAndCount
        let asksByRule = ProfilePicker.asksNow(gate, protectionActive: rule.applies)
        let asksForLack = ProfilePicker.asksWithoutActive(
            active: book.active, profiles: book.count, protectionActive: rule.applies)
        // **One line per start** (finding 2026-11-09): which profile is active, and why the
        // question comes or not — the protocol of that evening could not say it.
        Diagnostics.step(
            "Start: profile \(book.active?.rawValue.prefix(8) ?? "none") of \(book.count), gate \(gate), protection \(rule.applies), asks \(asksByRule || asksForLack)",
            since: nil, area: "Anmeldung")
        if asksByRule || asksForLack {
            DrawReadiness.shared.afterIntro { showsAccountSwitcher = true }
        }
        // **The remote listens from startup and not only in the player** (AP8). A phone that
        // presses "continue watching on the TV" meets exactly then a TV that plays
        // **nothing** — and in the first version nobody was listening there.
        RemoteControl.shared.start()
        // **The network guard listens from startup** (AP25, 2026-09-11). It answers the one
        // question that comes before any interpretation of faults: is this device on the
        // network at all? Without it, a TV without a network cable reported "No answer from
        // the media server" — and one looked at the wrong device.
        NetworkWatch.shared.start()
        // **"Continue watching on the TV" — the Jellyfin branch** (AP24, 2026-09-11).
        // ``RemoteControl/openTitle`` had **zero** call sites; the command arrived, found no
        // path and was explicitly rejected ("no way to open a title"). Honestly rejected — but
        // rejected nonetheless.
        //
        // **The same path as `cinelounge://item/<identifier>`** a few lines further up: fetch
        // completely once, then open through the same branching point. Two paths to a detail
        // page drift apart sooner or later — and home videos would get their popup on one and
        // not on the other.
        //
        // **Only `jellyfin`, and that is deliberate.** The origin is
        // `Catalog.Origin.rawValue` from the phone. Portals and provider catalogs need a
        // different resolution and a **start position** that ``open(_:in:using:)`` does not
        // take at all — that touches the same funnel as AP29 and is documented there. What is
        // not handled here continues to fall into the honest rejection and not into "the
        // closest match".
        RemoteControl.shared.openTitle = { identifier, origin, startPosition in
            // **A channel plays, it has no detail page** (AP29). The path for it has existed since
            // 2026-09-11 and was just not called here — "Open channel on the TV" fell into the
            // rejection although everything was there for it.
            if origin == "senderliste" {
                Task { await playChannel(identifier) }
                return
            }
            // **The downloads are on the phone and nowhere else.** A downloaded file lies in its
            // sandbox; the TV cannot reach it, and "the closest match" — fetching the same title
            // over the network — would be something different from what someone tapped.
            if origin == "vorrat" {
                Diagnostics.playbackStep(
                    "Remote: downloads are on the phone, not on the TV",
                    since: nil)
                return
            }
            // **The identifier states the origin itself** (``Origin/forItem(identifier:)``):
            // `animehub|…` is a portal, an Xtream identifier a provider catalog, everything else
            // the media server. Translating the phone's string alongside would be a second truth
            // about the same question.
            let source = contentSource(forItem: Origin.forItem(identifier: identifier))
            guard let source else {
                Diagnostics.playbackStep(
                    "Remote: no source for origin \(origin)", since: nil)
                return
            }
            Task {
                // **No silent return** (AP25): the command has arrived, and if the title cannot be
                // fetched — an identifier from an old list, a server that is not answering right now
                // —, that is the information missing in the report. Before, a `return` without a word
                // stood here.
                guard let item = try? await source.item(id: identifier) else {
                    Diagnostics.playbackProblem(
                        "Remote: title \(identifier) cannot be fetched from \(origin)",
                        since: nil)
                    return
                }
                destination = .media
                // **With a start position it plays, without it shows the page** — both through the same
                // funnel so that the filter takes effect.
                open(item, in: .media, using: source, playFrom: startPosition)
            }
        }
        // **The profile switch has to reach the list catalog** (AP42, 2026-09-21): the
        // favorites live in the person's ledger, the catalog holds them in memory. Linked here
        // and not in the construction of the two holders — a `@StateObject` knows its
        // neighbour only once the view is standing.
        profile.listen = playlistStore
        // Right here and not only on unfolding — see ``loadPortals()``.
        await loadPortals()
        restoreVODCategories()
        // Measure the line once per start — delayed, so that the measurement does not fight
        // the startup downloads for bandwidth. The result feeds the automatic quality choice;
        // when a measurement may have a say at all is documented at ``ThroughputMemory``.
        Task.detached(priority: .utility) { [source] in
            // **What is measured is the line to the media server.** Without it there is nothing to
            // measure — the quality choice is then made by the provider, and its streams carry
            // their bitrate themselves.
            guard let source else { return }
            try? await Task.sleep(for: .seconds(8))
            let result = await ConnectionProbe(source: source).run()
            if let throughput = result.throughput {
                ThroughputMemory.save(mbps: throughput, to: SecureStore())
            }
        }
        // **`await loadLiveGroups()` used to be here, and that was the most expensive call of
        // the whole app.** At the Xtream provider it fetches the complete channel list — 5389
        // entries — and ran at every start simultaneously with Home. Over the TV's line this
        // choked the requests to the media server in the same house: the diagnostic report
        // shows a timeout on `Items/Resume` twice in a row, while requests to the internet
        // kept running — with a server that answers from another computer in 40 milliseconds.
        //
        // The list is needed when someone opens the sidebar. From there it is now requested,
        // see ``AppSidebar/onFirstExpansion``.
        if let key = SecureStore().omdbAPIKey() {
            ratingsClient = OMDbClient(apiKey: key, store: SecureStore())
        }
        // **The credentials may come from the environment for check runs too**, like the start
        // area (see ``media``). Without that it cannot be told apart on the simulator whether
        // the career does not open or whether it does not exist for lack of credentials —
        // both look the same: you press, and nothing happens. Exactly this question triggered
        // a false alarm on 2026-08-12.
        //
        //     SIMCTL_CHILD_CINELOUNGE_TMDB=<schlüssel> ./scripts/run.sh
        // **With the type spelled out**, and that is not a cosmetic flaw: without it the
        // compiler needed "unreasonable time" for this expression and aborted as soon as the
        // body of this task grew further.
        let fromStore: String? = SecureStore().tmdbAPIKey()
        let fromEnvironment: String? = ProcessInfo.processInfo.environment["CINELOUNGE_TMDB"]
        let tmdbKey: String? = fromStore ?? fromEnvironment
        if let key = tmdbKey, !key.isEmpty {
            // With the language of the interface: a Turkish viewer expects Turkish film titles,
            // and the film database can deliver them.
            filmographyClient = TMDbClient(
                apiKey: key, language: languages.currentCode, store: SecureStore())
        }

        // **Fetch everything once at startup, then nothing more.**
        //
        // Before, every view loaded by itself on first entry, and once more after two
        // minutes. On this line every request means: up to six seconds in front of an empty
        // screen. Now everything is there after startup, the cache holds for an hour, and
        // whoever has added something new presses "Sync now" in Settings.
        //
        // One after another and not concurrently — simultaneous requests are exactly what
        // this connection cannot take. The store lets Home go first anyway (see its
        // `delayedBy` parameter), and at the end the first posters of every library go into
        // the image store — rationale at ``StartupPrefetch``.
        if let sourceItem = source {
            await sourceItem.prewarm()
            await StartupPrefetch.warmPosters(from: sourceItem)
            await StartupPrefetch.warmResumableStills(from: sourceItem)
        }

        // And the channels from the store — **from disk, not from the network**: afterwards
        // the Live area is there immediately on first entry. At the end, so that the Home
        // posters go first.
        await liveLibrary?.warmFromStore()
        await warmLiveLogos()

        // **What the sync brings in later is warmed along** (finding of the test days: Flaihuski Freipri
        // Taspreis arrived anew through the background sync, and every image popped in only when
        // looked at). The source reports every silent list exchange — on each report the first
        // posters per library and the Continue Watching cards are laid in afterwards. What is
        // already in the image store the store skips; only what is really new is fetched.
        // **Without a media server there is no silent list exchange** — the channel list
        // reports its own through ``LiveLibrary``, and the Live area listens there itself.
        guard let sourceItem = source else { return }
        for await _ in await sourceItem.listChanges() {
            await StartupPrefetch.warmPosters(from: sourceItem)
            await StartupPrefetch.warmResumableStills(from: sourceItem)
        }
    }

    /// Whether a target means a **provider** and not merely a group.
    ///
    /// The difference decides who remembers what: a provider is a view of its own
    /// (``LiveView`` carries its identifier as identity), a group only a filter within it —
    /// and that one is kept by the area itself.
    static func isProviderDestination(_ destination: AppSidebar.Destination) -> Bool {
        switch destination {
        case .liveProvider, .liveProviderGroup: true
        default: false
        }
    }

    /// Reads the remembered Live group back — checked against the catalog, if it is
    /// already loaded. A group that no longer exists should not lead into an empty area;
    /// before the first load the jump is risked, since the view loads by itself anyway.
    func storedLiveDestination() -> AppSidebar.Destination? {
        guard let raw = try? SecureStore().value(for: Self.lastLiveKey) else { return nil }
        let parts = raw.split(separator: "|", omittingEmptySubsequences: false).map(String.init)

        switch parts.first {
        case "group" where parts.count == 2:
            guard liveGroups.isEmpty || liveGroups.contains(parts[1]) else { return nil }
            return .liveGroup(parts[1])
        case "provider" where parts.count == 2:
            guard liveProviders.isEmpty || liveProviders.contains(where: { $0.id == parts[1] })
            else { return nil }
            return .liveProvider(parts[1])
        case "providerGroup" where parts.count == 3:
            if let provider = liveProviders.first(where: { $0.id == parts[1] }) {
                guard provider.groups.contains(parts[2]) else { return nil }
            } else if !liveProviders.isEmpty {
                return nil
            }
            return .liveProviderGroup(provider: parts[1], group: parts[2])
        default:
            return nil
        }
    }

    /// Puts the channel logos of the last visited group into the image store.
    ///
    /// **The same reasoning as for the Home posters:** whoever opens the Live area lands,
    /// thanks to the group memory, in their last group — so its logos are predictable.
    /// Fetching them only when drawing means the list appears and then fills with images
    /// from top to bottom.
    ///
    /// **Only this one group.** Preloading all 5389 logos would be the Home mistake in green:
    /// a lot of network for images nobody looks at.
    func warmLiveLogos() async {
        guard let liveLibrary else { return }
        let result = await liveLibrary.load()

        let group: LiveLibrary.Group? =
            switch destination {
            case .liveGroup(let name): result.groups.first { $0.name == name }
            case .liveProviderGroup(_, let name): result.groups.first { $0.name == name }
            default: result.groups.first
            }
        guard let group else { return }

        let urls = group.channels.prefix(24).compactMap(\.logoURL)
        guard !urls.isEmpty else { return }
        // **The same size and the same margin as the row** (AP7 · L4): 120×120 with the
        // default margin stood here, the row draws 78×50 without — two keys, two entries, and
        // the preload warmed nothing.
        await ImageCache.shared.prefetch(
            Array(urls),
            decodeLimit: ImageSizing.decodeLimit(points: ChannelRow.logoSize, headroom: 1)
        )
    }
}

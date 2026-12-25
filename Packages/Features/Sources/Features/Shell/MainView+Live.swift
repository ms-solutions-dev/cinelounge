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

/// Live TV: groups, the jump to the last channel, the way into the player.
extension MainView {

    /// Leads into the Live area and keeps the catalog ready for it.
    ///
    /// **A startup that was taken back again** (2026-08-11): for a short time, a press on
    /// "Live" opened playback directly. The idea was right — channels, groups and
    /// programme are reachable in the player —, but it took more from the overview than
    /// it gave: search across all channels, marking favorites and the programme overview
    /// live there.
    func openLive(provider: String?) {
        let library = liveLibrary ?? LiveLibrary(store: playlistStore)
        let rule = rule
        Task {
            let result = await library.load()
            let preferences = LivePreferences.load(from: ProfileStore.playback)
            // **First the child's filter** (AP52), then the preferences — see
            // ``ParentalControls/ChildScope/channels(_:)``.
            let stock = rule.scope.channels(result.channels).filter { channel in
                guard !channel.isSectionMarker else { return false }
                guard provider == nil || channel.playlistID == provider else { return false }
                return preferences.allows(group: channel.group, isAdult: channel.isAdult)
            }
            liveChannels = stock
            destination = provider.map { .liveProvider($0) } ?? .live
        }
    }

    func loadLiveGroups() async {
        guard let liveLibrary else { return }
        let result = await liveLibrary.load()
        // Only the names: the sidebar shows labels, not channels. Carrying the whole groups
        // along would mean holding the catalog a second time. In the viewer's order (Settings
        // → Live) — the sidebar must show the same sequence as the area itself.
        let livePreferences = LivePreferences.load(from: ProfileStore.playback)
        liveGroups = livePreferences.ordered(result.groups.map(\.name))
        // And per list individually, for the provider level — calculated from the same
        // catalog, no second request.
        liveProviders = await liveLibrary.providerGroups().map {
            AppSidebar.LiveProvider(
                id: $0.id, name: $0.name, groups: livePreferences.ordered($0.groups))
        }
        // The categories come from the VOD source itself — with identifiers, not only names:
        // "Action" exists twice at two providers.
        if let vodSource {
            let categories = (try? await vodSource.libraries()) ?? []
            vodLibraries = categories
            vodCategories = categories.map {
                AppSidebar.VODCategory(id: $0.id, name: $0.name)
            }
            if !categories.isEmpty,
                let data = try? JSONEncoder().encode(categories),
                let json = String(data: data, encoding: .utf8)
            {
                try? SecureStore().set(json, for: Self.vodLibrariesKey)
            }
            // The snapshot for the next start: without it the "Movies & Series" entry would be
            // missing after every restart until the categories had been loaded once — and the
            // group memory would seem forgotten, although there was merely no entry to press
            // (user finding 2026-08-08).
            if !vodCategories.isEmpty,
                let data = try? JSONEncoder().encode(vodCategories),
                let json = String(data: data, encoding: .utf8)
            {
                try? SecureStore().set(json, for: Self.vodCategoriesKey)
            }
        }
    }

    /// The target for the neighbouring channel, measured against the one currently playing.
    ///
    /// At the end of the list it continues at the front. A stop would not be recognisable on a
    /// remote — one keeps pressing and takes the app to have hung.
    /// The channel that is playing right now.
    ///
    /// Via the address and not via an identifier: a playback target deliberately carries none
    /// for a channel — there is nothing to remember. The address is unique, it is the stream
    /// itself.
    var playingChannel: Channel? {
        guard let playing else { return nil }
        return liveChannels.first { $0.plays(playing.url) }
    }

    /// Channel and programme for the overlays in the player.
    ///
    /// The programme is asked only when the overlay appears and never in advance: at a
    /// provider with one allowed connection, every request is one that is missing elsewhere.
    var livePlayerContext: LivePlayerContext {
        let library = liveLibrary ?? LiveLibrary(store: playlistStore)
        let rule = rule
        return LivePlayerContext(
            channels: { liveChannels },
            // **The net under the overlay**: if the catalog is empty, it fetches it itself instead of
            // standing there empty. See ``LivePlayerContext/allChannels``.
            // **Filtered, as in the Live area** (viewer finding 2026-08-29: "when I have a channel open
            // myself and navigate to the group, I still see all groups there"). The catalog passed
            // along had long been filtered; this one never was — and the overlay's group list is
            // derived from exactly it.
            // **And through the child's filter** (AP52): the overlay's group list is a way into every
            // group of the catalog.
            allChannels: {
                LivePreferences.load(from: ProfileStore.playback).isVisible(
                    rule.scope.channels(await library.load().channels))
            },
            guide: { channel in await library.programmes(for: channel) },
            target: { LiveModel.target(for: $0) },
            // **The catalog travels with the choice.** See ``LivePlayerContext/adopt`` — without it,
            // the group the player was opened with applies until it is left.
            adopt: { liveChannels = $0 },
            // **And the memory travels with the channel.** The catalog here already stands in its new
            // version: `adopt` runs before the switch, the memory after it.
            remember: { address in
                if let channel = LiveMemory.remember(
                    playing: address, in: liveChannels, ledger: FileStore())
                {
                    // **Only after a dwell time** (``ChannelDwell``) — otherwise zapping fills "Continue
                    // Watching" with every channel that ran for two seconds.
                    ChannelDwell.memorize(channel.channelName, stillRunning: { playing != nil })
                }
            }
        )
    }

    /// - Parameter from: The address of the channel that is playing **right now**.
    ///
    ///   Comes from the player and not from ``playing``: this state carries the channel the
    ///   playback was opened with and stays put on a switch — that takes place in the player.
    ///   Calculated against it, one got a step along and after that always to the same
    ///   neighbour.
    func neighbourChannel(from url: URL, offset: Int) -> PlaybackTarget? {
        guard !liveChannels.isEmpty else { return nil }
        // Via ``Channel/plays(_:)``: the raw fallback rewrites the address, and an equality test
        // then no longer found the starting point — Up and Down thereupon did nothing at all
        // (viewer finding 2026-08-08).
        guard let current = liveChannels.firstIndex(where: { $0.plays(url) })
        else { return nil }

        let count = liveChannels.count
        let next = liveChannels[((current + offset) % count + count) % count]
        // **Remembering no longer happens here** (2026-09-02). "Switching through in the player counts
        // too" was right — only the channel choice in the overlay counted just the same, and it
        // never passed through here. Both run through the same target; remembering therefore
        // happens where the target changes (``LivePlayerContext/remember``).
        return LiveModel.target(for: next)
    }

    /// - Parameter provider: Limits the area to ONE stored list — the provider level of the
    ///   sidebar. `nil` means as before: all lists together.
    /// What appears on entering "Live" — the area or nothing.
    ///
    /// **The reason for this switch is a flash** (viewer finding 2026-08-29: "the overview area is
    /// visible for a few milliseconds before Live opens"). Before, the view drew the area and
    /// only afterwards jumped — the jump needs the channel catalog, and that is being loaded.
    /// So the area stood there as long as the loading took.
    ///
    /// **It is now decided beforehand and without loading.** Both pieces of information needed
    /// for that are in the store compartment and cost nothing: the switch and the identifier of
    /// the channel seen last. Only when both speak for the jump is the area not drawn at all.
    ///
    /// What appears instead is the same calm loading surface as on the first switch to
    /// "Movies" — base colour and a spinner. It stands only until the catalog is there;
    /// afterwards the player lies over it.
    @ViewBuilder
    func liveEntry(provider: String?) -> some View {
        if jumpsDirectly(provider: provider) {
            ZStack {
                ColorRole.reason.color.ignoresSafeArea()
                LoadingBand()
            }
            // Without an anchor the content area would at this moment hand the focus to the sidebar —
            // the same trap as when loading the library, and here it would look like "the bar pops
            // open".
            .focusAnchor("live-einstieg", focus: $shellFocus)
            .task(id: destination) {
                await jumpToLastChannel(provider: provider, group: nil)
            }
            .onExitCommand { sidebarFocus = .live }
        } else {
            liveArea(provider: provider, group: nil)
        }
    }

    /// Whether "Live" leads directly into the channel seen last.
    ///
    /// Both questions without network and without catalog: the switch and the remembered
    /// identifier. If none is remembered — first start —, the area applies; a jump into nothing
    /// would be worse than an intermediate picture.
    ///
    /// ``liveJumpFailures`` catches the case that the remembered channel is gone: without it the
    /// view would show the spinner forever, because the jump silently does nothing.
    func jumpsDirectly(provider: String?) -> Bool {
        Self.jumpsDirectly(
            failed: liveJumpFailures.contains(provider ?? ""),
            jumped: liveJumpsDone.contains(provider ?? ""),
            isPlaying: playing != nil,
            overview: LivePreferences.load(from: ProfileStore.playback).showsBrowseArea,
            remembered: LiveMemory.lastChannel(of: provider, ledger: FileStore()) != nil)
    }

    /// The rule behind it — as a pure calculation, so that it is tested.
    ///
    /// **The reason for `isPlaying` is a sound that nobody ordered** (viewer finding 2026-09-02: "if
    /// I have the preview area off but the preview video on, I open the last seen channel
    /// directly with 'Live' — but in the background the video from the Live preview plays
    /// alongside").
    ///
    /// They were right, and the cause lies in the order of this rule: the note "jumped" is set
    /// **after** the jump has taken place. In the same frame build the answer was therefore
    /// "do not jump" — and the view built the overview area, under the player, where nobody
    /// sees it. It loaded the catalog, put the focus on the first channel and started its
    /// preview after four seconds. A second stream, a second sound, and at a provider with one
    /// allowed connection in the worst case the reason why the channel one wanted to watch
    /// stops.
    ///
    /// As long as a channel is playing that was jumped into from here, the loading surface
    /// stands and not the area. Whoever leaves the player gets it — that is the way back, and
    /// it remains.
    ///
    /// **Only for the jump case.** If the overview area is switched on, it stays standing,
    /// also while playing: it gave up its preview itself on opening (``LiveView/play(_:)``),
    /// and tearing it down under the player would cost scroll position, focus and group.
    ///
    /// **The rule has lived in ``Flows/LiveEntry`` since 2026-09-26** (C14) — the phone
    /// asks the same.
    static func jumpsDirectly(
        failed: Bool, jumped: Bool, isPlaying: Bool, overview: Bool, remembered: Bool
    ) -> Bool {
        LiveEntry.jumpsDirectly(
            failed: failed, jumped: jumped, isPlaying: isPlaying,
            overview: overview, remembered: remembered)
    }

    /// On entering "Live", straight into the channel seen last.
    ///
    /// **The overview area is off by default** (user request 2026-08-29: "the preview area is only
    /// needed for channel search etc. … but not everyone needs it"). Exactly that had stood in
    /// the description of ``LiveMemory`` since it was built — only the memory was never read:
    /// `remember` stands at four places, `lastChannel` and `opening` at not a single one. The
    /// app had remembered the channel all along, it just never went there.
    ///
    /// Three cases lead into the area anyway, and all three on purpose: the switch is on,
    /// there is no channel (first start, empty list), or a **group** was chosen — whoever
    /// selects a group in the bar wants to see it and not skip it.
    func jumpToLastChannel(provider: String?, group: String?) async {
        guard group == nil, playing == nil else { return }

        let library = liveLibrary ?? LiveLibrary(store: playlistStore)
        let preferences = LivePreferences.load(from: ProfileStore.playback)
        // It says how long the catalog takes — a spinner that does not end otherwise leaves no
        // trace (F-041).
        let startedAt = Date()
        Diagnostics.verbose("Live entry: jump to the last channel, catalog is being fetched")
        let catalog = preferences.isVisible(
            rule.scope.channels(await library.load().channels))
        Diagnostics.verbose(
            "Live entry: catalog there, \(catalog.count) channels after "
                + "\(Int(Date().timeIntervalSince(startedAt) * 1000)) ms")
        let selection = provider.map { id in catalog.filter { $0.playlistID == id } } ?? catalog

        guard
            let opened = LiveMemory.opening(
                selection, remembered: LiveMemory.lastChannel(of: provider, ledger: FileStore()))
        else {
            // Nothing to open: the area takes over, instead of a spinner staying on.
            liveJumpFailures.insert(provider ?? "")
            return
        }

        // The catalog travels along: without it the player would have no neighbours for the arrow
        // keys — the same move as at ``LivePlayerContext/adopt``.
        liveChannels = selection
        playingSource = nil
        playing = LiveModel.target(for: opened)
        Self.rememberChannel(opened)
        // Once per target change. Whoever leaves the channel sees the overview area — not the
        // channel again and not a spinner.
        liveJumpsDone.insert(provider ?? "")
    }

    func liveArea(provider: String? = nil, group: String?) -> some View {
        let library = liveLibrary ?? LiveLibrary(store: playlistStore)
        let rule = rule

        return LiveView(
            model: LiveModel(
                preferences: LivePreferences.load(from: ProfileStore.playback),
                stock: {
                    let result = await library.load()
                    // **The child's filter first** (AP52) — here for the same reason and not in the model like
                    // the provider filter below: for the model it is simply a smaller catalog.
                    let catalog = rule.scope.channels(result.channels)
                    // The filter sits here and not in the model: for the model a provider area is simply a
                    // smaller catalog.
                    let channels = provider.map { id in
                        catalog.filter { $0.playlistID == id }
                    }
                    return LiveModel.Stock(
                        channels: channels ?? catalog,
                        failures: result.issues.map {
                            LiveModel.Failure(
                                id: $0.playlistID,
                                name: $0.playlistName,
                                messageKey: $0.messageKey
                            )
                        }
                    )
                },
                guide: { channel in
                    await library.programmes(for: channel)
                },
                // The programme of all visible channels at once — from the store, without network
                // (roadmap P8.2).
                storedGuides: { channels in
                    await library.storedProgrammes(for: channels)
                },
                setFavorite: { channel, isFavorite in
                    playlistStore.setFavorite(isFavorite, for: channel)
                }
            ),
            group: group,
            rememberedChannelID: LiveMemory.lastChannel(of: provider, ledger: FileStore()),
            // Left out of the groups: into the sidebar. There is no geometric way there — it keeps its
            // own focus.
            onLeaveToSidebar: { sidebarFocus = .live },
            focusToken: liveFocusToken,
            // The grid reads a **time window** from the store — not "what is on now" but "what is
            // between 8 and 10 p.m.".
            rasterProgramm: { channels, from, until in
                await library.storedProgrammes(for: channels, from: from, to: until)
            }
        ) { target, channels in
            // The catalog comes along so that the player can keep switching from it.
            liveChannels = channels
            // Channel: no content source — see the Favorites spot.
            playingSource = nil
            playing = target
            // What is opened from the overview area counts as well: the next press on "Live" leads
            // back there.
            if let channel = channels.first(where: { $0.plays(target.sourceURL) }) {
                Self.rememberChannel(channel)
            }
        }
        // **One view identity per provider.** The catalog sits in a closure that the model
        // receives on the FIRST build; a provider switch would otherwise rebuild only the
        // wrapper, the old model would stay and show the previous one's channels. The group
        // switch does not need this — `onChange(of: group)` carries it.
        .id(provider ?? "alle-listen")
        // **Back leads into the sidebar and not out of the app.**
        //
        // Until now the Menu button was attached to nothing here, and tvOS ended the app (viewer
        // finding 2026-08-11, at night). The way out is thereby one step too short: from an area one
        // first belongs on its row in the bar — from there the Menu button leads on, as described
        // in P14.
        //
        // **The catcher always does something**, and that is the lesson from P14: an
        // `onExitCommand` whose body may remain empty consumes the button anyway — then one
        // cannot get out at all.
        .onExitCommand {
            sidebarFocus = Self.isLiveFamily(destination) ? .live : destination
        }
    }
}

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

/// Holds the library's models across the switch of areas.
///
/// See ``MainView/models``. A holder of its own and not `@State` per area, because SwiftUI
/// discards the branches of a switch together with their state — exactly the reason why every
/// switch used to reload.
///
/// The models are bound to the credentials: on sign-out this holder disappears together with
/// the view, and with the next credentials a new one arises.
final class ShellModels: ObservableObject {

    /// The remembered library models — **per identifier and with the rule under which they were
    /// built** (counter-check AP45, 2026-09-25, B1).
    ///
    /// Until then the entry hung on the identifier alone. The model takes the rule at build and
    /// filters with it afterwards; after a switch to the child, the child therefore got the
    /// adult's model — including its 16-rated titles. A different rule therefore rebuilds instead
    /// of delivering the remembered entry.
    ///
    /// **And with source and profile** (check 2026-09-27, D-S4). Two accounts on the same server
    /// have the same library identifier and often the same rule; after the switch "Movies" showed
    /// the list over the previous account's source — with its ticks, and "Watched" wrote into its
    /// account. See ``LibraryState``.
    private var libraries: [String: (state: LibraryState, model: LibraryModel)] = [:]

    /// What a library model was built with: **rule, sources, profile.**
    ///
    /// The sources are held and compared with `===` — the model holds them anyway, and an
    /// identifier of a released source could be inherited by the next one. A ``AggregateSource`` is
    /// rebuilt on every draw; for it its components count. A source that is not a reference type
    /// counts as the same (there is no identity to hold on to; this affects only test doubles).
    struct LibraryState {
        let rule: ProtectionRule
        let profile: String?
        let sources: [AnyObject]

        init(rule: ProtectionRule, source: any ContentSource) {
            self.rule = rule
            self.profile = ProfilePointer.active
            let split = (source as? AggregateSource)?.components ?? [source]
            self.sources = split.compactMap {
                type(of: $0) is AnyClass ? $0 as AnyObject : nil
            }
        }

        func equal(_ other: LibraryState) -> Bool {
            rule == other.rule && profile == other.profile
                && sources.count == other.sources.count
                && zip(sources, other.sources).allSatisfy { $0 === $1 }
        }
    }
    private var homeModel: HomeModel?

    /// With which sources the remembered Home was built.
    ///
    /// **The finding of 2026-09-12, and this time measured instead of suspected.** The
    /// diagnostics line said: `Portalordnerregale: 2 gewählt, 0 Ebenen gemeldet, 0 Regale mit
    /// Inhalt` — two folders chosen, and **not a single portal was reported** to Home. The live
    /// shelf line was missing entirely, so the channel list did not arrive there either.
    ///
    /// **The cause was this holder.** It remembers Home together with its ``AggregateSource``, and
    /// that arises **once** — with the sources that were there on the first call. At program start
    /// that is often none: the portal source arises only once the address is read
    /// (``MainView/setPortalSource()``), the channel library only with the list catalog.
    /// `newBridge()` rebuilt the source and reloaded the sidebar — it did not reach Home. It
    /// stayed at "no portals, no channels" until the app restarted.
    ///
    /// **Four identifiers instead of a call from outside.** A `startseiteNeu()` that someone has
    /// to call is a duty for every future place where a source arises — and they forget it. Here
    /// the holder remembers what it was built with and rebuilds as soon as that no longer holds.
    /// Actors are reference types, so their identity suffices.
    private var sourceState: SourceState?

    /// The identity of the four sources of a Home.
    private struct SourceState: Equatable {
        let jellyfin: ObjectIdentifier?
        let provider: ObjectIdentifier?
        let portals: ObjectIdentifier?
        let channels: ObjectIdentifier?
        /// **The build form belongs to the state** (AP45, 2026-09-25). The model takes it at build
        /// like the rule; without it here, a child would get the adult's remembered Home after the
        /// switch — with the adult's shelves.
        let surface: Surface
        /// For the same reason, whether the scope applies: a device lock that is set after the build
        /// would otherwise change nothing about the shelves.
        let isInChildMode: Bool
        /// **And the rule itself** (counter-check AP45, B2). Build form and scope are the same for two
        /// children; whoever switched from "from 16" to "from 6" kept the same Home and thereby the
        /// limit 16.
        let rule: ProtectionRule
        /// **And the profile** (check finding A-S1, 2026-09-27). Two adults with the same media server
        /// credentials have the same sources, the same rule and the same build form — the switch
        /// changed nothing about the state, and B saw A's "Continue Watching" and recently watched
        /// channels.
        let profile: String?

        init(
            _ jellyfin: JellyfinSource?, _ provider: ProviderSource?,
            _ portals: PortalSource?, _ channels: LiveLibrary?,
            surface: Surface = .familiar, isInChildMode: Bool = false,
            rule: ProtectionRule = .pending, profile: String? = nil
        ) {
            self.jellyfin = jellyfin.map(ObjectIdentifier.init)
            self.provider = provider.map(ObjectIdentifier.init)
            self.portals = portals.map(ObjectIdentifier.init)
            self.channels = channels.map(ObjectIdentifier.init)
            self.surface = surface
            self.isInChildMode = isInChildMode
            self.rule = rule
            self.profile = profile
        }
    }

    /// **Home gets all catalogs** (AP29, 2026-09-11) — no longer the media server alone.
    ///
    /// **The holder builds the ``AggregateSource`` and not the view**, because it is the one that
    /// hangs on the credentials anyway: on sign-out it disappears together with its models, and
    /// with the next credentials a new one arises. A source that arose anew on every draw would
    /// lose its listener for list changes on every draw.
    /// The live shelf of Home — **as one place, because it has two callers.**
    ///
    /// Since 2026-09-12 an existing model can take over new sources
    /// (``HomeModel/adopt(source:liveShelf:)``); it therefore needs this closure in two
    /// places. Written twice, they would drift apart at the next rebuild.
    ///
    /// **With the child's filter** (AP52): the shelf shows only channels that
    /// ``ParentalControls/ChildScope/channels(_:)`` lets through — filtering happens before
    /// ordering, so that a locked "recently watched" channel occupies no slot.
    nonisolated static func liveShelf(
        channels: LiveLibrary?, surface: Surface, rule: ProtectionRule
    ) -> @Sendable () async -> [MediaItem] {
        {

            // **Everything from the store, not a single fetch** — the rationale is at
            // ``LiveLibrary/downloadedChannels()``.
            guard let channels else { return [] }
            let downloads = await channels.downloadedChannels()
            let catalog = rule.scope.channels(downloads)
            guard !catalog.isEmpty else { return [] }

            let isVisible = LivePreferences.load(from: ProfileStore.playback)
            // **Translated unfiltered** (decision 21): the choice of old identifiers is translated into
            // names once, and whatever finds no channel in the process drops out. Translated with the
            // child's catalog, every adult would lose the channels that the child does not see.
            let choice = ShelfPreferences.loadNamed(
                from: FileStore(), channels: downloads, forItem: ProfilePointer.active
            ).liveChannel
            let recent = ChannelHistory().names
            // **First order, then cut off**, see ``LiveShelf/programmeFor``.
            // **The viewer's choice takes precedence** (2026-09-12) — until then "recently watched, then
            // favorites" alone decided; a channel choice for this shelf did not exist on the TV, on the
            // phone it did.
            let ordered = LiveShelf.order(
                from: isVisible.isVisible(catalog), recent: recent,
                chosen: choice)
            let program = await channels.storedProgrammes(
                for: Array(ordered.prefix(LiveShelf.programmeFor)))

            // **The choice travels along to the end.** It was already read above to query the TV guide —
            // and then lost: `tiles` reordered by itself and fell back to "recently watched".
            let tiles = LiveShelf.tiles(
                channels: catalog, isVisible: isVisible, recent: recent,
                program: program, now: Date(), chosen: choice)
            // **The line that ends the guessing** (2026-09-12). Three times a cause was suspected at this
            // spot and three times it was wrong: first the choice that was not passed through, then the
            // channel without programme, then Home not rebuilding. It now names all five numbers on which
            // the shelf can hang.
            Diagnostics.network.info(
                """
                Live shelf: \(catalog.count) in the catalog, \(isVisible.isVisible(catalog).count)                     visible, \(choice.count) chosen, \(program.count) with programme,                     \(tiles.count) tiles
                """)
            return tiles
        }
    }

    /// The channels of the last six hours as tiles for "Continue Watching" (C5, 2026-09-26) —
    /// **from the store, without a fetch, and filtered like the live shelf.**
    ///
    /// Searched via the name from ``Flows/ChannelHistory`` — the same list the phone keeps, per
    /// profile. A channel that no longer exists in the visible catalog drops out: a tile that leads
    /// to an error message is worse than none.
    /// Takes a channel out of "Continue Watching" (check Live, finding 7) — the tile carries the
    /// identifier, ``Flows/ChannelHistory`` keeps names; translation goes via the store the tile
    /// came from.
    nonisolated static func forgetChannel(
        channels: LiveLibrary?, history: ChannelHistory = ChannelHistory()
    ) -> @Sendable (String) async -> Void {
        { identifier in
            guard let channels,
                let channel = await channels.downloadedChannels().first(where: { $0.id == identifier })
            else { return }
            history.forget(channel.channelName)
        }
    }

    nonisolated static func recentChannels(
        channels channelList: LiveLibrary?, rule: ProtectionRule
    ) -> @Sendable () async -> [MediaItem] {
        {
            guard let channelList, rule.scope.deliversChannels else { return [] }
            let history = ChannelHistory()
            let names = history.recentlyUsed()
            guard !names.isEmpty else { return [] }
            // The point in time travels along — "Continue Watching" orders across all sources by it
            // (2026-09-28).
            let when = Dictionary(
                history.entries.compactMap { e in e.timestamp.map { (e.name, $0) } },
                uniquingKeysWith: { first, _ in first })
            let catalog = LivePreferences.load(from: ProfileStore.playback)
                .isVisible(rule.scope.channels(await channelList.downloadedChannels()))
            let perName = Dictionary(
                catalog.map { ($0.channelName, $0) }, uniquingKeysWith: { first, _ in first })
            // **One tile per station** (``Core/ChannelVariants/perStation(_:)``): whoever zaps between
            // "Ayaz", "Ayaz HD" and "Ayaz HQ" sees the station once.
            let channels = ChannelVariants.perStation(names.compactMap { perName[$0] })
            guard !channels.isEmpty else { return [] }
            let program = await channelList.storedProgrammes(for: channels)
            let now = Date()
            return channels.map { channel in
                var tile = LiveShelf.tile(
                    channel, isRunning: program[channel.id]?.first { $0.isRunning(at: now) })
                tile.lastWatched = when[channel.channelName]
                return tile
            }
        }
    }

    func home(
        source sourceItem: JellyfinSource?,
        provider: ProviderSource?,
        portals: PortalSource?,
        channels: LiveLibrary?,
        anime: AnimeRating?,
        rule: ProtectionRule,
        surface: Surface = .familiar
    )
        -> HomeModel
    {
        let state = SourceState(
            sourceItem, provider, portals, channels, surface: surface,
            isInChildMode: rule.scope.isInChildMode, rule: rule,
            profile: ProfilePointer.active)
        if let homeModel, sourceState == state { return homeModel }
        let originSource = AggregateSource(jellyfin: sourceItem, provider: provider, portals: portals)
        let liveShelf = Self.liveShelf(channels: channels, surface: surface, rule: rule)
        sourceState = state
        let model = HomeModel(
            source: originSource,
            anime: anime, rule: rule, surface: surface,
            // The snapshot for the cold start (AP70) — only the app passes it in; the checks build
            // without it and leave nothing in the cache.
            snapshotStore: HomeSnapshot.defaultStore(),
            liveShelf: liveShelf,
            recentChannels: Self.recentChannels(channels: channels, rule: rule),
            forgetChannel: Self.forgetChannel(channels: channels))
        homeModel = model
        return model
    }

    func library(
        _ library: Core.Library,
        source: any ContentSource,
        anime: AnimeRating?,
        omdb: OMDbClient?,
        rule: ProtectionRule,
        tmdb: TMDbClient? = nil
    ) -> LibraryModel {
        let state = LibraryState(rule: rule, source: source)
        if let remembered = libraries[library.id], remembered.state.equal(state) {
            // Set anew each time and not part of the state: the credentials change with the key in
            // Settings, and the model should not be rebuilt for that.
            remembered.model.tmdb = tmdb
            return remembered.model
        }
        let model = LibraryModel(
            source: source, library: library, anime: anime, omdb: omdb,
            rule: rule)
        model.tmdb = tmdb
        libraries[library.id] = (state, model)
        return model
    }
}

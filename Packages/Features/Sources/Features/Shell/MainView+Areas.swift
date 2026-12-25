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

/// Favorites and sport.
extension MainView {

    /// The source of an origin — **or none if its credentials are missing.**
    /// A command from the long press of the Favorites — **to the source of the origin**
    /// (2026-10-01). "Provider or media server" used to stand here: a CL-Server title went to
    /// Jellyfin, which does not know it, and `try?` swallowed the refusal — the favorite could
    /// not be removed, and nowhere was there a word.
    func favoritesCommand(
        _ item: MediaItem, _ message: String, _ action: (any ContentSource) async throws -> Void
    ) async {
        guard let originSource = contentSource(forItem: Origin.forItem(identifier: item.id)) ?? source else {
            return
        }
        do {
            try await action(originSource)
        } catch {
            Diagnostics.defect(
                "\(message): \(Diagnostics.explain(error))", since: nil, area: "Oberfläche")
        }
    }

    /// The Favorites area, connected to both sources.
    ///
    /// The merging is in the model and not here: it is the actual logic of this area — which
    /// episode belongs to which series, what is combined — and should be testable without a
    /// server and without a channel list.
    /// The schedule — the live sports broadcasts from the programme store.
    var sportArea: some View {
        let library = liveLibrary ?? LiveLibrary(store: playlistStore)
        return SportView(
            model: sportKeeper.model(for: library),
            focusToken: liveFocusToken,
            // **Whether a channel plays** — a safeguard; the player covers the section. The stop
            // of a running self-refresh sits at `onChange(of: playing)` (AP96, MUSS-1).
            isPlaying: { playing != nil },
            // The last step of the staircase out. The steps before it are handled by the view itself
            // — it knows its list and its focus.
            onLeaveToSidebar: { sidebarFocus = .sport },
            onPlayChannel: { channel, channels in
                // As from Favorites: switching goes through the channels of the same event — whoever
                // chose the match wants to switch between THEIR versions, not through all channels.
                liveChannels = channels
                playingSource = nil
                playing = LiveModel.target(for: channel)
                Self.rememberChannel(channel)
            }
        )
        // **The catcher sits in the view, not here** (E4). It stood at this spot and threw out of
        // every row straight into the sidebar; the staircase above it — first to the start of the
        // list — is known only to the view, because only it knows its list and its focus. The last
        // step arrives from here as `onLeaveToSidebar`.
    }

    /// The Favorites area.
    ///
    /// **Channel, provider and portal favorites only where the scope allows them** (AP45,
    /// 2026-09-25). The bar removed Live and Portals in child mode, this area kept showing
    /// their remembered titles — a way into an area that is not supposed to be there. The
    /// question is the same as on Home: ``ParentalControls/ChildScope/delivers(_:)``.
    ///
    /// **And every title through the wrapper's filter** (check 2026-09-25, finding 3): the
    /// media server's marks came in unfiltered — a child on a shared account saw the adult's
    /// favorites including 18-rated posters. What is asked is
    /// ``ParentalControls/ChildScope/opens(_:origin:)``, the same question as in the
    /// funnel.
    var favoritesArea: some View {
        let library = liveLibrary ?? LiveLibrary(store: playlistStore)
        let channelList = rule.scope.deliversChannels
        let rule = rule
        let vod = rule.scope.delivers(.provider) ? vodSource : nil
        let portals = rule.scope.delivers(.portals) ? portalSource : nil

        return FavoritesView(
            reloadToken: favoritesReloadToken,
            model: FavoritesModel(
                // **Without a media server the channel and provider favorites remain** — the area
                // combines marks from **both** sides, and a side that does not exist does not take the
                // other with it.
                loadItems: {
                    guard let source else { return [] }
                    return ((try? await source.favorites()) ?? [])
                        .filter { rule.scope.opens($0) }
                },
                loadChannels: {
                    // The catalog is already loaded; the mark already hangs on the channels. A request of
                    // its own would fetch 5389 entries a second time.
                    guard channelList else { return [] }
                    let result = await library.load()
                    // **In child mode only the allowed ones** (AP52) — a mark that an adult has set is no way
                    // around the allow list.
                    // **And only what the Live area shows** (startup check F4): a mark from the time when the
                    // group was visible stays standing.
                    return LiveCatalog.isVisible(
                        rule.scope.channels(result.channels),
                        preferences: LivePreferences.load(from: ProfileStore.playback)
                    ).filter(\.isFavorite)
                },
                // The marks of the provider library — until 2026-08-15 they were missing here entirely (user
                // finding: "in VOD I have favorites, they are not output there").
                loadVOD: {
                    ((try? await vod?.favorites()) ?? []).filter { rule.scope.opens($0) }
                },
                imageURL: { item in
                    source.flatMap { PosterAddress.url(for: item, from: $0, width: 400) }
                },
                // Provider images come from the provider, not from the media server.
                vodImageURL: { item in
                    vod.map { PosterAddress.url(for: item, from: $0, width: 400) } ?? nil
                },
                // And the marks of the portals — until 2026-08-28 these were missing too (viewer finding: "I
                // marked something as a favorite at Serieshub, where does it end up?"). They lay on the
                // bridge all along; this view asks every source individually, and a new one does not
                // announce itself.
                loadPortals: {
                    ((try? await portals?.favorites()) ?? [])
                        .filter { rule.scope.opens($0) }
                },
                portalImageURL: { item in
                    guard let portals else { return nil }
                    return PosterAddress.url(for: item, from: portals, width: 400)
                },
                // So that this area also notices when a playback has changed something — see
                // ``PlaybackRefresh``.
                changes: { await source?.listChanges() ?? AsyncStream { $0.finish() } }
            ),
            onOpen: { [portalSource] item in
                // **A portal title belongs to its portal, not to the library** (viewer finding 2026-08-28: "I
                // keep getting 'The server reports a fault', although it works through the portal").
                //
                // Only the path into the library stood here, and so the detail page asked the **media
                // server** for `serieshub|arrow:…` — an identifier it has never seen. Exactly the same
                // mix-up had already had to be fixed twice, on 2026-08-15 and 2026-08-23, both times for the
                // provider catalog. The Favorites area is a way to the titles, not a second place for
                // them — but the way must lead to the right place.
                if let portalSource, let location = Self.location(forItem: item) {
                    destination = .portalProvider(location.id)
                    open(item, in: location, using: portalSource)
                } else {
                    destination = .media
                    open(item, in: .media)
                }
            },
            onPlayChannel: { channel, channels in
                // **The same question as every channel press** (startup check F4,
                // ``ParentalControls/ChildScope/isPlaying(_:isVisible:)``).
                guard
                    rule.scope.isPlaying(
                        channel, isVisible: LivePreferences.load(from: ProfileStore.playback))
                else { return }
                // From the Favorites, switching goes through the Favorites, not through the whole list:
                // whoever stands here has built themselves this selection.
                liveChannels = channels
                // A channel has no content source — without `nil` the player would ask the media server
                // about things it has never seen.
                playingSource = nil
                playing = LiveModel.target(for: channel)
                Self.rememberChannel(channel)
            },
            onPlayVOD: { item in
                guard let vod else { return }
                openProviderTitle(item, via: vod)
            },
            onUnfavorite: { entry in
                // The long press as the way back (user request 2026-08-15): Favorites are also a watch list,
                // and what has been watched should leave here without opening the title first. Each kind
                // takes its own path — the same paths through which the mark was set.
                if let channel = entry.channel {
                    playlistStore.setFavorite(false, for: channel)
                } else if let item = entry.item {
                    await favoritesCommand(item, "Favorite not removed") {
                        try await $0.setFavorite(false, for: item.id)
                    }
                }
            },
            onResetProgress: { entry in
                // Through the unwatched mark — both sources thereby also reset the state; the rationale
                // is at ``LibraryModel/resetProgress(for:)``.
                guard let item = entry.item else { return }
                await favoritesCommand(item, "Progress not reset") {
                    try await $0.setPlayed(false, for: item.id)
                }
            }
        )
        // Back leads to the Favorites row of the bar, not out of the app — the same rule as in the
        // Sport and Live areas (on-device finding 2026-08-16: "when I am in the list and click back,
        // it jumps out of the app"). This area was built after that day and never received the
        // rule.
        //
        // **The catcher always does something**, hence `onExitCommand` and not
        // `exitCommand(isActive:)`: a catcher with a possibly empty body would consume the button
        // anyway — the trap from ``ExitCommand``.
        .onExitCommand {
            sidebarFocus = .favorites
        }
    }
}

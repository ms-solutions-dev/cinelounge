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

/// Sidebar, pill and the way back.
extension MainView {

    /// Resets the library to its starting point.
    ///
    /// **Both belong to it, not just one.** The navigation path carries the detail pages,
    /// the pill the area within it — whoever empties only the path lands on "Movies"
    /// instead of Home, and whoever switches only the pill sees Home lying under a detail
    /// page.
    /// The sidebar — **as a property of its own and not in the body.**
    ///
    /// **Not for tidiness but because the compiler otherwise gives up.** The body of this
    /// view sits at the computation budget; when G3 gave the bar one more argument
    /// (`isInChildMode`), it reported "unable to type-check this expression in reasonable
    /// time" — and pointed at an unrelated line three hundred and fifty lines further
    /// down, in the middle of a `.task`. Whoever builds this property back in gets the
    /// same error at yet another place.
    var sidebar: some View {
        AppSidebar(
            selection: $destination,
            scope: scope,
            surface: surface,
            // **Home needs no media server** (T13, 2026-09-27): it builds through
            // ``AggregateSource`` from media server, provider and portals. With portals only,
            // "Home" was missing entirely, although the portal shelf is there.
            showsLibrary: source != nil || vodSource != nil || portalSource != nil,
            hasJellyfin: source != nil,
            hasChannels: !playlistStore.enabledPlaylists.isEmpty,
            liveGroups: sidebarGroups,
            liveProviders: sidebarProviders,
            vodCategories: vodCategories,
            vodProviders: vodProviders,
            portals: portals,
            profileImage: profile.activeProfile.map {
                SidebarProfile(avatar: $0.avatar, letter: $0.initial)
            },
            onSync: syncNow,
            // **Through the stored area choice and not through a second state.** Settings opens
            // where one was last anyway (``SettingsSection/load(from:)``); setting the area
            // beforehand is the same path and not a new one.
            onAccounts: {
                // **A sheet instead of a jump** (2026-09-13) — and the two cases in which it stays a
                // jump are documented at ``AccountSwitcher/route(canSwitch:parentalControlsApply:)``.
                profile.load()
                switch AccountSwitcher.route(
                    parentalControlsApply: rule.applies, surface: surface)
                {
                case .sheet:
                    isSwitcherBehindDoor = false
                    showsAccountSwitcher = true
                case .sheetBehindDoor:
                    isSwitcherBehindDoor = true
                    showsAccountSwitcher = true
                }
            },
            onLive: openLive(provider:),
            onHome: goToStart,
            isSyncing: isSyncing,
            onFirstExpansion: { Task { await loadLiveGroups() } },
            focus: $sidebarFocus
        )
    }

    /// "Who's watching?" — **as a property of its own**, because there are two paths to
    /// it: open and behind the door `accountSwitch` (AP45). Written out twice in the body,
    /// the two would drift apart with the next button.
    ///
    /// **From the child interface only with the circles** (``AccountSwitcher/switchOnly``):
    /// creating and managing lead into Settings, and those do not exist there.
    var accountSwitcher: some View {
        AccountSwitcher(
            model: profile,
            onSwitched: { credential in
                showsAccountSwitcher = false
                // **First the rule, then the source** (counter-check AP45, M1): if the switch ran
                // first, the new source would be built for one frame with the rule of the previous
                // person — and a child would see the adult's shelves flash up.
                profile.load()
                lock.load()
                discardRunning()
                followPortalHeader()
                onAccountSwitched(credential)
            },
            onManage: {
                showsAccountSwitcher = false
                SettingsSection.profiles.save(to: SecureStore())
                destination = .settings
            },
            // Settings open where one was last (``SettingsSection/load(from:)``).
            onSettings: {
                showsAccountSwitcher = false
                destination = .settings
            },
            onStay: { showsAccountSwitcher = false },
            switchOnly: surface == .kind)
    }

    /// What the button of a ``PlaybackPhase`` triggers — **in one place for the whole app.**
    ///
    /// **The view knows the target but not the path** (AP25, 2026-09-11).
    /// ``ActionTarget`` is an enumeration on purpose and not a callback: a `() -> Void`
    /// in the state would mean ``PlaybackPhase`` is neither comparable nor testable, and that is
    /// exactly what ``InfoVersusAction`` needs. The translation into an action
    /// therefore belongs where the paths are — here.
    ///
    /// **`.retry` is explicitly not here.** "Load again" means something different in
    /// every view; it keeps it and passes only the rest on.
    ///
    /// **The phone's targets** (download rules, system settings) do not exist here; the
    /// states that carry them are never produced by the TV (``PlaybackPhase/phoneOnly``). If
    /// one arrives anyway, it appears in the trace instead of being swallowed silently.
    func go(zu target: ActionTarget) {
        switch target {
        case .retry:
            // Should have been intercepted by the view itself. If it does arrive here, it is
            // worth a line in the trace and not a silent non-handling.
            Diagnostics.cursorKey("Zustand", "“Retry” reached the wrapper")
        case .accounts, .setup, .channelLists, .liveSettings, .portalSettings:
            // **The build form first** (counter-check AP45, K1) — see
            // ``ChildGuard/settingsArea(forItem:rule:)``.
            guard
                let area = ChildGuard.settingsArea(
                    forItem: target, rule: rule)
            else { return }
            area.save(to: SecureStore())
            destination = .settings
        case .sync:
            syncNow()
        case .certificate:
            certificatePrompt = CertificatePrompt.shared.current
        case .downloadRules, .systemSettings:
            Diagnostics.cursorKey("Zustand", "Phone target on the TV: \(target.rawValue)")
        }
    }

    /// The bar selects "Jellyfin" — the pill goes to a library if it was on Home.
    func followSidebar(_ target: AppSidebar.Destination) {
        if target == .jellyfin, media == .home { media = .movies }
    }

    /// The pill switches — the bar follows between "Home" and "Jellyfin".
    func followPill(_ area: MediaTabBar.Section) {
        if area == .home, destination == .jellyfin { destination = .media }
        if area != .home, destination == .media, source != nil { destination = .jellyfin }
    }

    /// The Menu button at the top edge of an area — **one level up, not straight into the
    /// bar** (AP59 N5).
    ///
    /// The bar no longer shows providers; whoever is in one of several therefore returns
    /// first to their list, and only from there into the bar. And whoever opened the
    /// libraries via "Jellyfin" also lands on this row and not on "Home".
    func leave(_ origin: Origin) {
        switch (origin, destination) {
        case (.provider, .vodProvider) where vodProviders.count > 1:
            destination = .vod
        case (.portals, .portalProvider) where portals.count > 1:
            destination = .portals
        case (.jellyfin, .jellyfin):
            sidebarFocus = .jellyfin
        default:
            sidebarFocus = origin.sidebarDestination
        }
    }

    func goToStart() {
        paths[Spot.media] = []
        media = .home
    }

    /// Unwinds the last step of a path.
    ///
    /// The navigation frame otherwise does that itself — not here: an `onExitCommand` further
    /// inside has already consumed the button, and the frame never gets to see it. Whoever
    /// intercepts it must therefore shorten the path themselves.
    func goUpOneLevel(in location: Spot) {
        guard var route = paths[location], !route.isEmpty else { return }
        route.removeLast()
        paths[location] = route
    }

    /// Which stations of the staircase out of the library are still pending.
    ///
    /// The sidebar always stays out — it is the end of **this** staircase and not the end of
    /// the path: from there ``AppSidebar/Destination/stepOut`` leads on, and only on "Library"
    /// does the button belong to tvOS.
    var mediaExitSteps: Set<FocusRules.ExitStep> {
        var pending: Set<FocusRules.ExitStep> = [.sidebar]
        if !(paths[Spot.media] ?? []).isEmpty { pending.insert(.detailPage) }
        if pillFocus == nil { pending.insert(.pill) }
        return pending
    }

    /// The path within a **place**, with detail pages and return.
    ///
    /// - Parameter using: Whom the detail page asks for details. The default is the media
    ///   server; the provider area passes its own source in. **Without this path the detail
    ///   page of a provider title asked the media server** — and it does not know it.
    @ViewBuilder
    func navigating<Content: View>(
        _ location: Spot,
        using detailSource: (any ContentSource)? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        NavigationStack(path: path(for: location)) {
            content()
                // The navigation frame brings a light background of its own. Without this setting it shone
                // through beneath the content — visible as a white area below the first row.
                .background(ColorRole.reason.color)
                .navigationDestination(for: MediaItem.self) { item in
                    // **A folder is an entry like any other — it just leads one level deeper instead of to a
                    // page above itself.**
                    //
                    // The same gesture, the target decides. This area's path is fixed to `MediaItem` (`paths`),
                    // and a second target type beside it could not be stored there at all: a `NavigationLink` to
                    // a different value simply does nothing, without error and without a hint. Exactly that was
                    // visible on the TV on 2026-08-27 — a press on "Most Watched Right Now" stayed without effect.
                    //
                    // **And the area belongs explicitly in the condition.** Until now only the identifier's
                    // form saved a media server folder from ending up here as a portal level — a silent
                    // agreement between two files. A folder leads to a portal level only where portals live.
                    if location.area == .portals, item.kind == .folder,
                        let level = PortalSource.levelID(forItem: item)
                    {
                        portalLevel(
                            Core.Library(id: level, name: item.title, kind: .portalLevel),
                            in: location)
                    } else {
                        // **The source of the origin, not of the area** — see ``detailContentSource(forItem:area:)``. All
                        // four handles below (open, chapters, play, detail page) take the same one.
                        let source = detailContentSource(forItem: item, area: detailSource)
                        DetailView(
                            model: DetailModel(
                                source: source,
                                item: item,
                                ratings: ratingsClient,
                                anilist: anilistClient,
                                anime: anime,
                                // For sources without person images of their own — with the media server it stays unused.
                                portraits: filmographyClient,
                                rule: rule, surface: surface
                            ),
                            // "Similar" and the parts of a collection open the target's detail page — the same path as
                            // everywhere.
                            onOpen: { open($0, in: location, using: source) },
                            // The chapter row starts from the chosen mark.
                            onPlayFrom: { chosen, position in
                                // The filter here too (counter-check AP45, M3).
                                guard rule.scope.opens(chosen) else { return }
                                // **Here too the source of the detail page** — the same rule as for playing below. Today
                                // this spot is unreachable for provider titles (they carry no chapters), but it carries the
                                // same bug and would show it at the first chapter.
                                Task {
                                    await startPlayback(of: chosen, at: position, via: source)
                                }
                            },
                            filmography: filmographyContext(in: location),
                            filmographyToken: filmographyToken
                        ) { chosen, fromStart in
                            // **Every choice on the page runs through the filter** (counter-check AP45, M3): the page
                            // shows only what is filtered, but a path that stayed standing would otherwise be a door
                            // alongside.
                            guard rule.scope.opens(chosen) else {
                                lockedTitle = chosen
                                return
                            }
                            // A series or season has nothing to play — there the selection leads further in. Everything
                            // else starts.
                            if chosen.kind == .series || chosen.kind == .season {
                                paths[location, default: []].append(chosen)
                            } else {
                                // **With the source of the detail page** (on-device finding 2026-08-23: "VOD content cannot be
                                // played at all"). Nothing stood here, so the default applied — the media server. The player
                                // then asked it for identifiers like `…#movie#339501#mkv` and `…#episode#315459#mp4`, and
                                // every single one came back as `badRequest`:
                                //
                                //     Sitzung erfragen …%23movie%23339501%23mkv/
                                //       PlaybackInfo  ✗ badRequest
                                //     Wiedergabe  ✗ Umpacken nicht möglich (badStatus(400))
                                //
                                // The same mix-up had already been fixed once on 2026-08-15 — but only at the handoff to the
                                // player and in the provider grid, not on the way via the detail page. Since the provider
                                // library has a detail page of its own (2026-08-22), exactly this path carries every film and
                                // every episode.
                                Task {
                                    await startPlayback(
                                        of: chosen, fromStart: fromStart, via: source)
                                }
                            }
                        }
                    }
                }
        }
        .background(ColorRole.reason.color)
    }

    func path(for location: Spot) -> Binding<[MediaItem]> {
        Binding(
            get: { paths[location] ?? [] },
            set: { paths[location] = $0 }
        )
    }

    /// Opens a title — as a detail page, home videos as a popup.
    ///
    /// The one branching point for all paths to a title; the rationale is at ``homeVideoChoice``.
    /// If the switch stood in the individual views, each would decide for itself — and Search
    /// would show the detail page that Home long since no longer shows.
    // MARK: - Filmography

    /// What the filmography needs — or nothing, as long as no credentials are entered.
    ///
    /// **Without credentials the window does not exist at all**, instead of a window that opens
    /// and shows an error message: no button arises in the cast row, and whoever never wants to
    /// enter a TMDb key notices nothing of the whole thing.
    func filmographyContext(in location: Spot) -> FilmographyContext? {
        guard let filmographyClient else {
            // **Without credentials the window does not exist** — and without this line that cannot be
            // told apart from "the window does not open". Both look the same on the TV: you press, and
            // nothing happens.
            Diagnostics.cursorKey("Filmografie", "no TMDb access, no button")
            return nil
        }
        return FilmographyContext(
            source: filmographyClient,
            // **The reference is the own catalog** — without a media server there is none, and the
            // career then stands without the "I have it" trait. That is the correct information and no
            // shortcoming.
            library: { [source, rule] in
                guard let source else { return LibraryIndex() }
                return await MainView.libraryIndex(from: source, rule: rule)
            },
            open: { itemID in
                Task {
                    guard let source, let item = try? await source.item(id: itemID)
                    else { return }
                    open(item, in: location)
                }
            },
            show: { person in
                Diagnostics.cursorKey("Filmografie", "opens \(person.name)")
                filmographyLocation = location
                shownPerson = person
            }
        )
    }
}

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

/// The Jellyfin library with its pill.
extension MainView {

    /// **The grid of a library — whatever its origin** (AP29, 2026-09-11).
    ///
    /// **The same wiring used to be here twice**, once in the provider area and once in a
    /// portal level: the same ``LibraryView``, the same ``LibraryModel``, and beside it a
    /// copy each of the three questions "which source", "which row of the sidebar", "which
    /// ladder on leaving". **All three are in the library's identifier** —
    /// ``Origin/forItem(library:)`` reads them off.
    ///
    /// **The views stay, their special status is dropped.** ``VODArea`` with its kind
    /// switcher and ``PortalLevel`` with its folder-or-grid decision are still views of
    /// their own — they answer questions that exist only for their origin. What they draw
    /// **inside** is the same grid.
    ///
    /// **The focus path does not change in the process**, and that is the condition here and
    /// not the side effect: the ladder comes from ``Origin/ladder`` and delivers for both
    /// exactly what stood in place before; the level return is received only by whoever keeps
    /// levels. It still has to be counter-checked **on the device** — see AP34.
    @ViewBuilder
    func libraryGrid(_ library: Core.Library, in location: Spot) -> some View {
        let origin = Origin.forItem(library: library.id)
        if let source = contentSource(forItem: origin) {
            let deeper = !(paths[location] ?? []).isEmpty
            LibraryView(
                model: models.library(
                    library, source: source, anime: anime, omdb: ratingsClient,
                    rule: rule, tmdb: filmographyClient),
                onLeaveToSidebar: { leave(origin) },
                exitLadder: origin.ladder,
                hasLevelBelow: origin.hasLevels && deeper,
                onLeaveOneLevel: origin.hasLevels ? { goUpOneLevel(in: location) } : nil
            ) { item in
                // **With the source of the origin.** Without it ``open(_:in:using:)`` would ask the media
                // server for `serieshub|…` for a portal entry — a mix-up that has already had to be
                // fixed three times in this project.
                open(item, in: location, using: source)
            }
        }
    }

    /// The own catalog as a reference — collected once, then kept.
    ///
    /// **The fetch costs no network as long as the startup store stands:** the libraries' lists
    /// then already sit in the source's cache. It still runs only when someone opens a
    /// filmography — it has no business at startup, that is the lesson of 2026-08-01 and once more of
    /// 2026-08-08.
    ///
    /// Via an actor and not via a state of this view: it is asked from a background operation, and
    /// two filmographies in quick succession should not collect the catalog twice.
    ///
    /// **Filtered** (AP58 R1): the "I have it" mark must not reveal a title that the rule shows
    /// nowhere else — ``Flows/CatalogIndex/index(from:rule:)``.
    static func libraryIndex(
        from source: JellyfinSource, rule: ProtectionRule
    ) async -> LibraryIndex {
        await CatalogIndex.shared.index(from: source, rule: rule)
    }

    // MARK: - The media library with its pill

    /// **On Home the pill floats, in the grids it takes up space.**
    ///
    /// Both are deliberate and each has a reason. On Home the background image should run up to
    /// the top edge of the screen; if the pill lay over it and took up space, the image would
    /// begin below it and look pasted in.
    ///
    /// In the grid views it is the other way round, and that was a mistake: there the heading
    /// "Series · 5 titles" stood **at the same height** as the pill, and when scrolling the
    /// posters ran behind it. A spacing did not help — the view cancels the top safe area and
    /// thereby calculates it away again.
    ///
    /// Hence two paths here instead of a spacing: on Home a stack with an overlay, in the grid an
    /// ordinary vertical stack. Then nothing can overlap any more, because it does not lie on top
    /// of each other in the first place.
    @ViewBuilder
    var mediaShell: some View {
        let showsBar = (paths[Spot.media] ?? []).isEmpty
        // **Fetched once and used twice** — Home and the pill ask the same model. ``ShellModels``
        // remembers it; two calls would be two opportunities to ask with different sources.
        let home = models.home(
            source: source, provider: vodSource, portals: portalSource,
            channels: liveLibrary, anime: anime, rule: rule,
            surface: surface)

        // **One stack for all areas, one pill for all areas.** Two branches stood here — on Home the
        // pill floated over the image, in the grids it took up space in a `VStack` of its own. That
        // made two view instances, and no identifier in the world unites separate branches of a
        // switch: when moving Home↔Series the focused pill was destroyed in the middle of the focus,
        // and it fell into the sidebar (on-device finding 2026-08-06, both directions). Now the pill
        // stays the same view; only its spacing and the content's place differ per area.
        ZStack(alignment: .top) {
            switch media {
            case .home:
                // **Without a focus section of its own.** The Home content fills the whole screen and thereby
                // lies BEHIND the pill, not below it — a section with this frame is no target for a press
                // downwards, and the focus stuck on the pill (on-device finding 2026-08-07; previously masked
                // because the old focus-jump bug threw one downwards anyway). Individually the play button
                // competes, and it lies clearly below.
                navigating(.media) {
                    HomeView(
                        model: home,
                        onScrollChanged: { isScrolled in
                            withAnimation(.easeOut(duration: 0.22)) {
                                homeIsScrolled = isScrolled
                            }
                        },
                        // **So that a state's button really leads somewhere.** "Sign-in expired" with a button
                        // without effect would be a mute press — and against that there is a whole archive package
                        // here (E28).
                        onAction: go(zu:),
                        onContinue: { open($0, in: .media, resume: true) },
                        onDetails: { open($0, in: .media, toSeries: true) },
                        onOpenLibrary: openLibraryTab
                    ) { item in
                        open(item, in: .media)
                    }
                    // **The identity hangs on the model** (2026-09-12).
                    //
                    // ``HomeView`` holds it as a `@StateObject`, and that keeps the **first** value for its view
                    // identity: passing a new model into the call is without effect. At program start, however,
                    // neither the portal source (the address is only read) nor the channel library is there yet —
                    // ``ShellModels`` therefore rebuilds the model as soon as a source is added, and **without
                    // this line the successor never arrived.** Measured on the device: `Portalebenen: 6 Portale,
                    // 6 bereit, 52 Ebenen` against `Portalordnerregale: 0 Ebenen gemeldet` — the source
                    // delivered, Home asked another one.
                    //
                    // **The price is the scroll position**, and it is small: this happens once at start, before
                    // anyone has scrolled.
                    .id(ObjectIdentifier(home))
                }
            // The grids keep their section: their content begins below the pill, the section is
            // reachable as a whole, and it holds the focus together when jumping between grid and
            // information column.
            case .series: navigating(.media) { rasterContent(.series) }.focusSection()
            case .movies: navigating(.media) { rasterContent(.movies) }.focusSection()
            case .homeVideos:
                navigating(.media) { rasterContent(.homeVideos) }.focusSection()
            }

            if showsBar {
                MediaTabBar(
                    selection: $media, focus: $pillFocus,
                    // **The libraries of Home and not ``libraries``.** The wrapper's own list is fetched only on
                    // the first opening of "Movies" or "Series" (see ``library(_:in:)``) — asking it would mean
                    // hanging the way into an area on information that arises only once one goes into the area.
                    // On 2026-09-12 therefore only "Home" was there, while series, films and home videos stood
                    // below as shelves.
                    //
                    // **``models/home(source:provider:portals:channels:anime:rule:)`` hands out the same model as
                    // above** — it remembers its own.
                    //
                    // **Without Jellyfin only "Home"** (product decision, 2026-09-28): series, films and home
                    // videos are Jellyfin libraries. Empty meant in ``MediaTabBar`` "not loaded yet, so all" —
                    // for a profile without Jellyfin, three tabs then stood that led to "This library is empty".
                    available: source == nil ? [.home] : MediaTabBar.sections(forItem: home.libraries)
                )
                // **One height for all areas.** For the grids the full overscan spacing stood here — the pill
                // jumped down forty points on a tab switch, together with everything below it (viewer finding
                // 2026-08-07: "shifts overall"). The Home layout now applies everywhere; that it also holds on TVs
                // with overscan is shown by the same pill that has been floating over the Home image there for
                // weeks.
                .padding(.top, MediaTabBar.topInset)
                // **The pill yields as long as Home is scrolled** (viewer finding 2026-08-07: the card edge
                // visibly slid under the capsule). Via opacity and not via an `if`: tearing it down would take
                // the focus its target — whoever returns from the shelves to the pill with the Menu button
                // focuses it, and exactly then it comes back. This does not apply on the grids: their content
                // begins below and never scrolls under the capsule.
                .opacity(media == .home && homeIsScrolled && pillFocus == nil ? 0 : 1)
            }
        }
        // **Pill and content are ONE section.** Without this bracket, when pressing down from the
        // pill, the geometry between bar and content decided — and the screen-high bar won: the focus
        // fell to the left instead of downwards (proven with probes, 2026-08-07: "Pill: – → Bar: media").
        // Within a section the own targets take precedence; the play button lies below and wins. And
        // from the bar, right leads back here — the section as a whole is its neighbour.
        .focusSection()
    }

    /// The grid content of an area — with the space the pill takes up there:
    /// ``MediaTabBar/reservedTop``, the same calculation as on Home (against which the library
    /// calculates its height budget, see ``MediaTabBar/stackGap``). Before, a `VStack` of its own
    /// paid for this space — the reason for its removal is at ``mediaShell``.
    @ViewBuilder
    func rasterContent(_ kind: Core.Library.Kind) -> some View {
        library(kind, in: .media)
            .padding(.top, MediaTabBar.reservedTop)
            // **Measure from the same origin as the pill** (viewer finding 2026-08-07: "the spacing is much
            // too large"). The pill sits at the absolute screen edge; the navigation frame, however, adds
            // ~60 points of safe spacing on top of its content — the heading therefore hung almost 100
            // instead of 20 points below the capsule. Only at the top: at the sides and bottom the
            // library's spacings are right.
            .ignoresSafeArea(edges: .top)
    }

    /// A library of the desired type. Which identifier it has is known only to the server — it is
    /// therefore determined on first display.
    ///
    /// **Which of several it is, the profile decides** (AP89): the remembered choice, otherwise
    /// the first in server order — the behavior from before. See ``LibraryChoice``.
    @ViewBuilder
    func library(_ kind: Core.Library.Kind, in location: Spot) -> some View {
        // Read so that a remembered choice redraws the tab.
        let _ = libraryChoiceRevision
        let memory = libraryChoiceMemory
        if let match = LibraryChoice.resolve(
            libraries, kind: kind, remembered: memory.remembered(kind))
        {
            let options = LibraryChoice.candidates(libraries, kind: kind)
            LibraryView(
                model: models.library(
                    match,
                    source: aggregateSource,
                    anime: anime,
                    omdb: ratingsClient,
                    rule: rule,
                    tmdb: filmographyClient
                ),
                choice: tabChoice(kind, chosen: match, options: options)
            ) { item in
                open(item, in: location)
            }
            // **One view per library.** ``LibraryView`` holds its model as a `@StateObject`, which
            // keeps the first value for its identity — without this line a choice would leave the
            // old grid standing. With a single library the identifier never changes.
            .id(match.id)
            .task(id: options.map(\.id)) {
                guard options.count > 1 else { return }
                await countLibraries(options, kind: kind)
            }
        } else {
            ZStack {
                ColorRole.reason.color.ignoresSafeArea()
                LoadingBand()
            }
            // **This branch runs on every first switch to "Movies" or "Series"**, because the library's
            // identifier is fetched only here. Without a focus anchor the whole content area hands the
            // focus to the sidebar at that moment — exactly the case that the viewer described as "when
            // going in, the bar opens". See ``FocusAnchor``.
            .focusAnchor("shell-loading", focus: $shellFocus)
            .task {
                if libraries.isEmpty {
                    if let source { libraries = (try? await source.libraries()) ?? [] }
                }
            }
        }
    }

    /// The memory of the profile that is watching now.
    var libraryChoiceMemory: LibraryChoiceMemory {
        LibraryChoiceMemory(store: FileStore(), profile: ProfilePointer.active)
    }

    /// The choice at the title — `nil` with a single library of the kind (A0).
    func tabChoice(
        _ kind: Core.Library.Kind, chosen: Core.Library, options: [Core.Library]
    ) -> TabLibraryChoice? {
        guard options.count > 1, let section = MediaTabBar.Section(libraryKind: kind) else {
            return nil
        }
        return TabLibraryChoice(
            titleKey: section.titleKey,
            libraries: options,
            chosen: chosen.id,
            counts: libraryCounts,
            landsOnTitle: libraryLandsOnTitle
        ) { library in
            remember(library)
            libraryLandsOnTitle = true
            // Consumed by the view the choice creates — reset afterwards so that a later
            // switch through the pill lands where it always did.
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                libraryLandsOnTitle = false
            }
        }
    }

    func remember(_ library: Core.Library) {
        libraryChoiceMemory.remember(library.id, for: library.kind)
        libraryChoiceRevision &+= 1
    }

    /// "All" at the end of a library shelf on Home (AP89): the tab of its kind, opened on
    /// exactly this library.
    ///
    /// **The focus goes to the pill first**, the same "first wait, then assign" as on the way
    /// out of a grid: the card that held it disappears with Home, and without a target the
    /// focus would fall into the sidebar.
    func openLibraryTab(_ library: Core.Library) {
        guard let section = MediaTabBar.Section(libraryKind: library.kind) else { return }
        remember(library)
        media = section
        Task {
            try? await Task.sleep(for: .milliseconds(120))
            pillFocus = section
        }
    }

    /// Counts the titles of the libraries in the list — **once and quietly**: a number that
    /// does not come stays away, the row is complete without it.
    func countLibraries(_ options: [Core.Library], kind: Core.Library.Kind) async {
        let counting = rule.about(aggregateSource)
        let filter = Core.ItemFilter(kinds: HomeModel.kinds(for: kind))
        for library in options where libraryCounts[library.id] == nil {
            if let count = try? await counting.itemCount(in: library.id, filter: filter) {
                libraryCounts[library.id] = count
            }
        }
    }
}

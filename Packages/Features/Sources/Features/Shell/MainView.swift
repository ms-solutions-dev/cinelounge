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

/// The app's frame: a bar along the top edge, with the current area below it.
///
/// Deliberately the system bar and not a hand-built one: it hides when scrolling,
/// behaves like in every other Apple TV app, and can be operated predictably with the
/// remote.
public struct MainView: View {

    /// Only for the focus anchors of the frame's intermediate states — see ``FocusAnchor``.
    /// The views inside manage their own focus.
    @FocusState var shellFocus: String?

    /// Set after returning from Search, while the focus handoff is running.
    ///
    /// **This is the answer to "after going back, Search suddenly opens again".** When
    /// switching from Search to the library, the hierarchy rebuilds — Search disappears,
    /// the sidebar comes back — and tvOS has to reassign focus. It landed on an icon of
    /// the collapsed bar: the highlight there is barely recognisable as focus from three
    /// metres away, and the next press operated an invisible target — in testing this
    /// accidentally opened Search again.
    ///
    /// While this value is set, a ``FocusAnchor`` lies over the content. Focus is set on
    /// it and is thereby in the content area; when the value drops, the anchor
    /// disappears, and tvOS passes focus on to the next visible target in the content —
    /// the same transition the loading states rely on.
    @State var returningFromSearch = false

    /// The identifier of the focus anchor for the return from Search.
    static let searchReturnAnchorID = "search-return"

    /// The models of the areas, across the pill switch.
    ///
    /// **This is the answer to "when I go back and forth, the content always reloads".**
    /// A pill switch tears down one branch and builds the other; until now that created
    /// a fresh model every time, whose `task` immediately began with `state = .loading`.
    /// The source's cache did not help here — it saved the transfer, not the empty
    /// screen.
    ///
    /// Here the models survive the switch together with their loaded content. Coming back
    /// then shows what was already there, without a single fetch.
    @StateObject var models = ShellModels()
    /// Keeps the schedule across area switches — rationale at ``SportKeeper``.
    @StateObject var sportKeeper = SportKeeper()

    /// The media server — **optional since AP29 (2026-09-11).**
    ///
    /// **This used to be a `let` without a question mark, and two whole screens hung on
    /// it.** ``RootView`` kept its own signpost for "channel list only" and "portals only"
    /// — two dead ends with an "Add server" button, because this view could not handle the
    /// case. As a result these viewers had **no way to Settings**, because Settings hangs
    /// on the sidebar, and the sidebar hung on the media server.
    ///
    /// What really needs it now asks beforehand: the library, the filmography, the
    /// connection measurement, the image store. Everything else goes through
    /// ``AggregateSource``, which works without it.
    let source: JellyfinSource?
    let credentials: ServerCredentials?
    let onSignOut: () -> Void
    /// After an account switch — passes the new credentials through to the session.
    let onAccountSwitched: (ServerCredentials?) -> Void
    /// Leads into setup to add another account.
    let onAddAccount: () -> Void

    /// Where the sidebar points.
    /// Where the shell opens.
    ///
    /// **`.media` only if there is a library** (AP29, 2026-09-11). Without a media server
    /// this starting point showed a Home screen that does not exist for this viewer — and
    /// the row for it has not been in the bar since. The starting point therefore follows
    /// ``Core/AccountState/landing``: Live, otherwise portals.
    @State var destination: AppSidebar.Destination

    /// The starting point of an area — **and the order is not defined here.**
    ///
    /// ``Core/AccountState/landing`` decides **which** area it is; this calculation only
    /// translates it into a row of the sidebar. Two places for the same order drifted
    /// apart with the first new path.
    ///
    /// ``Core/AccountState/Area/setup`` does not arrive here: whoever is there sees the
    /// setup and not the shell.
    static func start(forItem area: AccountState.Area) -> AppSidebar.Destination {
        switch area {
        case .media, .setup: .media
        case .live: .live
        case .portals: .portals
        }
    }

    /// The applicable parental controls — **one per program run, not one per view.**
    ///
    /// They decide what the models filter and which areas the bar shows. An account
    /// switch rewrites the session; ``RootView`` then rebuilds the source.
    ///
    /// **This view is not rebuilt in the process** (finding AP45, 2026-09-25) — a
    /// `@StateObject` survives every new parameter list. The rule is therefore re-read by
    /// ``ChildGuard`` as soon as the active profile changes.
    @StateObject var lock = ParentalControlsState()

    /// A locked title that was opened directly. `nil` means: none.
    @State var lockedTitle: MediaItem?
    /// Whether the "Who's watching?" sheet is open — see ``AccountSwitcher``.
    @State var showsAccountSwitcher = false
    /// The accounts for the sheet. **Read only on press** (``AccountsModel/load()``), not
    /// when the wrapper is built: the list changes in Settings, and the wrapper does not
    /// notice.
    @StateObject var profile = ProfileModel(deviceLists: { .onDevice() })

    /// The applicable rule, **with an explicit type.**
    ///
    /// Not `lock.rule` at the call site: the body of this view sits at the compiler's
    /// computation budget, and a chain of two dot accesses in a large expression was
    /// enough to make it give up — with an error message that points to an unrelated
    /// line four hundred lines further down.
    var rule: ProtectionRule { lock.rule }

    /// The build form for the active profile (AP45). An own type at the call site for the
    /// same reason as ``rule``.
    var surface: Surface { lock.surface }

    /// The scope of the applicable rule (``ParentalControls/ChildScope``). An own type
    /// at the call site for the same reason as ``rule``.
    var scope: ChildScope { lock.rule.scope }

    /// Whether the areas without approvals drop out — **always for a child, otherwise only
    /// when the lock takes effect** (``ParentalControls/ChildScope/isInChildMode``).
    /// An own `Bool` for the same reason.
    var isInChildMode: Bool { scope.isInChildMode }

    /// The groups under "Live" in the bar — **none in child mode** (AP52).
    ///
    /// The bar receives the group names of all lists (``loadLiveGroups()``); a child would
    /// see there the names of the groups it may not watch — as an invitation, see
    /// ``ParentalControls/TabScope``. "Live" remains a single entry there, and the
    /// allowed groups are in the Live area itself, filtered.
    var sidebarGroups: [String] { isInChildMode ? [] : liveGroups }

    /// The same for the provider level.
    var sidebarProviders: [AppSidebar.LiveProvider] { isInChildMode ? [] : liveProviders }

    /// What open paths and built views hang on — see ``ChildGuard/RuleState``.
    var ruleState: ChildGuard.RuleState {
        ChildGuard.RuleState(active: profile.active, surface: surface, rule: rule)
    }

    /// Whether "Who's watching?" stands behind the door `accountSwitch` — see
    /// ``AccountSwitcher/Route/sheetBehindDoor``.
    @State var isSwitcherBehindDoor = false

    /// The focus states of pill and sidebar — held here so that the Menu button can lead
    /// focus out **step by step**: from the grid into the pill, from the pill into the
    /// sidebar, from there out (tvOS). That was the finding of the test days: from the
    /// grid, the button threw you out of the app at once.
    @FocusState var pillFocus: MediaTabBar.Section?
    @FocusState var sidebarFocus: AppSidebar.Destination?
    /// The groups of the channel list. Still empty — they arrive once Live TV is set up,
    /// and then hang under "Live".
    @State var liveGroups: [String] = []
    /// The lists together with their groups for the provider level of the sidebar —
    /// visible only from two enabled lists (roadmap P6).
    @State var liveProviders: [AppSidebar.LiveProvider] = []
    /// Whether the Home screen is scrolled — the pill then yields via opacity, otherwise
    /// the hero card would visibly slide under the capsule.
    @State var homeIsScrolled = false

    /// The categories of the provider's library — movies and series on demand.
    ///
    /// Kept apart from the channel groups because they are two different catalogs: one
    /// runs now, the other has runtime and progress.
    @State var vodCategories: [AppSidebar.VODCategory] = []
    /// The provider's categories **including kind** — movies and series separately.
    ///
    /// ``vodCategories`` does not carry the kind and has only been counted since 2026-08-22:
    /// it decides whether "Movies & Series" exists at all. What the area shows is here.
    @State var vodLibraries: [Core.Library] = []
    /// The IPTV provider's library — the second implementation of the source contract
    /// (roadmap P8).
    ///
    /// **It arrives wrapped** (AP42, 2026-09-21). The state no longer lives in
    /// ``PlaylistKit/XtreamVODSource`` but in the ``Core/StillLedger`` of the person who is
    /// watching right now — ``PlaylistKit/StateSource`` books it there. Wrapped here and
    /// not in the ``AggregateSource``: this view also passes `vodSource` on to Search, to
    /// Home, and to the player, and each of these paths would otherwise bypass the
    /// wrapper.
    ///
    /// **Built in ``init()`` and not in ``onStart()``** — see the rationale there.
    @State var vodSource: ProviderSource?

    /// Third-party portals over the bridge in the home network — the **third**
    /// implementation of the source contract (AP20).
    ///
    /// **The address comes from Settings and not from the source code** (G2).
    /// `PortalBridge.standard()` used to be hard-wired to `portals.example:8099`; the portals
    /// therefore existed only where this one name resolves. What stays empty in Settings
    /// still yields exactly this name — see ``BridgeAddress/preset``.
    ///
    /// **Built in ``init()`` and not in ``onStart()``** — see the rationale there.
    @State var portalSource: PortalSource?
    /// The entry points of all portals as libraries. An entry point — "New episodes",
    /// "All series" — is the same for the library view as a category at the provider.
    @State var portalLibraries: [Core.Library] = []
    /// The portals for the bar. Empty as long as the bridge does not answer — the entry
    /// then does not appear at all.
    @State var portals: [AppSidebar.Portal] = []
    /// The focus in the portal selection.
    ///
    /// An own anchor, not a shared one: without anything focusable, tvOS looks for the
    /// next target, and that is always the sidebar here — which then unfolded and stayed
    /// open. The same lesson as in ``PortalLevel``.
    @FocusState var portalsFocus: String?
    /// Which area of the library is currently visible.
    ///
    /// The initial value can be preset through the environment. That is not a
    /// convenience but the only way to check a view other than Home: from here no keys
    /// can be sent to the simulator, and tvOS has no command for the remote. Without it
    /// only guessing remains — and that has already led to two bug hunts for bugs that did
    /// not exist today.
    ///
    ///     SIMCTL_CHILD_CINELOUNGE_START=series ./scripts/run.sh
    @State var media: MediaTabBar.Section = MediaTabBar.Section.fromEnvironment
    /// The path through the views, **one per place**. As a path and not as a chain of
    /// individual states — otherwise navigating back cannot be done cleanly.
    ///
    /// **One per place and not per area, and the finding of 2026-08-27 hung on this**
    /// ("when I want to jump to a different view in Portals, the right side stays
    /// stuck"): all portals shared ``Section/portals`` and thereby **one** path. Whoever
    /// switched from Serieshub to Animehub replaced the root — but the path kept
    /// carrying the levels of the old portal, and they lay visibly on top.
    ///
    /// Yesterday's reset, by contrast (an `if` in `onChange(of: destination)` that emptied
    /// the path on a provider switch) did not hold: it required **both** destinations to
    /// have a place, and `location(of:)` returned `nil` for Live, Search, Favorites, Sport and
    /// Settings. Serieshub → Live → Animehub therefore left the old path in place. With
    /// one path per place the reset is dropped without replacement, and every portal keeps
    /// its own way back across an excursion to "Live".
    @State var paths: [Spot: [MediaItem]] = [:]
    @State var libraries: [Core.Library] = []
    /// Bumped whenever a library choice is remembered (AP89) — the tab reads the choice
    /// from ``LibraryChoiceMemory`` and needs a state change to draw it.
    @State var libraryChoiceRevision = 0
    /// Titles per library for the library list at the title (AP89), counted on first need.
    @State var libraryCounts: [String: Int] = [:]
    /// Whether the next library view should put the focus on its title — set by a choice in
    /// the list, consumed by the view that the choice creates.
    @State var libraryLandsOnTitle = false
    /// Present only if credentials are stored — without them the app stays fully usable,
    /// only the third-party ratings are missing.
    @State var ratingsClient: OMDbClient?
    /// The film database for a person's career. `nil` as long as no credentials are
    /// entered — the cast row stays there for viewing.
    @State var filmographyClient: TMDbClient?
    /// Needs no credentials and is therefore always present. Returns something only if
    /// the server holds an AniList ID for the title — so for anime, otherwise not.
    let anilistClient = AniListClient()
    /// The anime rating from MyAnimeList including the mapping per season (AP68). Reads
    /// the client ID itself on every request — an entry in Settings applies immediately.
    var anime: AnimeRating { Self.animeRating }
    /// **One per program**, not per view: MainView is rebuilt on every account switch, and
    /// the mapping and the MAL store should survive that. The store lives on disk —
    /// otherwise every start would query the Home posters anew.
    static let animeRating = AnimeRating(
        store: FileStore(), key: { SecureStore().malClientID() })
    /// The MAL ratings of the posters, requested only when a poster is visible (AP68) —
    /// for every view below it through the environment.
    @State var animeRatings: AnimeScores
    /// The stored channel lists. Here and not in Settings, because the Live area needs the
    /// same catalog — two versions drifted apart as soon as something is entered.
    @StateObject var playlistStore: PlaylistStore
    /// The merged channel catalog.
    ///
    /// As state and not computed: ``LiveLibrary`` remembers the result of the last load.
    /// If it were rebuilt on every evaluation of the body, this memory would be lost, and
    /// every focus change would trigger a reload of all lists — unusable with 5389
    /// channels over a thin line.
    @State var liveLibrary: LiveLibrary?

    /// What is to be played right now. `nil` means: nothing is playing.
    /// The open certificate question, as soon as the viewer wants to see it.
    ///
    /// **Fetched from the mailbox and not observed** (AP39, 2026-09-20): the question sits
    /// there since the delegate aborted; it is taken out only when the button is pressed.
    /// A sheet that pops up on its own while someone is searching for a film answers a
    /// security question in passing — and that is exactly what it should not do.
    @State var certificatePrompt: CertificatePrompt.Pending?

    @State var playing: PlaybackTarget?

    /// The source the current target comes from — **per target, not per house.** A
    /// provider title belongs to the provider, a channel to no one; whoever always hands
    /// over the media server instead makes the player report foreign IDs there and, on
    /// error, fetch addresses from the wrong house. It is set everywhere `playing` is
    /// set.
    @State var playingSource: (any ContentSource)?

    /// Counts up when the Live area should get its focus back.
    ///
    /// **After returning from the player, nothing was focused there** — and without a
    /// focused element tvOS delivers no movement commands and hands the Menu button to
    /// the system: the app closed (viewer finding 2026-08-11, at night). The full rationale is
    /// at ``LiveView/focusToken``.
    @State var liveFocusToken = 0

    /// Counts up when the player closes — Favorites then reload.
    /// Why, is explained at the counting site in `onChange(of: playing)`.
    @State var favoritesReloadToken = 0

    /// The home video whose selection is currently waiting for an answer.
    ///
    /// **Home videos get no second page.** A family recording has neither cast nor trailer
    /// nor seasons — the full detail page would be an empty stage. Instead a popup with
    /// the three actions that really exist there is enough: Resume, From the start, Mark
    /// as watched.
    /// Providers for which the jump to the last channel did not hold.
    ///
    /// The remembered channel may be gone — list changed, group hidden. Then the jump
    /// leads nowhere, and without this note the spinner would stay forever. On the next
    /// startup the area applies.
    @State var liveJumpFailures: Set<String> = []

    /// Providers into which a jump has already been made on this target change.
    ///
    /// **The finding of 2026-08-29:** "When I am in Live and go back, the app opens again,
    /// although Live is focused in the sidebar, and where the Live preview was there is
    /// now a loading bar — but nothing can be loaded there, because there is nothing to
    /// load."
    ///
    /// That is exactly how it was: after leaving the player, `destination` still stood on
    /// `.live`, the switch still showed the loading area, and the jump did not run again —
    /// the target's identifier had not changed. A spinner without load, forever.
    @State var liveJumpsDone: Set<String> = []

    @State var homeVideoChoice: MediaItem?
    /// Why nothing is playing right now — in the source's wording.
    ///
    /// **This did not exist until 2026-08-29**, and it was missing at exactly the spot where
    /// it hurt most: the bridge said "The portal plays through its own proxy in the
    /// container", the player turned that into `NSURLErrorDomain -1008`, and the TV showed
    /// nothing at all. Four identical lines in the diagnostics that explained nothing.
    @State var playbackRefusal: String?

    /// Whether a title is currently being opened — see
    /// ``startPlayback(of:fromStart:at:via:)``.
    @State var isStartingPlayback = false

    /// Whether the title that is starting up comes from a portal.
    ///
    /// **Only there to show the right state** (AP25, 2026-09-11). A portal takes the path
    /// over the bridge, and that costs seconds; all other sources deliver their address in
    /// one go.
    @State var isStartingViaPortal = false

    /// The person whose career currently lies over everything — **and the area it was
    /// opened from.**
    ///
    /// **The window lives here and not in the detail page**, and the reason is documented
    /// on the simulator (2026-08-12): there it lay **inside** the navigation path, and that
    /// evaluates the Menu button itself — a press did not close the window but the whole
    /// detail page. The catcher on the window was set correctly and still never received
    /// the button; the focus trace showed the focus sitting cleanly in the window.
    ///
    /// Here it lies over the entire frame — next to the navigation path instead of in it.
    /// In the player the same window worked from the start, and for exactly that reason:
    /// there is no path there that takes the button first.
    @State var shownPerson: Person?
    /// Where a title from the window leads. The window sits above all areas, but the path
    /// there belongs to the place one came from.
    @State var filmographyLocation: Spot = .media
    /// Counts up as soon as the window closes — the detail page takes its focus back from
    /// that. The rationale is at ``DetailView/filmographyToken``.
    @State var filmographyToken = 0

    /// Whether the sync from the sidebar is currently running — the icon there pulses as
    /// long as this is set.
    @State var isSyncing = false

    /// The language choice should also be reachable after sign-in — on tvOS there is no
    /// place for it in the system settings.
    let languages: LanguageSelection

    public init(
        source: JellyfinSource?,
        credentials: ServerCredentials?,
        languages: LanguageSelection,
        onSignOut: @escaping () -> Void,
        onAccountSwitched: @escaping (ServerCredentials?) -> Void,
        onAddAccount: @escaping () -> Void,
        start: AccountState.Area = .media
    ) {
        self.source = source
        self.credentials = credentials
        _animeRatings = State(initialValue: AnimeScores(rating: Self.animeRating))
        _destination = State(initialValue: Self.start(forItem: start))
        self.languages = languages
        self.onSignOut = onSignOut
        self.onAccountSwitched = onAccountSwitched
        self.onAddAccount = onAddAccount

        // **The three Home sources are in place before the first frame** (2026-09-23). Until
        // here ``onStart()`` set them — and `.task` runs only once the view is standing.
        // The source state known to ``ShellModels`` therefore changed right after startup,
        // ``ShellModels/home(…)`` created a **second** ``HomeModel``, and
        // `.id(ObjectIdentifier(home))` threw away the standing ``HomeView`` together with
        // its state. Home was built twice on every start; the first run fetched the catalog
        // over the line and was cancelled in the middle. How expensive that was depended on
        // the day's form of the sources — hence "sometimes fast, sometimes not".
        //
        // **None of the three needs an `await`.** They are constructions over the list
        // catalog and the Keychain; they stood there only because they need
        // ``playlistStore`` and that is a `@StateObject`.
        //
        // **The list catalog is built once and passed on three times.**
        // ``PlaylistStore/onDevice(…)`` returns a **new** one on every call; a second one
        // next to it would learn nothing of the first one's writes. Exactly this kind of
        // second catalog was the finding on the phone, "the channel list that arrived only
        // appears at the next start".
        //
        // Counter-check: ``startSourcesStandBeforeTheFirstFrame()``.
        // **Through the window of the active profile** (on-device test build 1332,
        // 2026-09-27, findings 1 and 3): the lists live on the device, but only those of the
        // profile are seen and played — the same calculation as on the phone
        // (``Flows/ChannelListView``).
        let listen = ChannelListView.set(PlaylistStore.onDevice())
        _playlistStore = StateObject(wrappedValue: listen)
        _liveLibrary = State(initialValue: LiveLibrary(store: listen))
        _vodSource = State(
            initialValue: ProviderSource(XtreamVODSource(store: listen), ledger: FileStore()))
        _portalSource = State(initialValue: Self.portalDataSource())
    }

    /// The areas of the **sidebar** — the app as a whole. The library is subdivided once
    /// more underneath via the pill; see ``MediaTabBar``.
    enum Section: Hashable {
        /// The library with its own pill inside.
        case media
        case search, live, settings
        /// **A separate path for Movies & Series at the provider.** It leads its own detail
        /// pages with its own source; stacked on the library's path, the detail page asked the
        /// media server for a title it does not know.
        case vod
        /// **And for the same reason a separate one for the portals.** Their identifiers are
        /// addresses of the bridge; stacked on the library's path, the detail page asked
        /// Jellyfin for `serieshub|…`.
        case portals

        /// For the navigation path: every library area keeps its own, so that a switch does
        /// not discard it.
        static func of(_ media: MediaTabBar.Section) -> Section { .media }
    }

    /// **Who owns a navigation path:** area *and* provider.
    ///
    /// An area alone is not enough. "Portals" is an area, but Serieshub and Animehub
    /// are two places inside it — each with its own levels that have nothing to do with
    /// each other. The same applies to the providers under "Movies & Series".
    ///
    /// The full rationale is at ``paths``.
    struct Spot: Hashable {
        let area: Section
        /// The provider within the area — empty where there is only one.
        let id: String

        init(area: Section, id: String = "") {
            self.area = area
            self.id = id
        }

        /// The library together with the pill — one place, because a pill switch should not
        /// discard the path (``Section/of(_:)``).
        static let media = Spot(area: .media)
        static let search = Spot(area: .search)
    }

    /// Which place an **entry** belongs to — or `nil` for the library.
    ///
    /// **The fourth edition of the same bug** (2026-08-15, 2026-08-23, and on 2026-08-28 twice
    /// in a row): an entry was opened at the wrong place, and the detail page then asked
    /// the media server for an identifier it has never seen —
    /// `serieshub|arrow:2012|…`. The TV then shows "The server reports a fault", while
    /// the same title opens flawlessly through its portal.
    ///
    /// That the identifier itself carries the answer is no coincidence: it leads with the
    /// portal in its first part, precisely so that an entry never becomes homeless. That
    /// is why the rule is here and not in every callback that opens entries — there are
    /// four of them by now.
    static func location(forItem item: MediaItem) -> Spot? {
        // An Xtream identifier has the same form (`xtream|…|…`) — ask the origin first.
        guard Origin.forItem(identifier: item.id) == .portals, let identifier = PortalItemID(item.id)
        else { return nil }
        return Spot(area: .portals, id: identifier.portal)
    }

    /// Which place stands behind a sidebar target.
    ///
    /// **Never `nil`**, and that is the difference to the version of 2026-08-26: that one
    /// returned nothing for Live, Search, Favorites, Sport and Settings, and the reset,
    /// which depended on two places, therefore did not kick in on any path across one of
    /// these areas. Every area has a place; where there are no providers, its identifier
    /// is empty.
    ///
    /// Not `private`, so that the mapping can be tested: yesterday's attempt went to the
    /// device untested — and did not hold.
    static func location(of destination: AppSidebar.Destination) -> Spot {
        switch destination {
        case .portals: Spot(area: .portals)
        case .portalProvider(let id): Spot(area: .portals, id: id)
        case .vod: Spot(area: .vod)
        case .vodProvider(let id): Spot(area: .vod, id: id)
        case .search: .search
        // Live, Favorites, Sport, sync and Settings keep no path of their own — they open no
        // detail pages over a stack. What they select ends up on the library's path, as it
        // always has.
        case .media, .jellyfin, .live, .liveGroup, .liveProvider, .liveProviderGroup,
            .favorites, .sport, .settings, .sync, .accounts:
            .media
        }
    }

    public var body: some View {
        mainContent.environment(animeRatings)
    }

    @ViewBuilder
    var mainContent: some View {
        // Sidebar and content **side by side**, not on top of each other.
        //
        // That is the whole trick: if the bar lies to the left of the content, "left" is
        // actually left, and the focus movement follows from the arrangement. The previous
        // version used the system bar, which lies over the content — there every movement
        // had to be forced, and that is exactly where it got stuck.
        // Bar and content are **siblings** in the same HStack. That is not a question of
        // style but the prerequisite for the focus movement to work: tvOS tells apart only
        // elements that lie next to each other reliably.
        //
        // An intermediate step had put the bar into an `overlay` so that the content stays
        // still while it unfolds. The price was too high — one could no longer get out of the
        // bar, because overlay and content lie in separate layers and are not neighbours.
        // Better a picture that moves aside than a bar that lets nobody go.
        HStack(spacing: 0) {
            // **Search gets the full picture, everything else gets the bar.**
            //
            // The reason is not taste but ownership: the search field, the keyboard row and the
            // hint about switching keyboards belong to tvOS and are drawn across the full WINDOW
            // width — not inside our view. They therefore cannot be shifted with any spacing or
            // edge setting; that was tried three times without success. If a sidebar sits next to
            // them, two owners fight over the same area: the keyboard row begins flush with the
            // bar, and the hint is cut off on the right.
            //
            // Apple solves it the same way — Search there is a full-screen area of its own. The
            // Menu button leads back, as everywhere else.
            // **Always the full screen height, independent of the neighbour** (2026-09-13). The
            // bar took its height from the row, and that depended on the content next to it:
            // library and portals ignore the safe area, Settings does not — and when switching
            // there, sync, account and gear wheel moved up by sixty points. A bar that ends
            // somewhere else per area is not a bar. The height calculation
            // (``AppSidebar/maximumVisibleGroups``) assumes the full screen height anyway.
            if destination != .search { sidebar.ignoresSafeArea(edges: .vertical) }

            content
                // **Newly tagged with every rule state** (counter-check AP45, B4): Search and
                // Favorites hold their model as a `@StateObject` together with the filter.
                .id(ruleState)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // **Disabled while the career lies over it** — page AND bar. The catcher in the
        // window alone is not enough: tvOS picks its target by position, and on the left
        // there is a bar that no navigation path disables. That is exactly where the focus
        // fell (viewer finding 2026-08-12: "click left in Movies, and the cursor jumps out of the
        // view"). What is disabled is not even considered as a target.
        .disabled(shownPerson != nil)
        // **And the window above it, outside of both.** As an overlay over the whole frame:
        // it does not hang on the disabled subtree — otherwise the window would be disabled
        // too — and it lies next to the navigation paths instead of in one of them.
        .overlay {
            if let person = shownPerson {
                let context = filmographyContext(in: filmographyLocation)
                if let context {
                    FilmographySheet(
                        person: person,
                        source: context.source,
                        library: context.library,
                        onOpen: { itemID in
                            // Close first, then open: if the window stayed, it would lie over the page that just
                            // called it.
                            shownPerson = nil
                            context.open(itemID)
                        },
                        onClose: {
                            shownPerson = nil
                            filmographyToken += 1
                        },
                        // The trailer of a foreign title from the short profile (AP78) runs in the wrapper's
                        // one player — like every other title, and not in a second cover over the sheet.
                        onPlay: { target in
                            playingSource = source
                            playing = target
                        }
                    )
                    .transition(.opacity)
                }
            }
        }
        .background(ColorRole.reason.color)
        // The outer frame may take all edges: the sidebar sits in it at the far left and
        // begins at the screen edge. What needs the spacing to the left is the content next to
        // it — and that handles it itself.
        .ignoresSafeArea()
        // The player lies over everything and in ONE place, not per area. Otherwise it would
        // exist several times, and on an area switch the sound would keep playing while the
        // picture disappears.
        //
        // Only for the TV: `fullScreenCover` does not exist on the Mac, and the checks of
        // this package run there. Without the condition the package no longer compiles on
        // macOS — and with that not a single check would run any more.
        // See ``homeVideoChoice`` — the one place for the popup, as with the player: home
        // videos are reachable from Home, grid and Search, and three dialogs in three places
        // drifted apart.
        // The answer to the press while the address is being fetched (AP5 · B1).
        .overlay {
            if isStartingPlayback {
                ZStack {
                    ColorRole.reason.color.opacity(0.55).ignoresSafeArea()
                    if isStartingViaPortal {
                        // **Instead of a spinner, it shows what is happening right now** (AP25, 2026-09-11).
                        // A portal takes the path over the bridge, and that costs seconds;
                        // ``StepwiseFallback`` says so in the head of this file: whoever reads what is
                        // happening waits — whoever sees a spinner presses Back from second eight. The
                        // walkthrough counted 13 of 54 selection presses repeated within two seconds.
                        //
                        // **The `.load` form and no focus target of its own** — ``StateBlock`` draws only
                        // spinner and sentence for it. A focus target would hold the button while the app is
                        // working.
                        StateBlock(state: .portalFetchAddress)
                            .frame(maxWidth: 760)
                    } else {
                        LoadingBand()
                    }
                }
                // Without hit testing: it lies over the controls but consumes no press — the way out
                // remains the Menu button.
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: isStartingPlayback)
        // **The certificate question during operation** (AP39, 2026-09-20).
        //
        // The same dialog exists in the setup's Jellyfin sheet (``JellyfinConfirmView``), and until
        // 2026-09-20 it existed **only** in the old sign-in: whoever set up their server anew after setup got "No answer" from then on,
        // while the fingerprint sat in the mailbox. In a home lab, rebuilding is not an edge
        // case.
        //
        // **The same wording as in setup**, and the known digest is shown below it if there is
        // one — a *changed* certificate is the warning the procedure was built for, an unknown
        // one in the home network is the normal case.
        .confirmationDialog(
            Text(app: "cert.title"),
            isPresented: Binding(
                get: { certificatePrompt != nil },
                set: { if !$0 { certificatePrompt = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button {
                guard let query = certificatePrompt else { return }
                try? CertificateTrustStore().trust(query.fingerprint, for: query.host)
                CertificatePrompt.shared.answer(query)
                certificatePrompt = nil
                // The sync is the "again" here: it queries both sources anew, and now the branch that
                // accepts the confirmed certificate takes effect.
                syncNow()
            } label: {
                Text(app: "cert.trust")
            }
            Button(role: .cancel) {
                if let query = certificatePrompt { CertificatePrompt.shared.answer(query) }
                certificatePrompt = nil
            } label: {
                Text(app: "common.cancel")
            }
        } message: {
            // The fingerprint in groups of four — in one piece it cannot be compared from three
            // metres with what is on the computer, and that comparison is the point of the whole
            // thing.
            Text(
                verbatim: AppLanguageSetting.text("cert.explain") + "\n\n"
                    + (certificatePrompt?.fingerprint.readable ?? "")
                    + (certificatePrompt?.known.map {
                        "\n\n" + AppLanguageSetting.text("cert.changed") + "\n"
                            + $0.readable
                    } ?? "")
            )
        }
        .confirmationDialog(
            Text(app: "player.refused"),
            isPresented: Binding(
                get: { playbackRefusal != nil },
                set: { if !$0 { playbackRefusal = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(role: .cancel) {
                playbackRefusal = nil
            } label: {
                Text(app: "common.ok")
            }
        } message: {
            Text(verbatim: playbackRefusal ?? "")
        }
        .confirmationDialog(
            Text(verbatim: homeVideoChoice?.title ?? ""),
            isPresented: Binding(
                get: { homeVideoChoice != nil },
                set: { if !$0 { homeVideoChoice = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let video = homeVideoChoice {
                if video.progress?.isResumable == true {
                    Button {
                        Task { await startPlayback(of: video) }
                    } label: {
                        Text(app: "detail.resume")
                    }
                }
                Button {
                    Task { await startPlayback(of: video, fromStart: true) }
                } label: {
                    Text(app: "detail.restart")
                }
                Button {
                    // Through the Home model, not directly to the source: its path switches the shelves
                    // immediately and then carries the note to the server — otherwise the card would stay
                    // unchanged after the press.
                    let model = models.home(
                        source: source, provider: vodSource, portals: portalSource,
                        channels: liveLibrary, anime: anime, rule: rule,
                        surface: surface)
                    Task { await model.toggleWatched(for: video) }
                } label: {
                    Text(app: video.isWatched ? "detail.markUnwatched" : "common.markWatched")
                }
            }
        }
        #if os(tvOS)
            // The player does not give the focus back; the area takes it.
            //
            // **And here — and only here — what the playback changed is refreshed** (roadmap
            // AP3). This binding is the only place that knows the player has just closed; the
            // views only know that they are back. Which identifiers are affected is told by
            // ``PlaybackRefresh/staleIDs(after:)``, and what follows from that is known to the
            // source.
            .onChange(of: playing) { previous, current in
                // **A channel starts: the schedule's self-refresh stops** (AP96, Gegenprüfung
                // MUSS-1) — it would load the guide beside the stream over the provider's only
                // connection.
                if current != nil { sportKeeper.stopFetch() }
                guard current == nil, let previous else { return }
                liveFocusToken += 1
                let stale = PlaybackRefresh.staleIDs(after: previous)
                // **Only the media server remembers where one was.** A channel has no state, a
                // provider catalog does not keep one.
                if let source { Task { await source.refreshAfterPlayback(ids: stale) } }
                // The Favorites reload as well (on-device finding 2026-08-16: "Reset not possible"):
                // their tiles carried the state from BEFORE playback — a freshly watched title had no
                // progress on its tile, so neither a bar nor the long-press reset, although resuming
                // had long worked.
                favoritesReloadToken += 1
            }
            // **Back from the Picture-in-Picture window** (AP8): the system wants the full
            // screen, the holder names the target, the view comes back — with the holder's engine
            // and model, see ``PlayerScreen``.
            .onReceive(PictureInPictureKeeper.shared.$restoreRequest) { request in
                guard let request else { return }
                PictureInPictureKeeper.shared.restoreRequest = nil
                Task { await restore(request) }
            }
            .fullScreenCover(item: $playing) { target in
                PlayerScreen(
                    target: target,
                    // **The source of the TARGET, not of the house.** The media server always stood here —
                    // also for provider titles and channels. The player then asked Jellyfin for
                    // identifiers like `…#movie#821479#mkv` (`badRequest` in every trace), and the
                    // repackager fallback fetched an address into nowhere from the server (on-device
                    // finding 2026-08-15, evening: "VOD content no longer plays at all").
                    source: playingSource,
                    quality: StreamQuality.load(from: SecureStore()),
                    interfaceLanguage: languages.currentCode,
                    neighbourChannel: target.kind == .live ? neighbourChannel(from:offset:) : nil,
                    live: target.kind == .live ? livePlayerContext : nil,
                    // Also while the film is running: whoever recognises a face does not want to leave
                    // playback first just to look it up.
                    filmography: filmographyContext(in: .media),
                    // Read and set at the channel list, not in the player: it carries the mark, and the
                    // mark survives a reload there. Explicitly `@MainActor @Sendable`, as the parameter
                    // requires: from the switch expression with `nil` Swift does not infer the isolation
                    // otherwise and warns of data races that cannot exist here.
                    channelFavorite: target.kind == .live
                        ? { @MainActor @Sendable in
                            playingChannel.map(playlistStore.isFavorite) ?? false
                        } : nil,
                    setChannelFavorite: target.kind == .live
                        ? { @MainActor @Sendable wanted in
                            guard let channel = playingChannel else { return }
                            playlistStore.setFavorite(wanted, for: channel)
                        } : nil,
                    mayPlay: mayPlay
                )
            }
        #endif
        // **Every change to the channel lists discards the Live catalog.** The discarding was
        // built (``LiveLibrary/invalidate()``) — only nobody called it: a deleted or switched-off
        // list therefore kept broadcasting until the app restarted, and deleting in Settings
        // looked as if it did not take effect (roadmap P6). `dropFirst`, because `@Published`
        // delivers the catalog once immediately on sign-in — that would be a discard before
        // the first load.
        // **And a profile switch too** (on-device test build 1332): the window of the catalog
        // (``Flows/ChannelListView``) then shows other lists; the remembered Live
        // catalog and the bar's groups belonged to the previous profile.
        .onReceive(NotificationCenter.default.publisher(for: ProfilePointer.switched)) { _ in
            // **The CL-Server follows every switch** (finding 2026-11-09), not only those through
            // the switcher: its key lives in the profile, and a bridge built before the switch
            // keeps asking with the old one — or with none.
            followPortalHeader()
            playlistStore.objectWillChange.send()
            Task {
                await liveLibrary?.invalidate()
                await loadLiveGroups()
            }
        }
        .onReceive(playlistStore.$playlists.dropFirst()) { _ in
            Task {
                await liveLibrary?.invalidate()
                // And the sidebar afterwards: its groups are a copy of the names and would otherwise
                // know nothing of the discarding — the groups of the deleted list would stay there
                // until the next unfolding.
                await loadLiveGroups()
            }
        }
        // **Live and the library remember the last group** (user request 2026-08-07): whoever
        // jumps from another area to "Live" or "Movies & Series" lands directly in the
        // group visited last — together with the bar unfolded, because the unfolding follows
        // the selection. Whoever, on the other hand, deliberately goes up from a group to the
        // area (Menu button) gets the overview: otherwise there would be no way left to it,
        // the jump would catch one right away again.
        // **Bar and pill show the same thing** (AP59 N5): "Jellyfin" sets the pill to a
        // library, "Home" to the Home screen — and whoever switches in the pill, the bar
        // follows. Otherwise "Jellyfin" would light up above Home.
        .onChange(of: destination) { _, fresh in followSidebar(fresh) }
        .onChange(of: media) { _, fresh in followPill(fresh) }
        .onChange(of: destination) { previous, current in
            // **A press on "Live" is a jump, not a state.**
            //
            // The note records that a jump happened. It is emptied on every target change and set
            // again right afterwards when the jump takes place — the order is right because it is
            // set only after the change. Whoever leaves the channel thereby ends up in the
            // overview area and not back in the channel; whoever leaves the area and later goes
            // to "Live" again jumps again.
            //
            // **Since 2026-09-04 only when leaving the Live family** (F-041): every target change
            // within Live — group, provider — emptied the note, and the area jumped back into the
            // channel the viewer had just come from. In between stood the spinner.
            Diagnostics.verbose("Target: \(previous) → \(current)")
            if !Self.isLiveFamily(current) {
                liveJumpsDone.removeAll()
            }

            // **The reset for the provider switch used to be here — it has been dropped without
            // replacement** (2026-08-28). It emptied the area's path as soon as two targets of the
            // same area named different providers, and for that it required that BOTH targets have
            // a place. `location(of:)` returned `nil` for Live, Search, Favorites, Sport and Settings,
            // though: Serieshub three levels deep → Live → Animehub produced no reset, the old
            // path stayed.
            //
            // Since ``paths`` is kept per **place**, there is nothing to reset: every provider has
            // its own path, and it stays with it even across an excursion into another area.
            //
            // Whoever leaves Settings may have reordered or hidden groups — the sidebar catches up
            // immediately, from the remembered catalog, without a new request.
            if previous == .settings {
                profile.load()
                lock.load()
                Task { await loadLiveGroups() }
                // The portals too: in the workshop one may have been switched on or off while the app
                // was running.
                Task { await loadPortals() }
            }
            switch current {
            case .liveGroup(let name):
                try? SecureStore().set("group|" + name, for: Self.lastLiveKey)
            case .liveProvider(let provider):
                try? SecureStore().set("provider|" + provider, for: Self.lastLiveKey)
            case .liveProviderGroup(let provider, let group):
                try? SecureStore().set(
                    "providerGroup|" + provider + "|" + group, for: Self.lastLiveKey)
            case .vodProvider(let id):
                try? SecureStore().set(id, for: Self.lastVODKey)
            case .portalProvider(let id):
                try? SecureStore().set(id, for: Self.lastPortalKey)
            case .live:
                // **Only providers now, no more groups.**
                //
                // Here lay the reason for "I always end up at HEVC" (viewer finding 2026-08-11, at night):
                // there were **two** memories of the same question. This one only remembers what was
                // selected in the **sidebar**, and it overruled the other — whoever changed the group
                // in the Live area still ended up, on the next opening, at the group they had once
                // chosen in the bar.
                //
                // The Live area now remembers the group itself, and on **every** change — also the one
                // from the sidebar. Its memory is thereby always the more recent one, and this one has
                // become superfluous. For providers it remains: they are a view identity and not merely
                // a filter.
                guard !Self.isLiveFamily(previous),
                    let stored = storedLiveDestination(),
                    Self.isProviderDestination(stored)
                else { break }
                destination = stored
            case .vod:
                // **On the list, not on the category** (2026-08-22): the category is now remembered by the
                // area itself, separately per kind — see ``VODMemory``. The same change as for "Live",
                // and for the same reason: two memories of the same question overrule each other.
                guard !Self.isVODFamily(previous),
                    let id = try? SecureStore().value(for: Self.lastVODKey),
                    vodProviders.contains(where: { $0.id == id })
                else { break }
                destination = .vodProvider(id)
            default:
                break
            }
        }
        // **The way back from the Home screen.** The Top Shelf extension opens titles as
        // `cinelounge://item/<identifier>`; here the title is fetched completely once and
        // opened through the same branching point as every other selection — so home videos
        // get their popup from there too instead of a detail page. An unknown or deleted
        // target fizzles out silently: the app simply stands where it stood.
        #if os(tvOS)
            .fullScreenCover(item: $lockedTitle) { title in
                LockedDoorView(title: title) { lockedTitle = nil }
            }
            // **The Menu button closes the sheet by itself** — a full screen on tvOS has this way
            // back built in, and a catcher of our own would take it away from it.
            .fullScreenCover(isPresented: $showsAccountSwitcher) {
                if isSwitcherBehindDoor {
                    ParentalControlsDoor("kontowechsel") { accountSwitcher }
                } else {
                    accountSwitcher
                }
            }
        #endif
        .onOpenURL { url in
            guard url.scheme == "cinelounge", url.host() == "item" else { return }
            let id = url.lastPathComponent
            guard !id.isEmpty, id != "/" else { return }
            // **Across all sources** (2026-09-28): until then only the media server fed the Top
            // Shelf extension, and a deep link meant only it. Since the shelf also carries IPTV
            // VOD and CL-Server, ``AggregateSource`` forwards the identifier to its origin. An
            // unknown target still fizzles out silently.
            let source = aggregateSource
            Task {
                guard let item = try? await source.item(id: id) else { return }
                destination = .media
                open(item, in: .media, using: source)
            }
        }
        .modifier(
            ChildGuard(
                active: profile.active, surface: surface, rule: rule,
                destination: $destination,
                reread: {
                    // **Also the session, if a remote move has relocated the active profile** (strand F)
                    // — rationale at ``ProfileModel/loadAfterArrival()``. First the rule, then the source,
                    // as with the switch by hand (M1).
                    let episode = profile.loadAfterArrival()
                    lock.load()
                    // **And the portals, when the head has moved** (strand G) — also with `.remains`: the
                    // session hangs on the media server, the head on the portal person, and the two do not
                    // switch together.
                    followPortalHeader()
                    if case .migrate(let credential) = episode { onAccountSwitched(credential) }
                },
                discard: {
                    // Counter-check AP45, B4 — rationale at ``ChildGuard``. The target stays where it is
                    // allowed (A2-1).
                    paths = [:]
                    media = .home
                    discardRunning()
                    destination = ChildGuard.target(
                        afterDiscarding: destination, rule: rule)
                })
        )
        // **The shelf on the Home screen follows the same state** (AP52) — rationale at
        // ``HomeShelf``.
        .modifier(ShelfGuard(state: ruleState, portals: portalSource))
        .task { await onStart() }
    }

    // The documentation of `liveArea` together with its `@ViewBuilder` used to be here,
    // after the function itself had been moved further down. The orphaned attribute
    // attached itself to the next declaration — `loadLiveGroups` — and its `return`
    // triggered the warning "result builder disabled" on every rebuild. Attributes belong
    // to their function, not to their neighbour.

    /// The last visited Live group and VOD category — store keys.
    static let lastLiveKey = "sidebar.lastLive"
    static let lastVODKey = "sidebar.lastVOD"
    /// The portal opened last — so that "Portals" leads back there.
    static let lastPortalKey = "sidebar.lastPortal"
    /// The focus anchor of the portal selection when no portal is reachable.
    static let portalsEmptyAnchor = "portals-none"
    static let vodCategoriesKey = "sidebar.vodCategories"
    /// A separate place, because the content is a different one: the kind is part of it
    /// here. The old key stays so that a rollback loses nothing.
    static let vodLibrariesKey = "sidebar.vodLibraries"

    static func isLiveFamily(_ destination: AppSidebar.Destination) -> Bool {
        switch destination {
        case .live, .liveGroup, .liveProvider, .liveProviderGroup: true
        default: false
        }
    }

    static func isVODFamily(_ destination: AppSidebar.Destination) -> Bool {
        switch destination {
        case .vod, .vodProvider: true
        default: false
        }
    }

    static func isPortalFamily(_ destination: AppSidebar.Destination) -> Bool {
        switch destination {
        case .portals, .portalProvider: true
        default: false
        }
    }

    /// The anchor for the empty signpost — see ``vodArea``.
    static let vodEmptyAnchor = "vod-leer"

    /// What the focus in the signpost points at.
    @FocusState var vodFocus: String?

    /// A list in the signpost: provider identifier, name, number of its categories.
    struct VODList: Identifiable {
        let id: String
        let name: String
        let categories: Int
    }

    /// **All set-up catalogs as one source** — for everything that does not explicitly mean
    /// the media server.
    ///
    /// Calculated and not stored: the three sources are `@State` of this view and arise only
    /// once their credentials are in place. A collective source remembered at build time
    /// would carry the gaps of that time.
    var aggregateSource: AggregateSource {
        AggregateSource(jellyfin: source, provider: vodSource, portals: portalSource)
    }

    /// The channels from which the player switches.
    ///
    /// **The same catalog the Live area shows**, and not a second one: whoever has opened a
    /// group wants to keep switching within it and not through all 5389 channels. What is
    /// hidden stays out — otherwise it would be reachable after all through the detour of
    /// switching, and the setting for it would have no effect.
    @State var liveChannels: [Channel] = []

    @ViewBuilder
    var content: some View {
        switch destination {
        // **"Jellyfin" is the same surface as "Home"** (AP59 N5) — only with the pill on a
        // library; the switch for that is at ``followPill(_:)``.
        case .media, .jellyfin:
            mediaShell
                // Always attached as an overlay, so that the view identity of ``mediaShell`` stays put as
                // the anchor comes and goes — an `if` around the whole branch would throw its state away.
                // The anchor itself lives only during the return from Search.
                .overlay(alignment: .topLeading) {
                    if returningFromSearch {
                        FocusAnchor(id: Self.searchReturnAnchorID, focus: $shellFocus)
                    }
                }
                // **The Menu button leads out step by step, not at once out of the app** (finding of the
                // test days): from a detail page back, from the grid up into the pill, from the pill into
                // the sidebar. Only whoever presses once more there leaves the app — the bar lies outside
                // this branch, its press passes through to tvOS. Unconditionally attached (see the trap at
                // ``AppSidebar``); the detail branch is part of the body because this catcher would
                // otherwise pre-empt the navigation stack's return and the way back from the detail page
                // would be cut off.
                //
                // **Which step is next is decided by a rule since AP2** and no longer by a chain of `if`s
                // here: ``FocusRules/mediaLadder``. The occasion was the provider library, in which the
                // same staircase was missing — and a second, similar solution beside it would have been
                // exactly the state the bug came from.
                .onExitCommand {
                    switch FocusRules.stepOut(
                        along: FocusRules.mediaLadder, pending: mediaExitSteps
                    ) {
                    case .detailPage:
                        if var path = paths[Spot.media], !path.isEmpty {
                            path.removeLast()
                            paths[Spot.media] = path
                        }
                    case .pill:
                        // **First wait, then assign** — the same pattern as on the return from Search: an
                        // immediate assignment is overwritten by the system's running focus assignment and
                        // demonstrably landed on "Home" instead of the active tab — whereupon the pill switched
                        // the area right away.
                        Task {
                            try? await Task.sleep(for: .milliseconds(120))
                            pillFocus = media
                        }
                    default:
                        Task {
                            try? await Task.sleep(for: .milliseconds(120))
                            sidebarFocus = destination
                        }
                    }
                }
        case .search:
            navigating(.search) {
                SearchView(
                    // **The portals come along** (AP29, 2026-09-11). They were missing here, and only here:
                    // the bridge has always run `search(text:)` across all portals at once. Whoever had set up a
                    // portal got "No results" on the TV above a catalog they could see.
                    model: SearchModel(
                        source: source, vod: vodSource, portals: portalSource,
                        // **The channels come along** (B4, 2026-09-26) — from the store, without a fetch; a hit
                        // plays through ``open(_:in:using:playFrom:)`` and thereby through the filter.
                        channels: liveLibrary.map { library in
                            { @Sendable in await library.downloadedChannels() }
                        },
                        rule: rule, surface: surface),
                    onSelect: { item in
                        open(item, in: .search)
                    },
                    onPlayVOD: { item in
                        // As everywhere: a provider title plays directly — but not past the filter (counter-check
                        // AP45).
                        guard let vod = vodSource, rule.scope.opens(item)
                        else { return }
                        openProviderTitle(item, via: vod, stayIn: .search)
                    }
                )
            }
            // **The Menu button has to be intercepted here.**
            //
            // Otherwise it leaves the app. On tvOS it leads out to the Home screen at the topmost spot
            // — and since Search lies in full screen, it is exactly there: the sidebar, over which one
            // would otherwise have got away, is no longer in this area. Full-screen mode thus removed
            // the way back as well, without that being noticed during the rebuild.
            //
            // Back now leads into the library, the area one comes from.
            .onExitCommand {
                // **First close the detail page, then the area** (on-device finding 2026-09-30: "when I choose
                // a content item in Search and go back, I no longer get into the search mask"). This catcher
                // lies around the whole stack and took the button also over an open detail page: the area
                // switched to the library, the path stayed — and every later search opened the old page
                // instead of the field, until restart. The library handles it the same way
                // (``FocusRules/mediaLadder``, step `.detailPage`).
                if var path = paths[Spot.search], !path.isEmpty {
                    path.removeLast()
                    paths[Spot.search] = path
                    return
                }
                destination = .media

                // **With an explicit focus handoff into the content** — rationale at
                // ``returningFromSearch``. The waiting times follow the pattern of the sidebar (see its
                // group focus): the first lets tvOS finish its own focus assignment before the assignment
                // comes — whoever assigns earlier is overwritten by it. The second gives the anchor time to
                // carry the focus safely before it disappears and hands it to the content.
                returningFromSearch = true
                Task {
                    try? await Task.sleep(for: .milliseconds(120))
                    shellFocus = Self.searchReturnAnchorID
                    try? await Task.sleep(for: .milliseconds(400))
                    returningFromSearch = false
                }
            }
        case .favorites:
            favoritesArea

        case .sport:
            sportArea

        // **A single provider needs no list in front of it** (AP59 N5): since the bar is
        // single-level, a choice between one single entry would be a press without a choice.
        case .vod:
            if vodProviders.count == 1, let sole = vodProviders.first {
                vodProviderArea(provider: sole.id)
            } else {
                vodArea
            }
        case .vodProvider(let id):
            vodProviderArea(provider: id)
        case .portals:
            if portals.count == 1, let onlyOne = portals.first {
                portalProviderArea(provider: onlyOne.id)
            } else {
                portalsArea
            }
        case .portalProvider(let id):
            portalProviderArea(provider: id)

        case .live:
            liveEntry(provider: nil)
        case .liveGroup(let name):
            // Every entry of the bar is now a real group. A distinction stood here for the row "All
            // groups", which carried a substitute identifier — it is gone with the row.
            liveArea(group: name)
        case .liveProvider(let provider):
            // A provider without group choice: all its channels, like "Live" — only limited to one
            // list.
            liveEntry(provider: provider)
        case .liveProviderGroup(let provider, let group):
            liveArea(provider: provider, group: group)
        // Unreachable: the sync entry is an action, not a selection — its button calls the action
        // and never sets the selection. The case is here only for the completeness of the
        // enumeration.
        // Unreachable, just like ``.sync``: both are actions whose button calls the action and never
        // sets the selection. The branches are here only so that the enumeration is complete.
        case .sync, .accounts:
            mediaShell
        case .settings:
            SettingsView(
                credentials: credentials,
                // **The second step of the Menu button** (AP26, 2026-09-11). The catcher has since sat in
                // ``SettingsView`` and no longer here: only the view knows whether the focus is in the
                // content or in the area list, and on exactly that hangs whether the button leads back one
                // step or out entirely. What remains here is the target — `sidebarFocus` lives here.
                onLeaveToSidebar: { sidebarFocus = .settings },
                languages: languages,
                onSignOut: onSignOut,
                // **The switch from profile management also** pulls the portals along — the same head, the
                // same guard (``PortalHeaderGuard``).
                onAccountSwitched: { credential in
                    followPortalHeader()
                    onAccountSwitched(credential)
                },
                onAddAccount: onAddAccount,
                onRatingsKeyChanged: { key in
                    ratingsClient = key.isEmpty ? nil : OMDbClient(apiKey: key, store: SecureStore())
                },
                onFilmographyKeyChanged: { key in
                    filmographyClient =
                        key.isEmpty
                        ? nil
                        : TMDbClient(
                            apiKey: key, language: languages.currentCode, store: SecureStore())
                },
                source: source,
                playlists: playlistStore,
                // The same catalog the sidebar shows — not a second fetch. The parameter was missing here,
                // and its default value `[]` made that invisible: the group list under "Live" stayed empty
                // permanently, its whole block was dead code. The default value is therefore gone.
                liveGroups: liveGroups,
                liveStock: { [liveLibrary, playlistStore] in
                    await (liveLibrary ?? LiveLibrary(store: playlistStore)).load().channels
                },
                portalSource: portalSource,
                // The same list the sidebar shows — no second fetch.
                portalLibraries: portalLibraries,
                // And the categories of the catalog likewise (2026-09-13) — without them the category
                // choice under "Appearance" never appeared.
                providerCategories: vodLibraries,
                portalAddress: portalSource?.bridgeAddress ?? "",
                // A change of the address rebuilds the source — otherwise the row above would show the new
                // address and the old one would be queried.
                onPortalBridgeChanged: { newBridge() },
                // The refresh button of a channel list: discard the catalog and reload the sidebar's
                // groups — the same two steps as when listening to the list stream further up.
                onPlaylistsRefresh: { @MainActor in
                    await liveLibrary?.invalidate()
                    await loadLiveGroups()
                    // **And the whole TV guide into the store** (roadmap P8.2): afterwards every programme comes
                    // from disk instead of from the network. The fetch is deliberately attached to this button
                    // — over a thin line it takes a while.
                    await liveLibrary?.syncGuide()
                }
            )
            // And the groups arrive even if the sidebar was never unfolded — otherwise the area shows
            // "Groups unknown" until one happens to unfold it. ``LiveLibrary`` remembers the result; on
            // the second opening of Settings this kick costs nothing any more.
            .task { await loadLiveGroups() }
        // **And back leads to the gear wheel, not out of the app.**
        //
        // Here the mistake weighs heaviest: whoever has typed in an access key and means "one level
        // back" loses the session along with the input. The same rule as for Sport and Live
        // (on-device finding 2026-08-16: "when I am in the list and click back, it jumps out of the
        // app"); Settings were built later and never received it.
        //
        // **The catcher moved to ``SettingsView`` on 2026-09-11** (AP26). It sat here because the
        // target `sidebarFocus` lives here — and that still holds, which is why it now goes in as a
        // callback. What could not be known here: **where the focus currently is.** Without that the
        // button led out in one step from every point, even from the middle of an area.
        //
        // **Two catchers would not be a solution but the mistake:** the inner one consumed the
        // button even with an empty body, and the outer one would never get its turn.
        }
    }

    /// Which kind of source a source is — **only a pointer since 2026-09-20.**
    ///
    /// The answer is in ``Origin/forItem(source:)``; by now it is also needed in library, search
    /// and detail page.
    static func sourceKind(from source: any ContentSource) -> DisruptionInterpretation.SourceKind {
        Origin.forItem(source: source)
    }

    /// Remembers a channel that was just selected — **in both places.**
    ///
    /// ``Core/LiveMemory`` (per list, via the identifier) leads "Live" back there;
    /// ``Flows/ChannelHistory`` (via the name, with time) carries "Recently Watched" at the top
    /// of the channel list and the channels in "Continue Watching" — both on the TV too since
    /// 2026-09-26 (B9, C5), the same list as on the phone.
    static func rememberChannel(_ channels: Channel) {
        LiveMemory.remember(channels.id, of: channels.playlistID, ledger: FileStore())
        ChannelHistory().memorize(channels.channelName)
    }

}

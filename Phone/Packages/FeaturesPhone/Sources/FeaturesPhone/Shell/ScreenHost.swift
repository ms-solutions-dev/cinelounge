import Core
import DesignSystemPhone
import Diagnose
import Downloads
import Flows
import Foundation
import ParentalControls
import ProfileKit
import SwiftUI

/// Builds the view for a tab root or a step on the stack.
///
/// Every ``ViewID`` has its branch in ``content``; what has none shows the scaffold there.
/// The sheets have their own switch in ``SheetHost``.
struct ScreenHost: View {

    let view: ViewID
    let model: ShellModel

    /// The stack slot this view comes from — `nil` for a tab root.
    ///
    /// **The payload hangs on it and not on the view kind.** Whoever fetched the request via
    /// ``ViewID`` got the one of the title opened last; see
    /// ``ViewPath``.
    let route: ViewPath?

    /// Whether this view sits in the ``DownloadsDrawer``.
    ///
    /// **Only the Back arrow depends on this, and explicitly not on
    /// ``ShellModel/drawer``.** The drawer can be open while you are long since in
    /// another tab and open the downloads from there via a state —
    /// then it goes through the stack, and an arrow to "Home" would claim a place
    /// you did not come from.
    var inDrawer = false

    /// The size class the shell is in — **needed here for the image widths
    /// with which the sources build their addresses.**
    ///
    /// **The address and the request must carry the same number.** The ``ImageLoader``
    /// keeps address **and** size in its key, and Jellyfin's `maxWidth` sits in the
    /// address: if the view fetched a header image at 760 points while the source
    /// still issued the address for 400 points, the larger image would not even come from the
    /// server — it would be scaled up anyway. That is why this file moves together with ``HeaderImage``,
    /// ``HeaderSpace`` and ``Wordmark`` or not at all.
    ///
    /// An `init` does not set it; the environment does — that is why it does not disturb the three
    /// own initializers.
    @Environment(\.horizontalSizeClass) var width

    /// The width at which ``SourceAssembly/playerSource(width:rule:)`` fetches its image —
    /// **the only header-box number in this file that does not move with the size class.**
    ///
    /// This image is not drawn in the app at all: it goes through
    /// ``LockScreen`` as `artworkURL` to "Now Playing" — lock screen,
    /// Control Center, AirPlay receiver. Their size depends on the **system** and not on
    /// the width of our window; under Stage Manager an iPad would get the
    /// *compact* class and thus a smaller cover image on a lock screen of unchanged size.
    /// It therefore stays with ``DesignSystemPhone/Metrics/headerBox``
    /// until someone names a number measured against the lock screen.
    static let lockImageWidth = Metrics.headerBox

    init(tabs: Tab, model: ShellModel) {
        self.view = tabs.root
        self.model = model
        self.route = nil
    }

    init(route: ViewPath, model: ShellModel) {
        self.view = route.view
        self.model = model
        self.route = route
    }

    init(view: ViewID, model: ShellModel, inDrawer: Bool = false) {
        self.view = view
        self.model = model
        self.route = nil
        self.inDrawer = inDrawer
    }

    /// The request of this stack slot.
    var job: PlaybackJob? {
        route.flatMap { model.navigator.job(zu: $0) }
    }

    /// Which series what is played from this page belongs to.
    ///
    /// **The tile knows first.** With Jellyfin an episode already carries its `SeriesId`
    /// along — see ``TileContent/series``.
    ///
    /// **Otherwise it depends on whether page and tile are the same thing.** A series page plays
    /// one of its episodes: tile and page carry different identifiers, and the page's
    /// is the series. An episode page plays itself, a movie likewise —
    /// both identifiers are equal, and `nil` comes out here.
    ///
    /// **Without this comparison it ran in a circle** (finding of 2026-09-07, on the device): the
    /// episode page is likewise `.detailPortal`, so it entered itself as its own
    /// series. The tile "Bloufeit" would afterwards have opened "1 - Mebik" again — with
    /// an additional field claiming that this was the series.
    func series(forItem tile: TileContent) -> String? {
        if let own = tile.series { return own }
        guard view == .detail || view == .detailPortal,
            let page = job?.identifier, page != tile.id
        else { return nil }
        return page
    }

    /// What the series is **called** that the played item belongs to.
    ///
    /// **Exactly the same caveat as with ``series(forItem:)``, and therefore the same question.**
    /// A name without the matching identifier would be a label without a target: the tile
    /// would be called "Bloufeit" and still open the episode. Where no series is set, no
    /// name is set either — that is the case of a movie or episode page where page and tile are
    /// the same thing.
    ///
    /// **The name of the page and not that of the tile** — see ``DetailView``.
    func seriesTitle(forItem tile: TileContent, page: String) -> String? {
        guard series(forItem: tile) != nil, !page.isEmpty, page != tile.title else {
            return nil
        }
        return page
    }

    /// Where a tapped tile leads.
    ///
    /// **One switch and not four** (finding of 2026-09-07): Home, Favorites, Search and
    /// the detail page asked the same question, and each answered it differently. Favorites
    /// knew the portal switch, Home did not — a portal title from
    /// Home therefore landed at the media server, which does not know its identifier.
    ///
    /// Three cases, in this order:
    ///
    /// * **A channel plays**, it has no detail page, it has an image.
    /// * **An episode leads to its series** — see ``TileContent/series``. The series
    ///   opens by itself at the episode in progress, ``DetailModel`` can already do that.
    /// * **Everything else** opens the detail page — which identifier goes there is decided by
    ///   ``series(forItem:)``.
    /// Which detail view belongs in **this** tab.
    ///
    /// **The view identifier says where you are — not who supplies the title.**
    /// ``ViewID/detailPortal`` carries the tab ``Tab/portals``; in the stack of the
    /// Home tab it is a foreign body claiming you are standing elsewhere. On 2026-09-07
    /// on the device: a portal title from "Continue Watching" could **no longer** be opened at all,
    /// while the same title opened via the Portals tab.
    ///
    /// **The source does not need the distinction.** ``AggregateDetailSource`` reads the
    /// origin from the identifier — the same rule as ``PlaybackJob/origin(zu:)``. The
    /// view kind never had any influence on it.
    var target: ViewID {
        view.tabs == .portals ? .detailPortal : .detail
    }

    /// What the long press on a tile wants to load.
    ///
    /// **Literally the same rule as in ``DetailView``** (`request(forItem:)` there) — and that
    /// is the point: a second request builder would be the place where the library loads
    /// a title differently from the page of the same title.
    ///
    /// **The scope is ``Extent/film``, even for a series.** A ``TileContent``
    /// does not say whether it means a movie or a season, and no shelf knows the season counts of a
    /// foreign series. That is not a wrong statement but a narrower one:
    /// whoever needs the season choice opens the tile — the downloads button is there, and it
    /// knows the open season. The long press is the shortcut for the regular case and
    /// not its replacement.
    ///
    /// **The origin comes from the same rule as the switch** (``AggregateDetailSource``):
    /// guessing again here would mean having two answers to the same question —
    /// and the wrong one would show a portal title resolution levels that do not exist there.
    static func downloadRequest(forItem tile: TileContent) -> DownloadRequest {
        DownloadRequest(
            identifier: tile.id, title: tile.title, beside: tile.beside, extent: .film,
            source: SourceKind(AggregateDetailSource.origin(tile.id)) ?? .jellyfin,
            // **The runtime sits on the tile and is passed through here.** Without it
            // the download sheet names no size — which is honest, but unnecessary: the
            // media server supplies it on every tile. For the portals it stays
            // `nil`, and that is their truth (measured at the bridge, 2026-09-09).
            runtime: tile.duration)
    }

    func openTile(_ tile: TileContent, origin: Catalog.Origin?) {
        // **The press is in the log before anything is decided.** On 2026-09-07 the
        // client reported "can no longer be pressed at all", and the log said nothing
        // — neither a fetch nor an error. Without this line it is impossible to tell
        // whether the touch did not arrive or whether the path after it led nowhere.
        Diagnose.step(
            .surface,
            "Tile pressed: \(tile.id.prefix(60)) · origin "
                + "\(origin?.rawValue ?? "unknown") · series \(tile.series ?? "—")")
        if origin == .channelList {
            model.navigator.show(
                .player, job: PlaybackJob(identifier: tile.id, origin: .channelList))
            return
        }
        let identifier = tile.series ?? tile.id
        model.navigator.show(target, title: identifier)
    }

    /// Plays a tile from "Continue Watching" in place (2026-10-01) — via
    /// the same play request as the Resume button of the detail page, with the series, so that
    /// the history leads back to it afterwards.
    func continueTile(_ tile: TileContent) {
        let location = tile.resumePosition
        Diagnose.step(
            .surface, "Continue Watching pressed: \(tile.id.prefix(60)) from \(Int(location)) s")
        model.start(
            PlaybackJob(
                identifier: tile.id, startAt: location > 0 ? location : nil, series: tile.series),
            from: location)
    }

    /// "Details" from Continue Watching: **the series, where it first has to be looked up** — as
    /// on the TV. If the source finds none, the tile opens as usual.
    func openToSeries(_ tile: TileContent, origin: Catalog.Origin?) {
        guard tile.series == nil,
            let source = SourceAssembly.detailContentSource(
                width: 1, headerWidth: 1, logoWidth: 1, rule: model.parentalControls.rule)
        else { return openTile(tile, origin: origin) }
        Task {
            if let series = await source.seriesReference(zu: tile) {
                Diagnose.step(.surface, "Details: series \(series.prefix(60)) found")
                model.navigator.show(target, title: series)
            } else {
                openTile(tile, origin: origin)
            }
        }
    }

    var body: some View {
        // **The path into the downloads is set here and nowhere else.**
        //
        // Six states name it — "For now to the downloads", "Open downloads" —, and until
        // 2026-09-08 none went there: ``StateView/secondaryAction`` was set at none
        // of the fourteen call sites, so ``StateBlock`` drew no button at all. Built like that it was right
        // — a button into nothing is worse than none —
        // and still a broken promise as soon as the downloads exist.
        //
        // **Here and not in ``ShellView``**, although it would stand even further up there: the
        // body of the shell is long, and the additional modifier has brought the compiler
        // over the time limit. This switch draws **every** view in which a
        // state occurs anyway; further up there would be nothing to gain.
        //
        // **`nil` as long as nothing is set up** — then the button stays away as before.
        content
            .environment(\.openDownloads, downloadsRoute)
            .environment(\.stateRoute, stateRoute)
    }

    /// The path for the loud buttons of the states — **the same place as the path into
    /// the downloads, and for the same reason**: this switch draws every view in which a
    /// state occurs. The mapping itself is in ``StateRoute``; the locks and the
    /// PIN question of the wayfinder apply as for every other path.
    var stateRoute: @MainActor (ActionTarget) -> Void {
        { [model] target in
            if target == .sync {
                Synchronization.shared.start()
            } else if let view = StateRoute.view(forItem: target) {
                model.navigator.show(view)
            }
        }
    }

    /// The path into the downloads — `nil` if there is none.
    var downloadsRoute: (@MainActor () -> Void)? {
        guard model.downloads != nil else { return nil }
        return { model.navigator.show(.downloads) }
    }

    /// Home itself — **moved out because it sits in a drawer.**
    ///
    /// The body of ``content`` is a chain of seventeen branches; indenting Home within it
    /// by two more levels has brought the compiler over the time limit.
    @ViewBuilder
    var home: some View {
        StartView(
            source: SourceAssembly.startSource(
                width: ImageSizes.pixels(
                    forItem: MetricsBoard.phone.poster.height, reference: ImageSizes.reference),
                headerWidth: ImageSizes.pixels(
                    forItem: MetricClass.headerBox(self.width), reference: ImageSizes.reference),
                logoWidth: ImageSizes.pixels(
                    forItem: MetricClass.headerBox(self.width), reference: ImageSizes.reference),
                rule: model.parentalControls.rule),
            ratings: SourceAssembly.ratingsSource(),
            catalogs: model.catalogs,
            // **Without this line "Arrange shelves" had no effect.** `StartModel` otherwise
            // falls back to `{ .preset }`, and order as well as hiding from the
            // settings never arrived — it went unnoticed because for the
            // client all switches were on.
            loadPreferences: { StartPreferences.load(from: FileStore(), forItem: ProfilePointer.active) },
            // **Which portals count in the shared shelves** (2026-09-07) — the
            // switch is in the portal settings, and it is read on every
            // load of Home, so that flipping it takes effect immediately.
            portalPreferences: { PortalPreferences.load(from: SecureStore()) },
            account: model.accountName,
            onAccountTap: { model.sheetState.open(.accountSwitch) },
            target: model.target,
            onFavoritesTap: model.toFavorites,
            // **The downloads are in the header of Home.** Five tabs are
            // the limit and five are taken; in this app the header is the
            // overflow — Favorites sits one row above it by exactly the same
            // rule. And Home exists in **every** setup, also with
            // "portals only", where the Library tab is missing (E13).
            // **It pulls open the same drawer as the swipe from the left edge**
            // (``EdgeSwipe``) — one place, one motion. Until 2026-09-08 it pushed the
            // view onto the stack, and then it came in from the right.
            onDownloadsTap: model.downloads == nil
                ? nil : { withAnimation(Motion.sheet) { model.drawer = true } },
            open: { tile, origin in openTile(tile, origin: origin) },
            resume: { tile, _ in continueTile(tile) },
            toSeries: { tile, origin in openToSeries(tile, origin: origin) },
            onTargetTap: { model.sheetState.open(.target) },
            // **"All catalogs" leads into the library and not to the playback target.**
            // Until 2026-09-12 the row called the same closure as the button in the
            // header, and that opened the target sheet.
            //
            // **Into the tab and not into a sheet here.** The register is a sheet
            // of ``LibraryScreen`` with its own state (`isIndexOpen`), not one
            // of the shell; `sheetState.open(.catalogChoice)` landed in the placeholder — tried
            // while building and reported immediately by `scripts/sheets.py`. And a
            // second register here would be a second choice of the same thing, which does not switch the
            // library's catalog. The row appears only with
            // ``StartModel/hasMultipleCatalogs`` anyway, so only when there is a library.
            tabPressed: { model.navigator.tabs = .library },
            // **The long press needs the same source as the detail page** — it
            // can `set(seen:)` and `set(favorite:)` and decides by the
            // identifier who is asked. The image widths do not matter here; the
            // commands fetch no image.
            commandSource: SourceAssembly.detailContentSource(
                width: 1, headerWidth: 1, logoWidth: 1,
                rule: model.parentalControls.rule),
            // **And "Download" in the same menu** (2026-09-09). The command appears only
            // where it does something — on a title that is not yet stored, and never on
            // a channel; the rule is at ``TileCommands/isDownloadable``.
            downloadState: { model.downloadState($0) },
            load: { model.openDownloadSheet(forItem: Self.downloadRequest(forItem: $0)) },
            rule: model.parentalControls.rule)
    }

}

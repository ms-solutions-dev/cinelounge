import Core
import DesignSystemPhone
import Diagnose
import Downloads
import Flows
import Foundation
import ParentalControls
import ProfileKit
import SwiftUI

/// The switch over all views.
extension ScreenHost {

    @ViewBuilder
    var content: some View {
        if view == .start {
            // **The downloads sit to the left of Home and not behind it.** Why
            // a drawer and not a step in the stack is explained at ``DownloadsDrawer`` —
            // in short: whoever pulls to the right fetches something that lies to the left, and a stack
            // pushes its view in from the right.
            //
            // **Without downloads it does not exist** — the same condition as for the button in the
            // header.
            DownloadsDrawer(pending: Bindable(model).drawer) {
                home
            } excerpt: {
                ScreenHost(view: .downloads, model: model, inDrawer: true)
            }
        } else if view == .library {
            LibraryScreen(
                source: SourceAssembly.catalogSource(
                    width: ImageSizes.pixels(
                        forItem: MetricsBoard.phone.poster.height, reference: ImageSizes.reference),
                    rule: model.parentalControls.rule),
                account: model.accountName,
                onAccountTap: { model.sheetState.open(.accountSwitch) },
                onFavoritesTap: model.toFavorites,
                open: { tile in openTile(tile, origin: nil) },
                // **The long press, since 2026-09-09** Without these three lines the
                // library does not attach its menu at all — see ``TileCommands``: a
                // menu with three ineffective commands would be worse than none.
                commandSource: SourceAssembly.detailContentSource(
                    width: ImageSizes.pixels(
                        forItem: MetricsBoard.phone.poster.height, reference: ImageSizes.reference),
                    headerWidth: ImageSizes.pixels(
                        forItem: MetricClass.headerBox(self.width),
                        reference: ImageSizes.reference),
                    logoWidth: ImageSizes.pixels(
                        forItem: MetricClass.headerBox(self.width),
                        reference: ImageSizes.reference),
                    rule: model.parentalControls.rule),
                downloadState: { model.downloadState($0) },
                load: { model.openDownloadSheet(forItem: Self.downloadRequest(forItem: $0)) }
            )
            .id(LibraryScreen.Rebuild(rule: model.parentalControls.rule, account: model.accountName))
        } else if view == .detail || view == .detailFilm || view == .detailPortal {
            DetailView(
                identifier: job?.identifier ?? "",
                source: SourceAssembly.detailContentSource(
                    width: ImageSizes.pixels(
                        forItem: MetricsBoard.phone.poster.height, reference: ImageSizes.reference),
                    headerWidth: ImageSizes.pixels(
                        forItem: MetricClass.headerBox(self.width),
                        reference: ImageSizes.reference),
                    logoWidth: ImageSizes.pixels(
                        forItem: MetricClass.headerBox(self.width),
                        reference: ImageSizes.reference),
                    rule: model.parentalControls.rule),
                external: SourceAssembly.ratingsSource(),
                people: SourceAssembly.careerSource(),
                rule: model.parentalControls.rule,
                // **The detail page passes its own identifier along as the series.** It is the
                // only place where the connection is known: from a
                // portal episode identifier like `serieshub:1-mebik:` the
                // series cannot be derived, and the bridge supplies none for an episode. The
                // history writes it along, and "Continue Watching" then leads to the
                // series instead of to a page with a runtime and nothing else.
                play: { tile, pageTitle in
                    model.start(
                        PlaybackJob(
                            identifier: tile.id, series: series(forItem: tile),
                            seriesTitle: seriesTitle(forItem: tile, page: pageTitle)),
                        from: 0)
                },
                // **The position was thrown away until 2026-09-06** The body read
                // `{ tile, _ in … }` — the second value was the start position, and "From the beginning"
                // and every chapter jump hang on it. Whoever had stopped at minute 17
                // landed at minute 17 again on the chapter jump.
                playFrom: { tile, location, pageTitle in
                    model.start(
                        PlaybackJob(
                            identifier: tile.id, startAt: location, series: series(forItem: tile),
                            seriesTitle: seriesTitle(forItem: tile, page: pageTitle)),
                        from: location)
                },
                open: { tile in
                    openTile(tile, origin: nil)
                },
                back: { model.navigator.back() },
                // **The downloads button asks the same management as the
                // downloads screen.** Two would know nothing of each other: the detail page
                // would show an outline while the downloads listed the same title as "loading".
                downloadState: { identifier in
                    model.downloads.map { DownloadState.forItem(.init(identifier), in: $0.downloads) }
                },
                // **Resolving goes through the same play request as when playing.** A
                // second resolution chain would be the place where downloads and player
                // drift apart — and you would only notice when a title plays
                // and cannot be downloaded.
                // **Pause and resume — nothing more.** Queuing runs through the
                // sheet, because scope and level are decided there.
                onDownloadsTap: { request in
                    model.downloads?.setEnabled(
                        identifier: request.identifier, job: request.job,
                        resolve: PlaybackJob(identifier: request.identifier, series: request.series))
                },
                // **Title and scope come from the page that knows them.** The switch
                // knows an identifier; a downloads list whose rows are called `jf-8dec87ad` is
                // a list nobody can read.
                queueDownload: { job, request, queueNew in
                    model.downloads?.create(
                        job, resolve: PlaybackJob(identifier: request.identifier, series: request.series))
                    // **The standing order starts only where a series stands behind it.** Without
                    // its identifier there would be nothing to top up for.
                    if let series = request.series {
                        model.downloads?.setQueueNewEpisodes(queueNew, forItem: series, for: job)
                    }
                },
                // **Only after the first finished download** — see
                // ``DownloadSheet/offersTopUp``.
                offersTopUp: model.downloads?.hasLocalDownloads ?? false,
                // **Asked only for portals** — Jellyfin and the provider have no
                // hosts, and a fetch for a list that does not exist would be
                // a wait without a result.
                hostSource: SourceAssembly.portalDataSource(
                    width: ImageSizes.pixels(
                        forItem: MetricsBoard.phone.poster.height, reference: ImageSizes.reference)
                    // **`@Sendable` explicitly on the closure.** `PortalContentSource` is Sendable,
                    // the closure built from `.map` was not — and a non-sendable
                    // closure that runs in a `Task` is exactly the warning this
                    // project does not let stand.
                ).map { source in
                    { @Sendable identifier in
                        PortalSourceChoice(try await source.host(zu: identifier))
                    }
                },
                // **"Language of this series", as on the TV** (AP58 G1, A9) — the same
                // portal source; the page shows the choice only for a portal series.
                languageSource: SourceAssembly.portalDataSource(
                    width: ImageSizes.pixels(
                        forItem: MetricsBoard.phone.poster.height, reference: ImageSizes.reference)),
                // **The same target as in the header and the same sheet.** The
                // detail page held its own until 2026-09-12 that nobody else
                // saw — and opened a sheet whose Apple TV row was permanently grayed out.
                target: model.target,
                onTargetTap: { model.sheetState.open(.target) })
        } else if view == .live {
            LiveView(
                // **Through the filter of the parental controls** (AP52): a child sees here only
                // the channels of its allow list — see ``KidsChannelSource``.
                source: SourceAssembly.channelSource(rule: model.parentalControls.rule),
                withSport: !model.parentalControls.rule.scope.isInChildMode,
                account: model.accountName,
                onAccountTap: { model.sheetState.open(.accountSwitch) },
                onFavoritesTap: model.toFavorites,
                // **Here and only here `.channelList` travels along.** A channel identifier
                // carries no feature by which it could be recognized, and is not meant to get one
                // — the Live tab is the place that knows it for certain.
                matches: { channels in
                    model.navigator.show(
                        .player,
                        job: PlaybackJob(identifier: channels.id, origin: .channelList))
                },
                // **A past broadcast as a recording** (A2) — the same player, the same
                // filtered source; only the request carries which broadcast.
                playRecording: { channels, broadcast in
                    model.navigator.show(
                        .player,
                        job: PlaybackJob(
                            identifier: channels.id, origin: .channelList, catchUp: broadcast))
                },
                // **Measured and not asserted** — see ``LocationMonitor``.
                location: model.locationMonitor.location,
                isPlaying: { model.navigator.current == .player })
        } else if view == .portals {
            PortalsView(
                source: SourceAssembly.portalDataSource(
                    width: ImageSizes.pixels(
                        forItem: MetricsBoard.phone.poster.height, reference: ImageSizes.reference)),
                account: model.accountName,
                onAccountTap: { model.sheetState.open(.accountSwitch) },
                onFavoritesTap: model.toFavorites,
                open: { tile in openTile(tile, origin: .portals) },
                resume: { tile in continueTile(tile) },
                commandSource: SourceAssembly.detailContentSource(
                    width: 1, headerWidth: 1, logoWidth: 1,
                    rule: model.parentalControls.rule),
                // **Also in the Portals tab** (2026-09-09): the long press did not yet work in Portals,
                // only in the Library. The load-bearing line is `load` — without it
                // "Download" is not even there.
                downloadState: { model.downloadState($0) },
                load: { model.openDownloadSheet(forItem: Self.downloadRequest(forItem: $0)) },
                width: ImageSizes.pixels(
                    forItem: MetricsBoard.phone.poster.height, reference: ImageSizes.reference),
                location: model.locationMonitor.location)
        } else if view == .favorites {
            // **The tab that was a placeholder until 2026-09-06** It was in the bar,
            // had an icon and a title — and no branch here. Whoever tapped it
            // got "favoriten · not built yet" together with three developer buttons.
            FavoritesScreen(
                sources: SourceAssembly.favoritesSources(
                    width: ImageSizes.pixels(
                        forItem: MetricsBoard.phone.poster.height, reference: ImageSizes.reference),
                    rule: model.parentalControls.rule),
                account: model.accountName,
                onAccountTap: { model.sheetState.open(.accountSwitch) },
                // **No heart on this screen.** It is the place the heart leads to.
                open: { tile, origin in openTile(tile, origin: origin) },
                commandSource: SourceAssembly.detailContentSource(
                    width: 1, headerWidth: 1, logoWidth: 1,
                    rule: model.parentalControls.rule),
                downloadState: { model.downloadState($0) },
                load: { model.openDownloadSheet(forItem: Self.downloadRequest(forItem: $0)) })
        } else if view == .search {
            SearchScreen(
                sources: SourceAssembly.searchSources(
                    width: ImageSizes.pixels(forItem: 70, reference: ImageSizes.reference),
                    rule: model.parentalControls.rule),
                networkMonitor: model.networkMonitor,
                // **The side path from "nothing found" leads into the Live tab.** The
                // state has named it since E17 ("Search in Live"); nobody served it until
                // 2026-09-06.
                searchInLive: { model.select(.live) },
                account: model.accountName,
                onAccountTap: { model.sheetState.open(.accountSwitch) },
                onFavoritesTap: model.toFavorites,
                open: { tile, origin in openTile(tile, origin: origin) },
                // **Search too** (2026-09-09): it is the screen on which you find a
                // title you do not have yet — so exactly the one on which
                // "Download" is most obvious.
                commandSource: SourceAssembly.detailContentSource(
                    width: 1, headerWidth: 1, logoWidth: 1,
                    rule: model.parentalControls.rule),
                downloadState: { model.downloadState($0) },
                load: { model.openDownloadSheet(forItem: Self.downloadRequest(forItem: $0)) },
                location: model.locationMonitor.location)
        } else if view == .settings {
            SettingsScreen { target in model.navigator.show(target) }
        } else if view == .portalSettings {
            PortalSettingsView()
        } else if view == .ratingsSettings {
            RatingsView()
        } else if view == .appearance {
            AppearanceView(arrangeShelves: { model.navigator.show(.arrangeShelves) })
        } else if view == .arrangeShelves {
            // **Until 2026-09-06. "Arrange shelves" led into the placeholder.** The row in
            // ``AppearanceView`` pointed at this identifier, and there was no branch here —
            // which made Home the only view of the app on which nobody could
            // change anything.
            //
            // **With the real catalogs** (check finding A-S2, 2026-09-27): the state of the
            // accesses carries only placeholders; the libraries come from the same source
            // as the library.
            HomeScreen(
                state: SourceAssembly.state(),
                catalogSource: SourceAssembly.catalogSource(
                    width: ImageSizes.pixels(
                        forItem: MetricsBoard.phone.poster.height, reference: ImageSizes.reference),
                    rule: model.parentalControls.rule),
                channelSource: SourceAssembly.unfilteredChannelSource(),
                portalDataSource: SourceAssembly.portalDataSource(
                    width: ImageSizes.pixels(
                        forItem: MetricsBoard.phone.poster.height, reference: ImageSizes.reference)),
                catalog: SourceAssembly.catalog(
                    width: ImageSizes.pixels(
                        forItem: MetricsBoard.phone.poster.height, reference: ImageSizes.reference)))
        } else if view == .playback {
            PlaybackView()
        } else if view == .diagnose {
            DiagnoseView(log: { model.navigator.show(.log) })
        } else if view == .log {
            LogView()
        } else if view == .accountSettings {
            AccountSettingsView(
                accounts: { model.navigator.show(.accounts) },
                storage: { model.navigator.show(.storage) },
                certificates: { model.navigator.show(.certificates) },
                share: ProfileCloud.attached == nil
                    ? nil : { model.navigator.show(.cloud) })
        } else if view == .pinReset {
            if let cloud = ProfileCloud.attached {
                PinFallbackView(cloud: cloud) { model.navigator.back() }
            }
        } else if view == .cloud {
            // **Without the cloud the row does not exist at all** — this branch is the way back
            // for the case that someone calls the identifier from elsewhere.
            if let cloud = ProfileCloud.attached {
                CloudView(
                    cloud: cloud, opened: model.openedProfileLink,
                    pairingCode: model.openedPairingCode,
                    done: {
                        model.openedProfileLink = nil
                        model.openedPairingCode = nil
                    })
            }
        } else if view == .accounts {
            AccountsView(
                profile: { account in model.profileImages.profile(toAccount: account) },
                select: { account in model.switchAccount(account) },
                model: model.accounts,
                newAccount: { model.navigator.show(.newAccount) },
                migration: { model.navigator.show(.migration) },
                certificates: { model.navigator.show(.certificates) },
                handoff: { model.navigator.show(.handoff) },
                pinReset: { model.navigator.show(.pinReset) })
        } else if view == .newAccount {
            // **Until 2026-09-06. "Add account" led into the placeholder.**
            // ``NewAccountView`` had no occurrence besides its declaration — the
            // screen was built, ticked off and unreachable.
            NewAccountView(
                model: SourceFormModel(deviceID: SourceAssembly.deviceID),
                ingest: { credential, kind in
                    model.navigator.back()
                    model.addAccount(credential, asChild: kind)
                })
        } else if view == .profile {
            // **Manage profiles** (G3, finding B1) — the same shared management as in
            // "Who's watching?", behind the door `profile`.
            ManageProfilesView(
                administration: model.profile, isPinSet: model.parentalControls.isPinSet,
                afterIntervention: { model.followProfileChoice() })
        } else if view == .profileChanged {
            // **Create a profile from "Who's watching?"** (decision 3) — after saving, back;
            // the new profile then appears in the row.
            NewProfileView(
                existing: nil, suggestion: model.profile.nextColor, previousLimit: nil,
                isPinSet: model.parentalControls.isPinSet
            ) { draft in
                model.profile.save(draft, existing: nil)
                model.navigator.back()
            }
        } else if view == .parentalControls {
            ParentalControlsView(
                status: model.parentalControls, state: model.catalogs,
                account: model.accounts.signedInAccount,
                // **The keypad opens via the wayfinder and not from here.**
                // It is the same locked door as any other; a second sheet on
                // this view would be a second place with the same rule.
                askPin: { job in model.navigator.query(job) {} },
                approvals: { model.navigator.show(.approvals) },
                accessPolicy: { await SourceAssembly.accessPolicy() },
                pinReset: { model.navigator.show(.pinReset) },
                // **Unfiltered** — the "Live for children" selection shows the whole catalog,
                // so that one can choose from it (AP52).
                channelCatalog: { [source = SourceAssembly.unfilteredChannelSource()] in
                    await source?.channels().channels ?? []
                },
                listNames: Dictionary(
                    (SourceAssembly.listStore()?.visiblePlaylists ?? []).map { ($0.id, $0.name) },
                    uniquingKeysWith: { first, _ in first }))
        } else if view == .approvals {
            ApprovalsView(
                state: model.parentalControls, source: SourceAssembly.approvalsSource())
        } else if view == .forgotPin {
            // **The same two ways as on the TV** (G3, finding B8): confirm on the other device
            // or after 24 hours — without an Apple account there is none.
            if let cloud = ProfileCloud.attached {
                PinForgottenView(cloud: cloud) { model.unlocked() }
            }
        } else if view == .downloads {
            // **The downloads are drawn and no longer merely linked.** Until here there
            // was no branch for ``ViewID/downloads`` — the same type of error as with
            // Storage on 2026-09-07: linked, but not built.
            DownloadsView(
                model: DownloadsModel(
                    administration: model.downloads, networkMonitor: model.networkMonitor,
                    parentalControls: model.parentalControls),
                account: model.accountName,
                onAccountTap: { model.sheetState.open(.accountSwitch) },
                // **No register on the downloads title — it was dropped with V4.**
                // Usability finding 13 demanded "Downloads ⌄", and that was right
                // as long as the downloads were the third catalog of the library (V1). Since they are
                // a place of their own behind the header button, the title selects nothing:
                // a selection indicator without a choice is a promise that breaks at the first
                // press. The rest of the finding stands — profile picture, search field, no
                // Back arrow, everything in the same places as in the library.
                tabPressed: nil,
                // Without a bar the band above it stands there and already says so — see
                // ``DownloadsView/isBandOnTop``.
                isBandOnTop: model.barState == .downloadsOnly,
                // **The arrow appears only in the drawer** — there is a place
                // you came from, and it is named. The reason why
                // the downloads otherwise carry none is at ``DownloadsView/back``.
                back: inDrawer
                    ? (
                        CaptionLabel.key("tab.home").readable,
                        { withAnimation(Motion.sheet) { model.drawer = false } }
                    ) : nil,
                storage: { model.navigator.show(.storage) },
                toLibrary: { model.navigator.show(.library) },
                network: { model.sheetState.open(.network) },
                remove: { identifier in model.downloads?.remove(identifier) },
                control: { identifier in
                    model.downloads?.setEnabled(
                        identifier: identifier.rawValue,
                        job: DownloadJob(
                            id: identifier, title: identifier.rawValue, source: .jellyfin,
                            extent: .film),
                        resolve: PlaybackJob(identifier: identifier.rawValue))
                },
                // **The tap leads to the title and not into the trash** (2026-09-09) —
                // the rationale is at ``DownloadsView/open``.
                //
                // **To the detail page and not into the player**, and that is half the
                // answer to the requirement of the same day (a poster leads to a detail
                // view with the downloaded episodes): season, episodes, ratings and
                // cast are there — the player is one tap away from it, the other way round
                // there would be no path to it.
                //
                // **And the page comes from the downloads, not from the network** (2026-09-09,
                // added later). ``DownloadsDetailSource/identifier(forItem:)`` puts the prefix
                // in front by which the ``AggregateDetailSource`` recognizes it — the same
                // construction as with `PortalItemID`.
                //
                // **Why not simply the raw identifier:** the downloads page is a
                // **different** page. Whoever has downloaded three of twenty-four episodes wants to see
                // three in Downloads and twenty-four in the library. Without
                // the prefix the poster would lead to the network source — and without a network to
                // an error screen above a movie that is on the disk.
                open: { job in
                    model.navigator.show(
                        .detail, title: DownloadsDetailSource.identifier(forItem: job.id.rawValue))
                },
                // **A series poster leads to the series and not to its first episode.**
                // The key is ``DownloadDescription/series``; the group knows it,
                // the view passes it through.
                openSeries: { series in
                    model.navigator.show(
                        .detail, title: DownloadsDetailSource.identifier(forItem: series))
                })
        } else if view == .storage {
            // **This branch did not exist until 2026-09-07**, and the path to it led
            // three taps from Settings into the developer placeholder.
            StorageView(
                downloads: model.downloads,
                showDownloads: { model.navigator.show(.downloads) })
        } else if view == .otherDevices {
            OtherDevicesView(
                share: ProfileCloud.attached == nil ? nil : { model.navigator.show(.cloud) },
                setUpTV: { model.navigator.show(.handoff) },
                // The target sheet of the header: choose a TV, then control.
                remote: { model.sheetState.open(.target) })
        } else if view == .about {
            AboutView(
                privacy: { model.navigator.show(.privacy) },
                licenses: { model.navigator.show(.licenses) },
                report: { model.navigator.show(.report) })
        } else if view == .privacy {
            PrivacyView(storage: { model.navigator.show(.storage) })
        } else if view == .licenses {
            LicensesView()
        } else if view == .report {
            ReportView(
                groups: { model.navigator.show(.groups) },
                parentalControls: { model.navigator.show(.parentalControls) })
        } else if view == .certificates {
            CertificatesView()
        } else if view == .remote {
            // **The model comes from the shell and is not created here.** Until
            // 2026-09-12 it was created at this point, that is, on entering the
            // screen, and died on leaving. The comment here claimed it
            // held the connection across sheet changes — it did, but not across
            // a screen change, and so "where is it playing" could be answered
            // nowhere else. See ``ShellModel/remote``.
            RemoteView(
                model: model.remote,
                account: model.accountName,
                onAccountTap: { model.sheetState.open(.accountSwitch) },
                // **"Bring it here" opens the player like any other path.** A
                // path of its own for the handoff would be a second place where a
                // play request originates — and the first to be forgotten at the next
                // refactoring.
                matches: { job in model.navigator.show(.player, job: job) },
                // **What plays on the TV holds the downloads back** (E63). The case had stood
                // in ``ConnectionScarcity/Claim/playbackOnSecondDevice`` all along
                // and was never set: "The case only the phone knows — on the Apple
                // TV nobody could notice it, because there is no downloading there."
                //
                // **As long as the remote is connected, the phone knows it.** That
                // is not the whole case — whoever closes the remote does not know again —,
                // but it is exactly the situation in which you are most likely to download and watch at the
                // same time: whoever has the remote open is watching
                // on the TV.
                playsRemotely: { isRunning in
                    model.downloads?.claim = isRunning ? .playbackOnSecondDevice : .unrestricted
                })
        } else if view == .handoff {
            // **The model is created here and not in the view.** It accesses the
            // Keychain, lists and parental controls; a model that the
            // view builds itself on every redraw would read them anew each time.
            //
            // **A code from the system camera has already been read** (``CodeEntry``): the model
            // then starts with it, as if the reader in the app had seen it.
            HandoffView(
                model: {
                    let handoff = HandoffModel(
                        status: SetupState(), backup: model.parentalControls)
                    if let code = model.openedHandoffCode { handoff.read(code) }
                    return handoff
                }(),
                close: {
                    model.openedHandoffCode = nil
                    model.navigator.back()
                })
        } else if view == .migration {
            MoveView()
        } else if view == .channelLists {
            ChannelListsView(
                storage: SourceAssembly.listStore() ?? SourceAssembly.emptyStorage(),
                newList: { model.navigator.show(.newChannelList) },
                // **The list travels via the wayfinder and not via a state here.**
                // The overlay rebuilds its views at every step; a `@State` in
                // this file would not survive the push.
                editList: { list in
                    model.toEdit = list
                    model.navigator.show(.editChannelList)
                })
        } else if view == .editChannelList {
            if let list = model.toEdit {
                EditChannelListView(
                    list: list,
                    storage: SourceAssembly.listStore() ?? SourceAssembly.emptyStorage(),
                    done: { model.navigator.back() })
            }
        } else if view == .newChannelList {
            // **The setup's form and no second one.** A second place for
            // the same four fields would be a second place where the same errors look
            // different — the roadmap says so literally.
            NewChannelListView(deviceID: SourceAssembly.deviceID) {
                model.navigator.back()
            }
        } else if view == .liveSettings {
            LiveSettingsView(
                source: SourceAssembly.unfilteredChannelSource(),
                state: model.parentalControls,
                groups: { model.navigator.show(.groups) },
                // **The adult switch is there and not here.** It applies per
                // account; two switches for the same matter would leave open which one
                // applies.
                parentalControls: { model.navigator.show(.parentalControls) })
        } else if view == .groups {
            GroupsView(source: SourceAssembly.unfilteredChannelSource())
        } else if view == .player {
            PlayerView(
                // **The whole request and not just its identifier.** Without the origin
                // a channel would fall through to the media server again — see
                // ``CompositePlayerSource``.
                job: job ?? PlaybackJob(identifier: ""),
                source: SourceAssembly.playerSource(
                    width: ImageSizes.pixels(
                        forItem: Self.lockImageWidth, reference: ImageSizes.reference),
                    rule: model.parentalControls.rule),
                networkMonitor: model.networkMonitor,
                // **Only the player gets it, and only a channel shows it.** The
                // channel list above the running picture is the transmission of what hangs
                // to the left of the broadcast on the TV.
                channelSource: SourceAssembly.channelSource(rule: model.parentalControls.rule),
                back: { model.navigator.back() })
        } else {
            placeholder
        }
    }

    var placeholder: some View {
        ZStack {
            ColorRole.reason.color.ignoresSafeArea()
            VStack(spacing: MetricsBoard.phone.gutter) {
                Text(verbatim: view.rawValue)
                    .font(TypeLevel.lead.font)
                    .foregroundStyle(ColorRole.text.color)
                Text(verbatim: "not built yet")
                    .font(TypeLevel.footer.font)
                    .foregroundStyle(ColorRole.textQuiet.color)

                VStack(spacing: MetricsBoard.phone.gutter) {
                    Button {
                        // **A sheet that the shell really draws.** Previously
                        // `.catalogChoice` stood here — the register hangs on the
                        // ``LibraryScreen`` and not on this state, so the button led
                        // out of the scaffold back into the same scaffold.
                        model.sheetState.open(.sources)
                    } label: {
                        Text(verbatim: "Open a sheet")
                    }
                    .buttonStyle(.quiet)

                    Button {
                        model.navigator.show(.detail)
                    } label: {
                        Text(verbatim: "One level deeper")
                    }
                    .buttonStyle(.quiet)

                    Button {
                        model.navigator.show(.settings)
                    } label: {
                        Text(verbatim: "Open an overlay")
                    }
                    .buttonStyle(.quiet)
                }
                .padding(.horizontal, MetricsBoard.phone.margin)
                .padding(.top, MetricsBoard.phone.section)
            }
        }
    }
}

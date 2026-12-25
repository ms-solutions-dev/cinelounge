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

/// The portals of the CL-Server: source, bar and levels.
extension MainView {

    /// Fetches the groups of the stored lists for the sidebar.
    ///
    /// **The unfolding mechanics were built and never got anything to show.** Without these
    /// lines `liveGroups` stayed empty, and under "Live" there was nothing — which looks as
    /// if the provider knew no groups, while it holds 79 of them.
    ///
    /// **Complete, not shortened.** Once it was limited to twelve here, because the bar was
    /// a stack without scrolling and overflowed at 79 entries. It has one now, so all of
    /// them go in — and the row that pointed to the rest is thereby obsolete.
    /// The portals — **a load of their own, and right at startup**.
    ///
    /// **Viewer finding 2026-08-28:** "When I open the app, I first have to go to Settings for
    /// Portals to become visible in the sidebar."
    ///
    /// They hung on as a by-catch of ``loadLiveGroups()``, and that was the mistake. That
    /// load begins with the channel catalog — 5389 entries —, and the design keeps it away
    /// from startup for good reason: it once choked the requests to the media server in the
    /// same house. When the bar unfolds it starts, but is not through yet; an excursion into
    /// Settings kicks it off a second time, and then it is there. Exactly that was visible.
    ///
    /// The portals do not need that: `/portals` plus one `/menu` per portal, measured at
    /// eight milliseconds for a meter reader and half a second for a large portal with many
    /// sections. That belongs at startup and not in someone else's load.
    ///
    /// If the bridge fails, the list stays empty and the entry does not appear at all — a
    /// portal that is missing is something one looks for in the app; one that stands there
    /// with a warning sign is not.
    /// Rebuilds the portal source from the entered address.
    ///
    /// **As a function of its own and not as an expression in the view.** The body of this
    /// view is large enough that the compiler gives up at one more chain of `map` and
    /// constructor ("unable to type-check in reasonable time") — and the error message then
    /// points at an unrelated line thirty lines further up.
    func setPortalSource() {
        portalSource = Self.portalDataSource()
    }

    /// The portal source from what is in the Keychain — **without a standing view.**
    ///
    /// Separate from ``setPortalSource()``, because ``init()`` needs it before there is a
    /// state to set. It reads only the Keychain and no `@StateObject`; that is the condition
    /// for it being allowed to stand here.
    /// **Only for a profile that wants the CL-Server** (simulator 2026-09-28): a freshly
    /// created profile got the same source as the previous one — without a person, so with
    /// `401` on every request and a settings page that looked "set up". Without profiles
    /// (before setup) the device still applies.
    static func portalDataSource() -> PortalSource? {
        let keychain = SecureStore()
        // **First pull a trait from the device into the profile** (2026-09-28) — otherwise an
        // older profile would fall back on it and stand at the server as the device's person.
        TraitMigration.migrate(device: keychain, ledgerStore: FileStore())
        let book = ProfileBook.read(from: FileStore())
        // **No person, no key — and so no request** (finding 2026-11-09). With profiles but
        // none active, the key of the device base would go out, which `TraitMigration` has
        // emptied: 401, again and again, and the sidebar dropped the CL-Server. Without a
        // source nothing is asked; the switch to a profile builds it (``followPortalHeader()``).
        if !book.profile.isEmpty, book.activeProfile == nil { return nil }
        // **Portals off means: no source** (decision 27, C12) — no entry in the sidebar, no
        // shelf, no results; the bridge stays entered.
        guard book.activeProfile?.wantsPortals ?? true,
            PortalSwitch.on(in: keychain),
            let bridgeAddress = BridgeAddress.effective(from: keychain)
        else {
            return nil
        }
        // **The trait travels along with every request from here** (2026-09-12). It is `nil`
        // as long as nothing has been redeemed, and always with the old bridge —
        // ``PortalBridge`` sets the header only if the dialect knows it.
        //
        // **And the borrowed profile beside it.** A device that belongs to no person — the
        // living-room TV —, names on every request the profile currently sitting in front of
        // it. Without it the server answers everything with `401 auth.profile_required`.
        return PortalSource(
            bridge: PortalBridge(
                basis: bridgeAddress,
                trait: DeviceTrait.load(from: keychain),
                profile: DeviceTrait.profile(from: keychain)))
    }

    /// Rebuilds the portal source **if it is no longer the one of the active profile** —
    /// after every profile switch, by hand or remote. The decision is documented at
    /// ``PortalHeaderGuard``; here it is only asked and acted on.
    func followPortalHeader() {
        guard PortalHeaderGuard.isStale(portalSource, expectedValue: Self.portalDataSource()) else { return }
        newBridge()
    }

    /// Like ``setPortalSource()``, and reloads afterwards — after a change of the address
    /// the row above would otherwise show the new address and the old one would be queried.
    func newBridge() {
        setPortalSource()
        Task { await loadPortals() }
    }

    /// Load the portals — **and beforehand, if necessary, sign in with the person's token**
    /// (AP47).
    ///
    /// **Two occasions, at most one attempt each, and no clock.** On loading: a device
    /// without a trait whose profile carries a token signs in by itself. And if the server
    /// says `auth.required`: after a revocation the trait is dead, and if the profile now
    /// holds a new token, it silently signs in again with it — afterwards it reloads
    /// **once**, not in a loop. Whether a token is new or has already failed is decided by
    /// ``SelfSignIn/expectedValue(_:hasTrait:tag:used:failed:)``.
    ///
    /// **Last, once the portals have answered, update the token** (``TokenReconciliation``): a
    /// signed-in device of its own fetches the new token into the profile after a
    /// revocation — only then, so that the sidebar does not wait for it.
    func loadPortals() async {
        // **The new source is built and held here**, not read back from the state: whether an
        // assignment to `@State` is already readable in the same pass is a question for
        // SwiftUI, and the answer should decide nothing here.
        var source = self.portalSource
        if await SelfSignIn.onDevice()?.attempts(.open) == .signedIn {
            source = Self.portalDataSource()
            self.portalSource = source
        }
        guard var portalSource = source else { return }
        var found: [(id: String, name: String, ready: Bool, state: String, reason: String?)]
        do {
            found = try await portalSource.availablePortals()
        } catch let rejection as PortalBridge.TestError where rejection.code == "auth.required" {
            Diagnostics.defect(
                "Portals require a login, self-registration follows: \(Diagnostics.explain(rejection))",
                since: nil, area: "Anmeldung")
            found = []
            if await SelfSignIn.onDevice()?.attempts(.dismissed) == .signedIn {
                if let fresh = Self.portalDataSource() {
                    self.portalSource = fresh
                    portalSource = fresh
                    found = (try? await fresh.availablePortals()) ?? []
                }
            }
        } catch {
            Diagnostics.defect(
                "Portals not loaded: \(Diagnostics.explain(error))", since: nil, area: "Oberfläche")
            found = []
        }
        portals = found.map {
            AppSidebar.Portal(
                id: $0.id, name: $0.name,
                state: $0.ready ? .ready : PortalState($0.state, reason: $0.reason))
        }
        portalLibraries = (try? await portalSource.libraries()) ?? []
        if !found.isEmpty, await TokenReconciliation.onDevice()?.reconcile() == .fresh {
            self.portalSource = Self.portalDataSource()
        }
    }

    /// All portals together — **the selection itself, not a pointer to it.**
    ///
    /// **A sentence about the bridge used to stand here** ("What it reads and how fast is
    /// set there"), and it answered a question nobody had asked. The viewer who goes to
    /// "Portals" with the bar folded wants to reach a portal — they would have to unfold the
    /// bar again just to see one at all (viewer request 2026-08-28: "could we show our dropdown
    /// list with the available portals instead? Then I would not have to keep unfolding the
    /// sidebar").
    ///
    /// The same list as in the bar, and from the same catalog (``portals``) — two lists from
    /// two sources drift apart sooner or later. It is thereby also the place where a broken
    /// portal becomes visible at all: in the bar there is no room for that.
    ///
    /// Whoever has already been in a portal does not see it at all — then "Portals" leads
    /// back to where they last stood. The rule for that is at the target change.
    @ViewBuilder
    var portalsArea: some View {
        ZStack {
            ColorRole.reason.color.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 0) {
                LibraryHeader(
                    title: AppLanguageSetting.text("tab.portals"),
                    count: portals.count)

                if portals.isEmpty {
                    // No portal reachable. The sentence about the bridge is in place **here**: it is then
                    // the whole information.
                    Text(app: "settings.portals.hint")
                        .font(TypeLevel.text.font)
                        .foregroundStyle(ColorRole.textQuiet.color)
                        .frame(maxWidth: PortalList.readingWidth, alignment: .leading)
                        .padding(.horizontal, MetricsBoard.tv.margin)
                        .padding(.top, 40)
                        .focusAnchor(Self.portalsEmptyAnchor, focus: $portalsFocus)
                } else {
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: PortalList.rowSpacing) {
                            ForEach(portals) { portal in
                                portalRow(portal)
                            }
                        }
                        .padding(.horizontal, MetricsBoard.tv.margin)
                        .padding(.top, 24)
                        .padding(.bottom, TVMetrics.topMargin + 24)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .ignoresSafeArea(edges: [.top, .bottom, .trailing])
        .onExitCommand { sidebarFocus = .portals }
        // **The portal opened last stands under the pointer** — and that is the resolution of a
        // contradiction that two wishes of the same evening opened (2026-08-28): first "show me the
        // available portals so that I do not have to unfold the bar", then "if I have already
        // been in, open the last view".
        //
        // Both at once is impossible if "Portals" shows either the one **or** the other. A jump
        // into the last portal took the overview away ("currently it no longer does that"). The
        // overview with the last portal in focus takes nothing away and costs one key press.
        //
        // Where one stood **within** the portal is kept anyway: ``paths`` holds the path per
        // place, and a change of area does not discard it.
        .onAppear {
            let recent = try? SecureStore().value(for: Self.lastPortalKey)
            let known = portals.first { $0.id == recent }?.id
            portalsFocus = known ?? portals.first?.id ?? Self.portalsEmptyAnchor
        }
    }

    /// A row of the portal selection — built like a row in the portal itself.
    ///
    /// **A button and not a `NavigationLink`:** a portal is not a step on a path but a target
    /// of the sidebar. Stacking it on the path would mean keeping two states for the same
    /// question — exactly the mistake that ``Spot`` fixes elsewhere.
    @ViewBuilder
    func portalRow(_ portal: AppSidebar.Portal) -> some View {
        let isFocused = portalsFocus == portal.id
        Button {
            destination = .portalProvider(portal.id)
        } label: {
            HStack(spacing: 18) {
                Image(systemName: portal.isReady ? "square.grid.2x2" : "exclamationmark.triangle")
                    .font(.system(size: 24))
                    .foregroundStyle(isFocused ? ColorRole.textOnLight.color : ColorRole.textQuiet.color)
                    .frame(width: 40)

                VStack(alignment: .leading, spacing: PortalList.textSpacing) {
                    Text(verbatim: portal.name)
                        .font(TypeLevel.text.font)
                        .foregroundStyle(isFocused ? ColorRole.reason.color : ColorRole.text.color)
                        .lineLimit(1)
                    // Only for a broken portal does something stand here. For a healthy one "ready" would be
                    // a row that says nothing.
                    if !portal.isReady {
                        Text(app: "settings.portals.broken")
                            .font(TypeLevel.lowercased.font)
                            .foregroundStyle(
                                isFocused ? ColorRole.textOnLight.color : ColorRole.textQuiet.color
                            )
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 0)

                Image(systemName: "chevron.right")
                    .font(.system(size: 20))
                    .foregroundStyle(isFocused ? ColorRole.textOnLight.color : ColorRole.textQuiet.color)
            }
            .padding(.horizontal, PortalList.horizontalInset)
            .frame(maxWidth: .infinity, minHeight: PortalList.height, alignment: .leading)
            .background(
                isFocused ? ColorRole.text.color : .clear,
                in: RoundedRectangle(cornerRadius: PortalList.radius, style: .continuous)
            )
        }
        .bareFocusableButton()
        .focused($portalsFocus, equals: portal.id)
        // **A broken portal is recognisable here only by its sign** — the warning triangle. For
        // the screen reader this was nothing at all.
        .info(
            Text(verbatim: portal.name),
            .key(portal.isReady ? nil : "a11y.state.unavailable"))
    }

    /// A single portal — **its entry points are its root level.**
    ///
    /// **Until 2026-08-28. ``VODArea`` stood here, and it did not hold at this spot** (error 5 of
    /// the technical report, two causes at once):
    ///
    /// 1. `.portalProvider("serieshub")` and `.portalProvider("animehub")` hit the same
    ///    branch of this switch. The view identity therefore did not change on a portal
    ///    switch, ``VODArea`` kept its `@State`, and `restore()` at `onAppear` never ran —
    ///    on the right the old portal stayed.
    /// 2. It read the provider with `XtreamVODSource.parseLibraryID`, and for a portal
    ///    identifier (`portal|entry`) that always yields `""`: all portals shared one slot
    ///    in ``VODMemory``.
    ///
    /// Both errors disappear with the view, and it is not missed: its kind switcher
    /// (Movies/Series) and its category window answer questions that a portal does not know.
    /// An entry point is a level like every one below it — the same list, the same way
    /// back, less code.
    @ViewBuilder
    func portalProviderArea(provider id: String) -> some View {
        let mine = portalLibraries.filter { PortalLibraryID($0.id)?.portal == id }
        if let portalSource, !mine.isEmpty {
            let location = Spot(area: .portals, id: id)
            navigating(location, using: portalSource) {
                portalLevel(
                    Core.Library(
                        id: PortalSource.rootID(portal: id),
                        name: portals.first { $0.id == id }?.name ?? id,
                        kind: .portalLevel
                    ),
                    in: location
                )
            }
            // One view identity per portal — otherwise the branch would keep the state of the
            // previous portal (the same trap as with the Live providers and the VOD categories).
            .id(id)
        } else {
            portalsArea
        }
    }

    /// A level of a portal — the view decides by the content.
    ///
    /// Folders become a list, titles the familiar grid. The decision is made in
    /// ``PortalLevel`` and not here, because it can only be made after the fetch.
    ///
    /// - Parameter ort: Whose path is to be unwound when the Menu button comes.
    ///   **Without it there was no way back** (viewer finding 2026-08-27: "I can't get back out
    ///   of Most Watched"): the callback jumped from every depth straight into the sidebar,
    ///   `paths` remained untouched.
    @ViewBuilder
    func portalLevel(_ library: Core.Library, in location: Spot) -> some View {
        if let portalSource {
            let deeper = !(paths[location] ?? []).isEmpty
            PortalLevel(
                source: portalSource,
                library: library,
                titleView: { level in libraryGrid(level, in: location) },
                onLeaveToSidebar: { leave(Origin.portals) },
                hasLevelBelow: deeper,
                onLeaveOneLevel: { goUpOneLevel(in: location) },
                // **For the hits of the portal search.** They do not lie on the path but in a view that
                // replaces it — a `NavigationLink` in it would lead nowhere. They are opened through the
                // same branching point as everywhere, with the portal's source: without it the detail
                // page would ask the media server for `serieshub|…`.
                onOpen: { open($0, in: location, using: portalSource) },
                onContinue: { open($0, in: location, using: portalSource, resume: true) },
                onAction: go(zu:),
                rule: rule
            )
        }
    }
}

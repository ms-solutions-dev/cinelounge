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

/// The library of the IPTV provider.
extension MainView {

    /// The lists that carry movies or series — derived from the categories.
    ///
    /// **Not kept separately but calculated.** The library identifier already carries the
    /// list (`<list>|vod|<category>`); a second source for it could deviate from the first,
    /// and then the bar would show a provider that has no category.
    var vodProviders: [AppSidebar.VODProvider] {
        var seen: Set<String> = []
        var result: [AppSidebar.VODProvider] = []
        for library in vodLibraries {
            guard let parsed = XtreamVODSource.parseLibraryID(library.id),
                seen.insert(parsed.playlistID).inserted
            else { continue }
            let name = playlistStore.playlist(withID: parsed.playlistID)?.name
            result.append(
                .init(id: parsed.playlistID, name: name ?? parsed.playlistID))
        }
        return result
    }

    /// The category snapshot of the last run — only so that the entry is there immediately;
    /// ``loadLiveGroups()`` fetches the truth afterwards.
    func restoreVODCategories() {
        guard vodCategories.isEmpty,
            let json = try? SecureStore().value(for: Self.vodCategoriesKey),
            let data = json.data(using: .utf8),
            let stored = try? JSONDecoder().decode([AppSidebar.VODCategory].self, from: data)
        else { return }
        vodCategories = stored

        if vodLibraries.isEmpty,
            let json = try? SecureStore().value(for: Self.vodLibrariesKey),
            let data = json.data(using: .utf8),
            let libraries = try? JSONDecoder().decode([Core.Library].self, from: data)
        {
            vodLibraries = libraries
        }
    }

    /// The "Movies & Series" area without a chosen category: the signpost.
    ///
    /// **"The list view for this category is still being built" used to stand here** (AP5 ·
    /// B2, expert walkthrough 2026-08-24). The area **is** built, one level deeper under the
    /// provider name — the main entry therefore told the viewer that a finished part of the
    /// app was missing. In addition the screen had no focusable element, and the focus fell
    /// into the sidebar: whoever landed here could not go on without a detour through the
    /// bar.
    ///
    /// Now the selection itself stands here — the same answer as for the portals on 2026-08-28.
    /// ("one could show our dropdown list with the available portals instead"). If there is
    /// really nothing, the sentence says **where** the categories come from instead of
    /// claiming build progress.
    var vodArea: some View {
        ZStack {
            ColorRole.reason.color.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 0) {
                LibraryHeader(
                    title: AppLanguageSetting.text("tab.vod"),
                    count: vodLibraries.count)

                if vodLibraries.isEmpty {
                    Text(app: "vod.noSources")
                        .font(TypeLevel.text.font)
                        .foregroundStyle(ColorRole.textQuiet.color)
                        .frame(maxWidth: PortalList.readingWidth, alignment: .leading)
                        .padding(.horizontal, MetricsBoard.tv.margin)
                        .padding(.top, 40)
                        // **An anchor so that the focus stays** (AP5 · B2/B9): without a focusable element it
                        // falls into the sidebar, and the area looks as if it had been skipped.
                        .focusAnchor(Self.vodEmptyAnchor, focus: $vodFocus)
                } else {
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: PortalList.rowSpacing) {
                            ForEach(vodLists, id: \.id) { list in
                                vodRow(list)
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
        .onExitCommand { sidebarFocus = .vod }
        .onAppear {
            let recent = try? SecureStore().value(for: Self.lastVODKey)
            let known = vodLists.first { $0.id == recent }?.id
            vodFocus = known ?? vodLists.first?.id ?? Self.vodEmptyAnchor
        }
    }

    /// The lists behind the categories — grouped by provider.
    ///
    /// The categories themselves would be the wrong level: a provider brings "Movies",
    /// "Series" and sometimes a dozen more, and the signpost would again be a list that
    /// nobody browses. One level deeper the category stands as a pill above the grid
    /// anyway.
    var vodLists: [VODList] {
        var order: [String] = []
        var names: [String: String] = [:]
        var count: [String: Int] = [:]
        for category in vodLibraries {
            guard let identifier = XtreamVODSource.parseLibraryID(category.id)?.playlistID
            else { continue }
            if count[identifier] == nil { order.append(identifier) }
            count[identifier, default: 0] += 1
            if names[identifier] == nil {
                names[identifier] =
                    playlistStore.playlists.first { $0.id == identifier }?.name
                    ?? ChannelName.display(category.name)
            }
        }
        return order.map {
            VODList(id: $0, name: names[$0] ?? $0, categories: count[$0] ?? 0)
        }
    }

    /// A row of the signpost — built like a row of the portal selection.
    @ViewBuilder
    func vodRow(_ list: VODList) -> some View {
        let isFocused = vodFocus == list.id
        Button {
            destination = .vodProvider(list.id)
        } label: {
            HStack(spacing: 18) {
                Image(systemName: "film.stack")
                    .font(.system(size: 24))
                    .foregroundStyle(isFocused ? ColorRole.textOnLight.color : ColorRole.textQuiet.color)
                    .frame(width: 40)

                VStack(alignment: .leading, spacing: PortalList.textSpacing) {
                    Text(verbatim: list.name)
                        .font(TypeLevel.text.font)
                        .foregroundStyle(isFocused ? ColorRole.reason.color : ColorRole.text.color)
                        .lineLimit(1)
                    Text(app: "vod.sourceCount \(list.categories)")
                        .font(TypeLevel.footer.font)
                        .foregroundStyle(
                            isFocused ? ColorRole.textOnLight.color : ColorRole.textQuiet.color
                        )
                        .lineLimit(1)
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
        .focused($vodFocus, equals: list.id)
        // The name and the number belong together: "Movies, 12 sources" instead of "Movie
        // stack, Movies, 12 sources, arrow to the right".
        .info(
            Text(verbatim: list.name) + Text(verbatim: ", ")
                + Text(app: "vod.sourceCount \(list.categories)"))
    }

    /// Movies and series of **one** list — switcher, category, grid.
    ///
    /// The categories come from the catalog that was loaded for the bar anyway; no request of
    /// its own arises here.
    @ViewBuilder
    func vodProviderArea(provider id: String) -> some View {
        let mine = vodLibraries.filter {
            XtreamVODSource.parseLibraryID($0.id)?.playlistID == id
        }
        if let vodSource, !mine.isEmpty {
            // **The path belongs to the provider, not to the area** — the same rule as for the
            // portals, see ``paths``.
            let location = Spot(area: .vod, id: id)
            navigating(location, using: vodSource) {
                VODArea(
                    libraries: mine,
                    content: { library in
                        // **First the detail page, then playing** (user finding 2026-08-22). Before, a press started
                        // immediately — for a **series** that is plainly wrong: one must be able to choose season
                        // and episode, and those are only there. The path there is in
                        // ``libraryGrid(_:in:)``.
                        AnyView(
                            libraryGrid(
                                Core.Library(
                                    id: library.id,
                                    name: ChannelName.display(library.name),
                                    kind: library.kind
                                ),
                                in: location)
                        )
                    },
                    onLeaveToSidebar: { leave(Origin.provider) }
                )
            }
        } else {
            vodArea
        }
    }
}

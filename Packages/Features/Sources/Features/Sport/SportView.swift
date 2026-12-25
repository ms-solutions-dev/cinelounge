import Core
import DesignSystem
import Flows
import Sport
import SwiftUI

/// The schedule — the live sports broadcasts of the next 24 hours.
///
/// **Variant B since AP96** (`intern/design/sport-varianten-2026-12-06.html`): on top a rail of
/// large cards "Running now", below it the list "Up next" with an info column for the focused
/// row. The focus lands on the first running card on entering, and a press plays it. When
/// nothing runs, the rail is gone and the focus lands on the first row.
///
/// **The phone is built the same way** (`FeaturesPhone/Live/SportRail.swift`): the same cards,
/// the same seal, the same channel capsules, the same time column with its day, the same order
/// and the same chips. The phone swipes the rail, the TV focuses it.
///
/// Still true from before: **no day tabs** (product decision 2026-09-02) — a rolling window of
/// 24 hours, see ``SportWindow``. A row with one station plays immediately; several open the
/// channel picker. A long press bookmarks the match or follows team and competition.
public struct SportView: View {

    // Observed, not held: The model belongs to the shell's ``SportKeeper`` and survives
    // the section change — only that way is the list there immediately on return
    // (requirement 2026-08-16).
    @ObservedObject private var model: SportModel
    @FocusState private var focus: String?

    /// Plays a channel — with the catalog from which switching continues.
    let onPlayChannel: (Channel, [Channel]) -> Void

    /// The last step of the staircase out — into the sidebar.
    let onLeaveToSidebar: () -> Void

    /// Whether a channel is playing — then the guide does not refresh itself on entering (AP96,
    /// S3). The player covers the section, so this is a safeguard; what stops a running
    /// self-refresh when a channel starts is ``SportKeeper/stopFetch()`` (Gegenprüfung MUSS-1).
    let isPlaying: () -> Bool

    /// Counts up when the player closes — the section then takes the focus back to the row
    /// from which playback started (on-device finding 2026-08-16: on going back, the cursor
    /// always jumps into the sidebar). The same pattern as ``LiveView/focusToken``.
    var focusToken: Int = 0

    /// The event whose channel picker is open.
    @State private var choosing: SportEvent?
    /// The row from which playback last started — the target of the focus return.
    @State private var lastPlayed: String?
    /// The tick for "running" marks and remaining times.
    @State private var now = Date()
    /// Whether the entry focus was already placed in this visit.
    @State private var hasPlacedEntryFocus = false
    /// Where the list "Up next" begins on screen — the info column stands next to it and
    /// follows it up until the top margin (Gegenprüfung SOLL-8).
    @State private var listTop: CGFloat = 0

    /// The scroller of the whole page — for the jump to the top and the return from the
    /// player. The list is built lazily; a focus on a row that does not exist yet fizzles
    /// out without an error.
    @State private var scroller: ScrollViewProxy?

    /// The width of the info column next to the list (design value 470 pt plus its gap).
    static let infoWidth: CGFloat = 470
    static let infoGap: CGFloat = 40
    /// The focus identifier of the card "All running".
    static let allRunningID = "rail-all"

    public init(
        model: SportModel,
        focusToken: Int = 0,
        isPlaying: @escaping () -> Bool = { false },
        onLeaveToSidebar: @escaping () -> Void = {},
        onPlayChannel: @escaping (Channel, [Channel]) -> Void
    ) {
        self.model = model
        self.focusToken = focusToken
        self.isPlaying = isPlaying
        self.onLeaveToSidebar = onLeaveToSidebar
        self.onPlayChannel = onPlayChannel
    }

    public var body: some View {
        ZStack(alignment: .topTrailing) {
            ColorRole.reason.color.ignoresSafeArea()

            ScrollViewReader { roller in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 0) {
                        header
                            .id("sport-top")
                        if model.isFetching { refreshingLine }
                        if model.state == .ready { chipRow }
                        content
                    }
                    .padding(.top, TVMetrics.topMargin)
                    .padding(.leading, 56)
                    .padding(.trailing, MetricsBoard.tv.margin)
                    .padding(.bottom, TVMetrics.topMargin)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .scrollClipDisabled()
                .onAppear { scroller = roller }
            }

            // **The info column follows the focus, like in the library** — only while a row of the
            // list has it. It stands outside the scroller so that it does not scroll away with the
            // list; the rows keep its width free.
            //
            // **At the top beside the list, as in variant B** (Gegenprüfung SOLL-8): it begins where
            // the list begins — below the rail while the rail is on screen, so it never covers its
            // cards — and stops at the top margin once the rail has scrolled away.
            if let event = focusedListEvent {
                infoColumn(event)
                    .padding(.trailing, MetricsBoard.tv.margin)
                    .padding(.top, max(TVMetrics.topMargin, listTop))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .ignoresSafeArea()
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .task {
            // Entering: "All" (requirement 2026-08-16, Gegenprüfung SOLL-13).
            model.enter()
            await model.load()
            placeEntryFocus()
            model.refreshIfOld(isPlaying: isPlaying())
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                now = Date()
                model.tick()
            }
        }
        .onDisappear { hasPlacedEntryFocus = false }
        .onChange(of: pageLayout) { old, new in catchFocus(from: old, to: new) }
        // The section's focus trace — the on-device finding "cannot be focused" (2026-08-16) was
        // blind without it: a minute of key presses in the log, and no line said where the
        // focus was.
        .onChange(of: focus) { previous, current in
            Diagnostics.cursorMoved("Spielplan", from: previous, to: current)
            keepFocusInChoice(current)
            if current != model.silentPress { model.clearSilentPress() }
        }
        // The player does not hand the focus back; the section takes it — onto the row from
        // which playback started, with scroller and regrab (E4).
        .onChange(of: focusToken) { _, _ in
            guard let lastPlayed else { return }
            jumpTo(lastPlayed)
        }
        // **Disabled as long as the channel picker is open** — following the example of the
        // filmography: what is disabled is not even considered as a focus target.
        .disabled(choosing != nil)
        // **The staircase out** (E4): first to the start of the page (the first card of the
        // rail, otherwise the first row), then into the sidebar
        // (``FocusRules/stepOut(along:pending:)``).
        .onExitCommand { leaveOneStep() }
        .overlay {
            if let event = choosing {
                channelChoice(for: event)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) {
            if let silent = model.silentPress, focus == silent {
                silentHint
            } else if let focus, model.rail.cards.contains(where: { $0.id == focus }) {
                railHint
            }
        }
        .animation(.easeOut(duration: 0.15), value: focusedListEvent?.id)
    }

    /// The row of the list that has the focus — the info column shows it.
    private var focusedListEvent: SportEvent? {
        guard let focus, choosing == nil else { return nil }
        return model.list.first { $0.id == focus }
    }

    /// Brings the focus back into the open channel picker in case tvOS hands it out beside
    /// it — for example into the sidebar, which knows nothing about the section being
    /// disabled. When it takes effect, it is a silent no-op pass.
    private func keepFocusInChoice(_ current: String?) {
        guard let event = choosing, current?.hasPrefix("choose-") != true,
            let first = model.stations(of: event).first
        else { return }
        focus = "choose-\(first.id)"
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 24) {
            Text(app: "tab.sport")
                .font(TypeLevel.title.font)
                .foregroundStyle(ColorRole.text.color)

            // **Instead of the day tabs** (product decision 2026-09-02). Without it nothing would
            // say which time span the list means.
            Text(app: "sport.window")
                .font(TypeLevel.footer.font)
                .foregroundStyle(ColorRole.textMatt.color)

            // **The status line says what the section is looking at** — translated (AP96, M7)
            // and from 24 hours in the warning colour, rows or not (concept, section 5).
            if let age = model.age {
                Text(verbatim: age.words)
                    .font(TypeLevel.footer.font)
                    .foregroundStyle(age.isStale ? ColorRole.progress.color : ColorRole.textMatt.color)
            }

            Button {
                // **The press is discarded in the body and not at the button** (AP22): on tvOS a
                // disabled button drops out of the focus tree, and the focus ends up somewhere.
                guard !model.isFetching else { return }
                Task { await model.fetch() }
            } label: {
                HStack(spacing: 10) {
                    if model.isFetching {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                    Text(app: "sport.refresh")
                }
                .font(TypeLevel.footer.font)
                .foregroundStyle(focus == "sport-hole" ? ColorRole.reason.color : ColorRole.text.color)
                .padding(.horizontal, 26)
                .padding(.vertical, 14)
                .background(
                    focus == "sport-hole" ? ColorRole.text.color : ColorRole.surface.color,
                    in: Capsule())
            }
            .bareFocusableButton()
            .focused($focus, equals: "sport-hole")
            .info(appKey: "sport.refresh", .key(model.isFetching ? "a11y.state.busy" : nil))

            Spacer(minLength: 0)
        }
        .padding(.bottom, 26)
        // A focus section of its own, and the button at the left next to the status line: tvOS
        // searches geometrically, and above the first chip there was simply nothing (viewer
        // finding 2026-08-29: the button could not be navigated to).
        .focusSection()
    }

    /// "Guide is being refreshed …" — **the visible line of the self-refresh** (AP96, S3).
    private var refreshingLine: some View {
        HStack(spacing: 14) {
            ProgressView().controlSize(.small)
            Text(app: "sport.refreshing")
                .font(TypeLevel.footer.font)
                .foregroundStyle(ColorRole.textMatt.color)
        }
        .padding(.bottom, 22)
    }

    // MARK: - Chips

    /// **All / Mine / one per sport, with numbers** (AP96) — the same chips as on the phone.
    private var chipRow: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 16) {
                ForEach(model.chips, id: \.chip) { entry in
                    chip(entry)
                }
            }
        }
        .scrollClipDisabled()
        .padding(.bottom, 30)
        .focusSection()
    }

    private func chip(_ entry: SportsSchedule.ChipCount) -> some View {
        let id = "filter-\(entry.chip.id)"
        let isOn = model.filter == entry.chip
        return Button {
            model.filter = entry.chip
        } label: {
            VStack(spacing: 6) {
                Image(systemName: symbol(of: entry.chip))
                    .font(.system(size: 34))
                HStack(spacing: 8) {
                    Text(appKey: entry.chip.key)
                    Text(verbatim: entry.count.formatted())
                        .monospacedDigit()
                        .opacity(0.7)
                }
                .font(TypeLevel.lowercased.font)
            }
            .frame(minWidth: 140)
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .background(
                background(forFocusID: id, isOn: isOn),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .foregroundStyle(foreground(forFocusID: id, isOn: isOn))
        }
        .bareFocusableButton()
        .focused($focus, equals: id)
        .info(
            Text(
                verbatim:
                    "\(AppLanguageSetting.text(String.LocalizationValue(entry.chip.key))) \(entry.count)"),
            .on(isOn))
    }

    private func symbol(of chip: SportsSchedule.Chip) -> String {
        switch chip {
        case .all: "sportscourt"
        case .mine: Glyph.bookmark.pair.zu(active: true)
        case .running: "dot.radiowaves.left.and.right"
        case .kind(let kind): kind.symbol
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .loading:
            hint(systemImage: "hourglass", titleKey: "sport.loading")
        case .noGuide:
            // **Four empty cases instead of one** (E1 of the sports concept): an empty prefetch,
            // a prefetch without this window, a window without sport and a filter that eats
            // everything each say their own sentence.
            hint(systemImage: "calendar.badge.exclamationmark", titleKey: "sport.noGuide")
        case .noWindow:
            hint(systemImage: "calendar", titleKey: "sport.noWindow")
        case .noSport:
            hint(systemImage: "sportscourt", titleKey: "sport.noSport")
        case .ready:
            if model.shown.isEmpty {
                hint(systemImage: "sportscourt", titleKey: "sport.emptyWindow")
            } else {
                stage
            }
        }
    }

    private func hint(systemImage: String, titleKey: String) -> some View {
        HStack(spacing: 18) {
            Image(systemName: systemImage)
                .font(.system(size: 40))
                .foregroundStyle(ColorRole.textQuiet.color)
            Text(appKey: titleKey)
                .font(TypeLevel.header.font)
                .foregroundStyle(ColorRole.textMatt.color)
        }
        .padding(.top, 60)
    }

    /// The rail and the list. **When nothing runs the rail is gone** — no empty heading; the
    /// list moves up (variant B).
    @ViewBuilder
    private var stage: some View {
        let rail = model.rail
        if !rail.cards.isEmpty {
            shelfHeading("sport.now", count: rail.cards.count + rail.hidden)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 30) {
                    ForEach(rail.cards) { event in
                        railCard(event)
                    }
                    if rail.endsWithAllCard {
                        allRunningCard(count: rail.cards.count + rail.hidden)
                    }
                }
                .padding(.vertical, 24)
            }
            .scrollClipDisabled()
            .padding(.bottom, 24)
            // A focus section of its own: the way up from the list lands here and not in the
            // chips (beurteilung, section 6 — four sections on top of each other).
            .focusSection()
        }
        if !model.list.isEmpty {
            shelfHeading(model.filter == .running ? "sport.now" : "sport.next", count: model.list.count)
                // Where the list begins on screen — the info column stands next to it (SOLL-8).
                .onGeometryChange(for: CGFloat.self) {
                    $0.frame(in: .global).minY
                } action: {
                    listTop = $0
                }
            // Lazy, not eager: With ~90 events the eager stack built all rows at once and did so
            // again on EVERY focus change (on-device finding 2026-08-16). **Without conference
            // headers** (product decision 2026-08-29) — the conference has its line in the
            // channel picker instead (AP96).
            LazyVStack(alignment: .leading, spacing: 18) {
                ForEach(model.list) { event in
                    eventRow(event)
                }
            }
            .padding(.trailing, Self.infoWidth + Self.infoGap)
            .focusSection()
        }
    }

    private func shelfHeading(_ key: String, count: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(appKey: key)
                .font(TypeLevel.section.font)
                .fontWeight(.semibold)
                .foregroundStyle(ColorRole.text.color)
            Text(verbatim: count.formatted())
                .font(TypeLevel.footer.font)
                .foregroundStyle(ColorRole.textQuiet.color)
        }
        .padding(.bottom, 8)
        .accessibilityElement(children: .combine)
    }

    // MARK: - The rail

    /// **A card of the rail — the recognition mark of both devices** (AP96): competition and
    /// LIVE on top, the two crests with the pairing, "since 20:30", the first station.
    private func railCard(_ event: SportEvent) -> some View {
        let isFocused = focus == event.id
        let stations = model.stations(of: event)
        return Button {
            play(event)
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text(
                        verbatim: (event.competition
                            ?? AppLanguageSetting.text(String.LocalizationValue(event.kind.labelKey)))
                            .uppercased()
                    )
                    .font(TypeLevel.lowercased.font)
                    .kerning(2)
                    .lineLimit(1)
                    .foregroundStyle(ColorRole.textQuiet.color)
                    Spacer(minLength: 12)
                    liveMark(compact: true)
                }
                pairing(event, crestSize: 48)
                    .padding(.top, 20)
                Text(verbatim: sinceWords(event))
                    .font(TypeLevel.lowercased.font)
                    .foregroundStyle(ColorRole.textMatt.color)
                    .padding(.top, 12)
                    .padding(.bottom, 14)
                stationLine(event, stations: stations, limit: 1)
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 24)
            .frame(width: 400, alignment: .topLeading)
            .background(
                isFocused ? ColorRole.surfaceHigh.color : ColorRole.surface.color,
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(isFocused ? ColorRole.tag.color : .clear, lineWidth: 5)
            )
            .opacity(stations.isEmpty ? 0.6 : 1)
            .foregroundStyle(ColorRole.text.color)
            .scaleEffect(isFocused ? 1.08 : 1)
            .shadow(color: .black.opacity(isFocused ? 0.75 : 0), radius: 30, y: 24)
            .animation(.easeOut(duration: 0.14), value: isFocused)
        }
        .bareFocusableButton()
        .focused($focus, equals: event.id)
        .info(Text(verbatim: spoken(event, stations: stations)))
        .contextMenu { rememberMenu(for: event) }
        .id(event.id)
    }

    /// The card at the end of a full rail — it sets the filter "running" and leads into the list.
    private func allRunningCard(count: Int) -> some View {
        let isFocused = focus == Self.allRunningID
        return Button {
            model.filter = .running
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(80))
                if let first = model.list.first { jumpTo(first.id) }
            }
        } label: {
            VStack(spacing: 10) {
                Image(systemName: "rectangle.stack")
                    .font(.system(size: 40))
                Text(app: "sport.allRunning")
                    .font(TypeLevel.text.font)
                    .fontWeight(.semibold)
                    .multilineTextAlignment(.center)
                Text(verbatim: count.formatted())
                    .font(TypeLevel.footer.font)
                    .foregroundStyle(ColorRole.textQuiet.color)
            }
            .frame(width: 240, height: 250)
            .foregroundStyle(isFocused ? ColorRole.text.color : ColorRole.textMatt.color)
            .background(
                isFocused ? ColorRole.surfaceHigh.color : .clear,
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        isFocused ? ColorRole.tag.color : ColorRole.line.color, lineWidth: isFocused ? 5 : 2)
            )
            .scaleEffect(isFocused ? 1.08 : 1)
            .animation(.easeOut(duration: 0.14), value: isFocused)
        }
        .bareFocusableButton()
        .focused($focus, equals: Self.allRunningID)
        .info(appKey: "sport.allRunning")
        .id(Self.allRunningID)
    }

    /// The pairing in two lines, each with its crest — or the title when there is no pairing.
    @ViewBuilder
    private func pairing(_ event: SportEvent, crestSize: CGFloat) -> some View {
        let teams = model.teams(of: event)
        if teams.count == 2 {
            VStack(alignment: .leading, spacing: 10) {
                teamLine(teams[0], crest: event.homeCrest, size: crestSize)
                teamLine(teams[1], crest: event.awayCrest, size: crestSize)
            }
        } else {
            HStack(spacing: 14) {
                Image(systemName: event.kind.symbol)
                    .font(.system(size: crestSize * 0.6))
                    .foregroundStyle(ColorRole.textQuiet.color)
                    .frame(width: crestSize, height: crestSize)
                    .background(ColorRole.reason.color, in: Circle())
                Text(verbatim: event.title)
                    .font(TypeLevel.header.font)
                    .fontWeight(.bold)
                    .lineLimit(2)
            }
        }
    }

    private func teamLine(_ team: String, crest: String?, size: CGFloat) -> some View {
        HStack(spacing: 14) {
            SportCrest(url: model.crest(crest), team: team, size: size)
            Text(verbatim: team)
                .font(TypeLevel.header.font)
                .fontWeight(.bold)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    /// "since 20:30" — or "on air since 20:15" for a row that carries the start of a
    /// broadcast and not the kickoff (AP96, M4).
    private func sinceWords(_ event: SportEvent) -> String {
        let time = event.start.formatted(date: .omitted, time: .shortened)
        return event.startIsKickoff
            ? AppLanguageSetting.text("sport.since \(time)")
            : AppLanguageSetting.text("sport.onAirSince \(time)")
    }

    // MARK: - The list

    private func eventRow(_ event: SportEvent) -> some View {
        let stations = model.stations(of: event)
        let isFocused = focus == event.id

        return HStack(spacing: 26) {
            timeColumn(event)

            Button {
                play(event)
            } label: {
                HStack(spacing: 26) {
                    VStack(alignment: .leading, spacing: 6) {
                        // Without a competition the sport's name — the same rule as the rail and the
                        // phone (Gegenprüfung SOLL-11).
                        Text(
                            verbatim: (event.competition
                                ?? AppLanguageSetting.text(String.LocalizationValue(event.kind.labelKey)))
                                .uppercased()
                        )
                        .font(TypeLevel.lowercased.font)
                        .kerning(2)
                        .foregroundStyle(ColorRole.textQuiet.color)
                        HStack(spacing: 10) {
                            Text(verbatim: event.title)
                                .font(TypeLevel.header.font)
                                .fontWeight(.bold)
                                .lineLimit(1)
                            if event.isVerified {
                                // The seal: the kickoff is confirmed — no repeat possible.
                                Image(systemName: Glyph.seal.name)
                                    .font(.system(size: 22))
                                    .foregroundStyle(ColorRole.textQuiet.color)
                            }
                            if model.memory.marks(event) {
                                Image(systemName: Glyph.bookmark.pair.zu(active: true))
                                    .font(.system(size: 24))
                                    .foregroundStyle(ColorRole.progress.color)
                            }
                        }
                        stationLine(event, stations: stations, limit: 3)
                    }

                    Spacer(minLength: 20)

                    stateBadge(for: event)
                }
                .padding(.horizontal, 30)
                .padding(.vertical, 22)
                .background(
                    isFocused ? ColorRole.surfaceHigh.color : ColorRole.surface.color,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
                // **Surface plus accent border, no inversion** (open decision 5 of the concept,
                // 2026-09-02): the star and the live red keep their colours on focus.
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(isFocused ? ColorRole.tag.color : .clear, lineWidth: 3)
                )
                // **A row without a station looks different** (AP96, S4) — dimmed, with its reason
                // in words instead of capsules.
                .opacity(stations.isEmpty ? 0.6 : 1)
                .foregroundStyle(ColorRole.text.color)
                .scaleEffect(isFocused ? 1.015 : 1)
                .animation(.easeOut(duration: 0.14), value: isFocused)
            }
            .bareFocusableButton()
            .focused($focus, equals: event.id)
            .info(Text(verbatim: spoken(event, stations: stations)))
            .contextMenu { rememberMenu(for: event) }
        }
        .id(event.id)
    }

    /// The time column — sport symbol, the day if it is not today, the time, and below it
    /// "on air" when the time is the start of a broadcast and not the kickoff (AP96, M4).
    ///
    /// **176 points** (E4): "10:40 PM" needs 170 pt in 12-hour regions.
    private func timeColumn(_ event: SportEvent) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            Image(systemName: event.kind.symbol)
                .font(.system(size: 34))
                .foregroundStyle(ColorRole.textQuiet.color)
                .padding(.bottom, 4)
            // The model calculates against the clock reading that let the row in; the words come
            // from the shared rule (``Flows/SportsSchedule/dayWord(start:now:calendar:)``).
            if let day = model.dayWord(of: event) {
                Text(verbatim: day)
                    .font(TypeLevel.lowercased.font)
                    .foregroundStyle(ColorRole.textQuiet.color)
            }
            Text(verbatim: event.start.formatted(date: .omitted, time: .shortened))
                .font(TypeLevel.header.font)
                .fontWeight(.bold)
                .monospacedDigit()
                .foregroundStyle(ColorRole.textMatt.color)
            if !event.startIsKickoff {
                Text(app: "sport.onAir")
                    .font(TypeLevel.lowercased.font)
                    .foregroundStyle(ColorRole.textQuiet.color)
            }
        }
        .frame(width: 176, alignment: .trailing)
    }

    /// The channel capsules of a row — **stations, not feeds**, proven ones first. A guessed
    /// station has a dashed rim; a row whose stations are all guessed says "channel assumed"
    /// in words (AP96). A row without any station says why nothing plays (S4).
    @ViewBuilder
    private func stationLine(
        _ event: SportEvent, stations: [SportsSchedule.Station], limit: Int
    ) -> some View {
        if stations.isEmpty {
            Text(app: "sport.noChannel")
                .font(TypeLevel.lowercased.font)
                .foregroundStyle(ColorRole.progress.color)
                .lineLimit(2)
        } else {
            FlowLayout(spacing: 10, lineSpacing: 8) {
                ForEach(stations.prefix(limit)) { station in
                    capsule(station)
                }
                if stations.count > limit {
                    Text(app: "sport.moreChannels \(stations.count - limit)")
                        .font(TypeLevel.lowercased.font)
                        .foregroundStyle(ColorRole.textQuiet.color)
                }
                if event.channelsAreAssumed {
                    Text(app: "sport.channelsAssumed")
                        .font(TypeLevel.lowercased.font)
                        .foregroundStyle(ColorRole.textQuiet.color)
                }
            }
        }
    }

    private func capsule(_ station: SportsSchedule.Station) -> some View {
        let assumed = station.assignment.isAssumed
        return Text(verbatim: station.bundle.name)
            .font(TypeLevel.lowercased.font)
            .lineLimit(1)
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
            .background(assumed ? Color.clear : ColorRole.reason.color, in: Capsule())
            .overlay(
                Capsule().strokeBorder(
                    assumed ? ColorRole.line.color : .clear,
                    style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
            )
            .foregroundStyle(assumed ? ColorRole.textQuiet.color : ColorRole.textMatt.color)
    }

    @ViewBuilder
    private func stateBadge(for event: SportEvent) -> some View {
        if event.isRunning(at: now) {
            liveMark(compact: false)
        } else {
            Text(verbatim: SportsSchedule.countdownWords(until: event.start, now: now))
                .font(TypeLevel.footer.font)
                .foregroundStyle(ColorRole.textQuiet.color)
        }
    }

    private func liveMark(compact: Bool) -> some View {
        HStack(spacing: 10) {
            Circle().fill(ColorRole.live.color).frame(width: 12, height: 12)
            Text(app: "player.live")
                .font(compact ? TypeLevel.lowercased.font : TypeLevel.footer.font)
                .fontWeight(.heavy)
        }
        .foregroundStyle(ColorRole.live.color)
        .padding(.horizontal, compact ? 0 : 20)
        .padding(.vertical, compact ? 0 : 8)
        .overlay {
            if !compact { Capsule().strokeBorder(ColorRole.live.color, lineWidth: 2) }
        }
    }

    /// What VoiceOver reads for a row or card — time, live, title, stations or their absence.
    private func spoken(_ event: SportEvent, stations: [SportsSchedule.Station]) -> String {
        var parts = [event.start.formatted(date: .omitted, time: .shortened)]
        if let day = model.dayWord(of: event) { parts.insert(day, at: 0) }
        if event.isRunning(at: now) { parts.append(AppLanguageSetting.text("player.live")) }
        parts.append(event.title)
        if let competition = event.competition { parts.append(competition) }
        if stations.isEmpty {
            parts.append(AppLanguageSetting.text("sport.noChannel"))
        } else {
            parts.append(stations.map(\.bundle.name).joined(separator: ", "))
            if event.channelsAreAssumed { parts.append(AppLanguageSetting.text("sport.channelsAssumed")) }
        }
        if event.isVerified { parts.append(AppLanguageSetting.text("a11y.state.verified")) }
        if model.memory.marks(event) { parts.append(AppLanguageSetting.text("a11y.state.remembered")) }
        return parts.joined(separator: ", ")
    }

    // MARK: - The info column

    /// **The info column next to the list** (variant B): the stations with their origin before
    /// the press, and the long press announced — merking and following were hidden behind it
    /// until AP96 without a word.
    private func infoColumn(_ event: SportEvent) -> some View {
        let stations = model.stations(of: event)
        let teams = model.teams(of: event)
        return VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: event.title)
                .font(TypeLevel.section.font)
                .fontWeight(.semibold)
                .lineLimit(3)
            Text(verbatim: infoSubline(event))
                .font(TypeLevel.footer.font)
                .foregroundStyle(ColorRole.textQuiet.color)
                .padding(.top, 6)

            infoLabel("sport.info.channels")
            if stations.isEmpty {
                Text(app: "sport.noChannel")
                    .font(TypeLevel.footer.font)
                    .foregroundStyle(ColorRole.progress.color)
            }
            ForEach(stations.prefix(5)) { station in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(verbatim: station.bundle.name)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(verbatim: originWords(station))
                        .foregroundStyle(ColorRole.textQuiet.color)
                        .lineLimit(1)
                }
                .font(TypeLevel.footer.font)
                .padding(.vertical, 4)
            }

            infoLabel("sport.info.remember")
            Text(app: "sport.info.longPress")
                .font(TypeLevel.lowercased.font)
                .foregroundStyle(ColorRole.textMatt.color)
            followLine(event, teams: teams)
                .padding(.top, 6)
        }
        .foregroundStyle(ColorRole.text.color)
        .padding(28)
        .frame(width: Self.infoWidth, alignment: .topLeading)
        .frame(maxHeight: 520, alignment: .topLeading)
        .background(ColorRole.surface.color, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func infoLabel(_ key: String) -> some View {
        Text(appKey: key)
            .font(TypeLevel.lowercased.font)
            .fontWeight(.semibold)
            .kerning(3)
            .textCase(.uppercase)
            .foregroundStyle(ColorRole.textQuiet.color)
            .padding(.top, 18)
            .padding(.bottom, 8)
    }

    /// "Nordliga · tomorrow 22:00 · in 58 min"
    private func infoSubline(_ event: SportEvent) -> String {
        var parts: [String] = []
        if let competition = event.competition { parts.append(competition) }
        let time = event.start.formatted(date: .omitted, time: .shortened)
        parts.append([model.dayWord(of: event), time].compactMap { $0 }.joined(separator: " "))
        if !event.isRunning(at: now) {
            parts.append(SportsSchedule.countdownWords(until: event.start, now: now))
        }
        return parts.joined(separator: " · ")
    }

    /// "per guide · DE"
    private func originWords(_ station: SportsSchedule.Station) -> String {
        [SportsSchedule.assignmentWords(station.assignment), station.country]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    /// "☆ Westfalia Erzfeld · ★ Nordliga" — whom one already follows, as text.
    private func followLine(_ event: SportEvent, teams: [String]) -> some View {
        var parts = teams.map { team in
            (model.memory.hasTeam(team) ? "★ " : "☆ ") + team
        }
        if let competition = event.competition {
            parts.append((model.memory.hasCompetition(competition) ? "★ " : "☆ ") + competition)
        }
        return Text(verbatim: parts.joined(separator: " · "))
            .font(TypeLevel.lowercased.font)
            .foregroundStyle(ColorRole.textMatt.color)
            .lineLimit(3)
    }

    /// "None of your channels shows this match" — **the answer to the press that cannot play**
    /// (AP96, S4).
    private var silentHint: some View {
        HStack(spacing: 14) {
            Image(systemName: "info.circle")
            Text(app: "sport.noChannel")
        }
        .font(TypeLevel.footer.font)
        .foregroundStyle(ColorRole.text.color)
        .padding(.horizontal, 28)
        .padding(.vertical, 14)
        .background(ColorRole.surfaceHigh.color, in: Capsule())
        .overlay(Capsule().strokeBorder(ColorRole.progress.color, lineWidth: 2))
        .padding(.bottom, 40)
        .transition(.opacity)
        .allowsHitTesting(false)
    }

    /// "Press: play · Hold: remember and follow" — **the long press announced on the rail too**
    /// (Gegenprüfung SOLL-12). In the list the info column says it; on the cards it stayed
    /// unannounced, and that is where the section opens.
    private var railHint: some View {
        Text(app: "sport.info.railHint")
            .font(TypeLevel.lowercased.font)
            .foregroundStyle(ColorRole.textMatt.color)
            .padding(.horizontal, 24)
            .padding(.vertical, 10)
            .background(ColorRole.surface.color, in: Capsule())
            .padding(.bottom, 40)
            .transition(.opacity)
            .allowsHitTesting(false)
    }

    // MARK: - The way out and back

    /// Every focus target of the page in order — the cards of the rail first, then the list.
    /// **The rail belongs to the targets of the staircase** (beurteilung, section 6): the start
    /// of the page is now the first card, not the first row.
    private var pageIDs: [String] {
        let rail = model.rail
        var ids = rail.cards.map(\.id)
        if rail.endsWithAllCard { ids.append(Self.allRunningID) }
        return ids + model.list.map(\.id)
    }

    /// The page as the focus sees it — the targets in order and which of them sit on the rail.
    struct PageLayout: Equatable {
        let ids: [String]
        let rail: Set<String>
    }

    private var pageLayout: PageLayout {
        PageLayout(ids: pageIDs, rail: Set(model.rail.cards.map(\.id)))
    }

    /// **Catches the focus when its target moves or goes** (Gegenprüfung SOLL-7).
    ///
    /// The half-minute tick moves a match that kicks off from the list onto the rail and one that
    /// ends off the rail; the self-refresh replaces the list. A focused element that vanishes
    /// leaves tvOS to pick a target of its own — anywhere. Called on every change of the page,
    /// before tvOS moves the focus: a target that moved is grabbed at its new place, one that
    /// is gone hands the focus to its neighbour.
    private func catchFocus(from old: PageLayout, to new: PageLayout) {
        guard choosing == nil, let target = focus, let index = old.ids.firstIndex(of: target) else {
            return
        }
        if new.ids.contains(target) {
            guard old.rail.contains(target) != new.rail.contains(target) else { return }
            jumpTo(target)
        } else if !new.ids.isEmpty {
            jumpTo(new.ids[min(index, new.ids.count - 1)])
        }
    }

    /// One step out — the rule for it is stated in ``FocusRules/stepOut(along:pending:)``.
    ///
    /// The same staircase as in the provider media library: first to the start of the page,
    /// then into the sidebar. **The catcher always does something** — an `onExitCommand`
    /// whose body may remain empty still consumes the button (lesson from P14).
    private func leaveOneStep() {
        let ids = pageIDs
        switch FocusRules.stepOut(
            along: FocusRules.vodLadder,
            pending: LibraryView.pendingExitSteps(focus: focus, ids: ids))
        {
        case .topOfList:
            if let first = ids.first {
                scroller?.scrollTo("sport-top", anchor: .top)
                jumpTo(first)
            } else {
                onLeaveToSidebar()
            }
        default:
            onLeaveToSidebar()
        }
    }

    /// **The entry focus: the first running card, otherwise the first row** (variant B).
    ///
    /// Once per visit, and only while the focus is not already on a card or a row — whoever
    /// pressed on meanwhile keeps what they chose.
    private func placeEntryFocus() {
        guard !hasPlacedEntryFocus else { return }
        hasPlacedEntryFocus = true
        if let focus, pageIDs.contains(focus) { return }
        guard let target = pageIDs.first else { return }
        jumpTo(target)
    }

    /// Sets the focus on a row — **first scroll, then grab, then regrab** (house pattern,
    /// lesson from E20). The list is built lazily: a focus on a row that does not exist yet
    /// fizzles out without an error.
    private func jumpTo(_ id: String) {
        scroller?.scrollTo(id, anchor: .center)
        focus = id

        Task { @MainActor in
            // **First wait, then check.** A focus that has just been written reads back
            // immediately, even if tvOS never accepted it.
            for _ in 1...5 {
                try? await Task.sleep(for: .milliseconds(50))
                if focus == id { return }
                scroller?.scrollTo(id, anchor: .center)
                focus = id
            }
        }
    }

    // MARK: - Remembering

    /// **First the match, then club and competition** (B5, 2026-09-26) — the same menu as
    /// on the phone, and the same watch list behind it. The teams come from the rule, not from
    /// the view (AP96, K1).
    @ViewBuilder
    private func rememberMenu(for event: SportEvent) -> some View {
        let bookmarked = model.memory.isBookmarked(event)
        Button {
            model.toggleMatch(event)
        } label: {
            Label {
                Text(app: bookmarked ? "sport.unmark" : "sport.mark")
            } icon: {
                Image(systemName: Glyph.bookmark.pair.zu(active: bookmarked))
            }
        }
        ForEach(model.teams(of: event), id: \.self) { team in
            rememberButton(team, marked: model.memory.hasTeam(team)) {
                model.toggleTeam(team)
            }
        }
        if let competition = event.competition {
            rememberButton(competition, marked: model.memory.hasCompetition(competition)) {
                model.toggleCompetition(competition)
            }
        }
    }

    private func rememberButton(
        _ name: String, marked: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label {
                Text(verbatim: name)
            } icon: {
                Image(systemName: marked ? "star.fill" : "star")
            }
        }
        // **The star is the whole information here** — without this line "Bookmark" sounds like
        // "Remove bookmark".
        .info(name: name, .key(marked ? "a11y.state.remembered" : nil))
    }

    // MARK: - Playing

    private func play(_ event: SportEvent) {
        lastPlayed = event.id
        switch model.press(event) {
        case .silent:
            // The model marked the row; the hint below says why (S4).
            break
        case .play(let station):
            matches(station, from: model.stations(of: event).map(\.bundle))
        case .choose:
            pickerProgrammesFor(event)
            choosing = event
        }
    }

    private func pickerProgrammesFor(_ event: SportEvent) {
        Task { await model.loadPicker(for: event) }
    }

    /// Plays the best variant of a station — and switches on through the **stations**, not
    /// through their variants.
    private func matches(
        _ bundles: ChannelVariants.VariantGroup, from channels: [ChannelVariants.VariantGroup]
    ) {
        onPlayChannel(bundles.best, channels.map(\.best))
    }

    /// **The channel picker with origin and programme per station** (AP96, M1) and the
    /// conference line ("5 matches at the same time …").
    private func channelChoice(for event: SportEvent) -> some View {
        let stations = model.stations(of: event)
        let conference = model.conference(of: event)

        return ZStack {
            // Darkened background instead of a system sheet: the window lies as an overlay over
            // the disabled section, the focus can only be here — as with the filmography.
            ColorRole.reason.color.opacity(0.72).ignoresSafeArea()
                .allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 8) {
                if let competition = event.competition {
                    Text(verbatim: competition.uppercased())
                        .font(TypeLevel.lowercased.font)
                        .kerning(2)
                        .foregroundStyle(ColorRole.textQuiet.color)
                }
                Text(verbatim: event.title)
                    .font(TypeLevel.section.font)
                    .fontWeight(.heavy)
                    .foregroundStyle(ColorRole.text.color)
                Text(app: "sport.channelCount \(stations.count)")
                    .font(TypeLevel.footer.font)
                    .foregroundStyle(ColorRole.textMatt.color)
                if let conference {
                    Text(app: "sport.conference \(conference.matches.count)")
                        .font(TypeLevel.footer.font)
                        .foregroundStyle(ColorRole.textMatt.color)
                }

                // **A scroll container, and that is not cosmetic** (E4): eleven channel rows need
                // 1,180 pt at a screen height of 1,080 pt.
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(stations) { station in
                            channelChoiceRow(station, from: stations)
                        }
                    }
                }
                .scrollClipDisabled()
                .padding(.top, 16)
            }
            .padding(52)
            .frame(maxWidth: 960, maxHeight: 900, alignment: .topLeading)
            .background(
                ColorRole.surface.color,
                in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        // The focus moves into the window on opening — not only once tvOS has handed it out.
        .onAppear {
            if let first = stations.first { focus = "choose-\(first.id)" }
        }
        // The Menu button closes the window and sets the focus back on the row it came from.
        .onExitCommand {
            let eventID = event.id
            choosing = nil
            focus = eventID
        }
    }

    private func channelChoiceRow(
        _ station: SportsSchedule.Station, from stations: [SportsSchedule.Station]
    ) -> some View {
        let isFocused = focus == "choose-\(station.id)"
        let secondary = isFocused ? ColorRole.reason.color.opacity(0.65) : ColorRole.textQuiet.color

        return Button {
            choosing = nil
            matches(station.bundle, from: stations.map(\.bundle))
        } label: {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: station.bundle.name)
                        .font(TypeLevel.text.font)
                        .fontWeight(.semibold)
                    if let programme = model.pickerProgrammes[station.id] {
                        Text(app: "sport.showsNow \(programme.title)")
                            .font(TypeLevel.lowercased.font)
                            .foregroundStyle(secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(verbatim: originWords(station))
                        .font(TypeLevel.lowercased.font)
                        .foregroundStyle(secondary)
                    // **The feeds of this station** — the best one starts, the others stay in the
                    // player's group list.
                    if station.bundle.count > 1 {
                        Text(app: "sport.versions \(station.bundle.count)")
                            .font(TypeLevel.lowercased.font)
                            .foregroundStyle(secondary)
                    }
                }
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 16)
            .background(
                isFocused ? ColorRole.text.color : ColorRole.reason.color,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .foregroundStyle(isFocused ? ColorRole.reason.color : ColorRole.text.color)
        }
        .bareFocusableButton()
        .focused($focus, equals: "choose-\(station.id)")
        .padding(.top, 12)
    }

    // MARK: - Chip colors

    private func background(forFocusID id: String, isOn: Bool) -> Color {
        if focus == id { return ColorRole.text.color }
        return isOn ? ColorRole.surfaceHigh.color : ColorRole.surface.color
    }

    private func foreground(forFocusID id: String, isOn: Bool) -> Color {
        if focus == id { return ColorRole.reason.color }
        return isOn ? ColorRole.text.color : ColorRole.textMatt.color
    }
}

/// **A crest, or its stand-in** (AP96): the crest the sync stored, otherwise two initials on a
/// round surface. The card carries without it — rows from the guide never have one.
struct SportCrest: View {
    let url: URL?
    let team: String
    let size: CGFloat

    var body: some View {
        ZStack {
            Circle().fill(ColorRole.reason.color)
            if let url {
                RemoteImage(
                    url: url, contentMode: .fit, displaySize: CGSize(width: size, height: size),
                    headroom: 1, placeholderSymbol: "shield"
                )
                .padding(size * 0.12)
            } else {
                // festeschrift: the initials stand in for a crest and follow the size of the
                // circle, not a text level — like a glyph that fills its tile.
                Text(verbatim: SportsSchedule.initials(team))
                    .font(.system(size: size * 0.38, weight: .bold))
                    .foregroundStyle(ColorRole.textMatt.color)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

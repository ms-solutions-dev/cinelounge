import Core
import DesignSystemPhone
import Diagnose
import Downloads
import Flows
import Foundation
import ParentalControls
import ProfileKit
import SwiftUI

/// Builds the content of a sheet — one branch per ``SheetID``.
struct SheetHost: View {

    let identifier: SheetID
    let model: ShellModel

    /// Open "forgot PIN" requests — for the marks under the circles in "Who's watching?".
    @State private var escapes = PinFallbacks.none

    var body: some View {
        // **The profile picture is the way to Settings** — that is also what the button is called in the
        // draft ("Profile and Settings"). Until 2026-09-06 it led into the
        // placeholder, and Settings were **not reachable at all** on the device;
        // they hung solely on the check hook `CINELOUNGE_ANSICHT`. It was not
        // noticed while building but when asking how to get there — a
        // screen that opens only with an environment variable does not exist for
        // the viewer.
        switch identifier {
        case .accountSwitch: accountSwitch
        case .profileImage: profileImageSheet
        case .profilePin: profilePinSheet
        case .network: networkSheet
        case .load: downloadSheet
        case .target: targetSheet
        default: placeholder
        }
    }

    /// Where playback goes.
    ///
    /// **The sheet existed, the path to it did not.** ``TargetSheet`` had stood ready since 2026-09-06
    /// and was called from exactly one place — the detail page, and there hard-wired with
    /// `isTVReachable: false`. Until 2026-09-12 the button in the header ended up in the
    /// placeholder; the client reported it with a screenshot.
    ///
    /// **It searches as long as the sheet is open** — no longer. `searchDevices()`
    /// cancels a running search itself, so it does no harm if the
    /// remote does the same afterwards.
    ///
    /// **And the choice has an effect, otherwise it is not one.** "Apple TV" connects and
    /// leads into the remote; from there a title goes over. "This iPhone"
    /// disconnects — whoever wants to play here does not want to play over there at the same time.
    private var targetSheet: some View {
        TargetSheet(
            target: model.target,
            isTVReachable: model.remote.hasTV
        ) { chosen in
            switch chosen {
            case .phone:
                Task { await model.remote.disconnect() }
                model.sheetState.close()
            case .tv:
                // **With one TV it connects, with several it is chosen.** Two
                // Apple TVs in one house are explicitly planned for
                // (``SecondScreen/RemoteControl/deviceName`` therefore takes the
                // device name); taking one of them would not be a choice but a
                // coin toss — and you would notice only when something starts in the wrong room.
                let devices = model.remote.found
                if devices.count == 1, let one = devices.first {
                    Task { await model.remote.connect(using: one) }
                }
                model.sheetState.close { model.navigator.show(.remote) }
            }
        }
        .task { model.remote.searchDevices() }
        .presentationDetents([.fraction(SheetID.target.portion), .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(MetricsBoard.phone.sheetRadius)
        .presentationBackground(ColorRole.surfaceHigh.color)
    }

    /// The download sheet — **the same as on the detail page, just called from further out.**
    ///
    /// **Since 2026-09-09 the long press** on a tile in Library,
    /// Search, Home and Favorites opens it too. These four are not the host of their
    /// own sheet — it hangs on the shell —, and that is why the request sits at
    /// ``ShellModel/downloadRequest`` instead of in the view.
    ///
    /// **It is built from the same three inputs as in ``DetailView``**, literally:
    /// whoever wrote a second version here would have two download sheets
    /// that decide differently — one with a host list and one without.
    @ViewBuilder
    private var downloadSheet: some View {
        if let request = model.downloadRequest {
            DownloadSheet(
                job: request.job,
                enqueue: { done, queueNew in
                    model.sheetState.close()
                    model.downloads?.create(
                        done, resolve: PlaybackJob(identifier: request.identifier, series: request.series))
                    if let series = request.series {
                        model.downloads?.setQueueNewEpisodes(queueNew, forItem: series, for: done)
                    }
                },
                offersTopUp: model.downloads?.hasLocalDownloads ?? false,
                sources: SheetHost.hostSource)
        }
    }

    /// The host list — **asked only for portals.**
    ///
    /// Jellyfin and the provider have no hosts; a fetch for a list that does not
    /// exist there would be a wait without a result. The same source as when playing:
    /// `/sources` answers for a title which hosts and language versions there are,
    /// and a second list would be the place where the two drift apart.
    static let hostSource: (@Sendable (String) async throws -> PortalSourceChoice)? =
        SourceAssembly.portalDataSource(
            width: ImageSizes.pixels(
                forItem: MetricsBoard.phone.poster.height, reference: ImageSizes.reference)
        ).map { source in
            { @Sendable identifier in
                PortalSourceChoice(try await source.host(zu: identifier))
            }
        }

    private var accountSwitch: some View {
        ScrollView {
            AccountSwitchSheet(
                profile: model.profile.profile, active: model.profile.active,
                headerProfile: model.headerProfile,
                escapes: escapes,
                changeProfilePicture: { model.openProfileImageChoice() },
                // **No profile PIN any more** (AP59 N4, 2026-09-30): `nil` hides the row —
                // one PIN for the household, asked when leaving the child profile.
                isProfilePinSet: nil,
                profilePin: {},
                // **In child mode a profile is a door (E23)** — ``ShellModel/switchProfile(_:)``
                // asks it, then the latch of the profile PIN.
                select: { profile in model.switchProfile(profile) },
                handle: { mutate in
                    switch mutate {
                    case .create: model.createProfile()
                    case .manage: model.manageProfiles()
                    }
                },
                // **First close, then open** — see ``SheetState/close(following:)``. Doing both
                // in the same pass gave a black screen: a
                // `fullScreenCover` does not come up while a `sheet` is still closing.
                manage: {
                    model.sheetState.close { model.navigator.show(.settings) }
                },
                isManageable: model.isManageable)
        }
        // **Re-read on opening** (AP49): since the last look a sync may have brought
        // an image or a profile from the TV, and the person sheet is
        // the place where you look for it first.
        .onAppear {
            model.profileImages.load()
            model.profile.load()
        }
        .task {
            escapes = await PinFallbacks.read(cloud: ProfileCloud.attached, ledgerStore: FileStore())
        }
        .presentationDetents([.fraction(SheetID.accountSwitch.portion), .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(MetricsBoard.phone.sheetRadius)
        .presentationBackground(ColorRole.surfaceHigh.color)
    }

    /// Choose the profile picture (AP49).
    ///
    /// **Without a choice no content** — then the sheet was opened from outside without
    /// anyone saying whose picture. It closes again immediately instead of showing a grid
    /// without a target.
    @ViewBuilder
    private var profileImageSheet: some View {
        Group {
            if let choice = model.profileImageChoice {
                ProfilePictureSheet(choice: choice) { chosen in
                    model.saveProfileImage(chosen)
                }
            } else {
                Color.clear.onAppear { model.sheetState.close() }
            }
        }
        .presentationDetents([.fraction(SheetID.profileImage.portion), .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(MetricsBoard.phone.sheetRadius)
        .presentationBackground(ColorRole.surfaceHigh.color)
    }

    /// The profile PIN (AP52) — **without a state no content**, the same rule as with the
    /// image choice: the sheet closes again immediately instead of showing a keypad without a
    /// target.
    ///
    /// **Swiped away means cancelled**: the state falls with the sheet, and a latch without a
    /// PIN switches nothing.
    @ViewBuilder
    private var profilePinSheet: some View {
        Group {
            if let state = model.profilePinState {
                ProfilePinPanel(
                    state: state, administration: model.profilePins(),
                    openLatch: { model.openLatch($0) },
                    latchReleased: { model.latchReleased() },
                    done: { model.closeProfilePin() })
            } else {
                Color.clear.onAppear { model.sheetState.close() }
            }
        }
        .presentationDetents([.fraction(SheetID.profilePin.portion), .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(MetricsBoard.phone.sheetRadius)
        .presentationBackground(ColorRole.surfaceHigh.color)
    }

    /// Network and usage.
    ///
    /// **The rule lives in the management and not in the sheet.** A sheet that kept its
    /// own copy would leave it behind on closing — and the next request
    /// would run under the old one.
    private var networkSheet: some View {
        NetworkSheet(
            route: model.networkMonitor.route,
            rule: Binding(
                get: { model.downloads?.rule ?? NetworkRule() },
                set: { model.downloads?.rule = $0 })
        )
        .presentationDetents([.fraction(SheetID.network.portion), .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(MetricsBoard.phone.sheetRadius)
        .presentationBackground(ColorRole.surfaceHigh.color)
    }

    private var placeholder: some View {
        ZStack {
            ColorRole.surfaceHigh.color.ignoresSafeArea()
            VStack(spacing: MetricsBoard.phone.gutter) {
                Text(verbatim: identifier.rawValue)
                    .font(TypeLevel.section.font)
                    .foregroundStyle(ColorRole.text.color)
                Text(verbatim: "Portion \(identifier.portion)")
                    .font(TypeLevel.label.font)
                    .foregroundStyle(ColorRole.textQuiet.color)
                Button {
                    model.sheetState.open(.sources)
                } label: {
                    Text(verbatim: "Another sheet")
                }
                .buttonStyle(.quiet)
                .padding(.horizontal, MetricsBoard.phone.margin)
            }
        }
    }
}

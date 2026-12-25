import Core
import Flows
import Foundation
import PlaylistKit
import SourceProbe
import Testing

@testable import Features

/// What the schedule must be able to say about itself.
///
/// **The finding of 2026-08-29:** "Currently only one entry is shown for today
/// there." It could not be cleared up — the only diagnostic line hung behind
/// the debug switch and derived its verdict "downloads empty or carrying" from the
/// number of **results**, that is, from what was left
/// after all filters. An empty downloads store and a filter that eats everything looked
/// the same. The same mix-up had already cost half a
/// day on 2026-08-16.
///
/// What is tested is therefore the **distinction**, not the view.
@MainActor
@Suite("The schedule says what the cause is")
struct SportStateTests {

    private func downloads(
        broadcasts: Int = 30_157, inWindow: Int = 4_211, fetchedAgo hours: Double? = 3
    ) -> LiveLibrary.DownloadsState {
        LiveLibrary.DownloadsState(
            broadcasts: broadcasts,
            inWindow: inWindow,
            oldest: Date(timeIntervalSince1970: 1_756_000_000),
            newest: Date(timeIntervalSince1970: 1_756_200_000),
            lastFetched: hours.map { Date().addingTimeInterval(-$0 * 3600) }
        )
    }

    @Test("An empty store blames the store")
    func emptyBacklog() {
        let state = downloads(broadcasts: 0, inWindow: 0)

        #expect(SportModel.state(downloads: state, sportsEvents: 0, inWindow: 0) == .noGuide)
    }

    /// The case that looked like "no downloads" until 2026-08-29: the provider EPG
    /// reaches, measured, about +24 h, and whoever pages to the day after tomorrow
    /// has a full downloads store and still nothing in the window.
    @Test("A store without this day is not an empty store")
    func fullButWrongDay() {
        let state = downloads(inWindow: 0)

        #expect(SportModel.state(downloads: state, sportsEvents: 0, inWindow: 0) == .noWindow)
    }

    /// **The statement at stake.** Broadcasts in the window but no
    /// live sport among them — that blames the filter and not the downloads.
    @Test("Broadcasts without sport blame the filter")
    func filterEatsEverything() {
        let state = downloads()

        #expect(SportModel.state(downloads: state, sportsEvents: 0, inWindow: 0) == .noSport)
    }

    /// The reverse case belongs there too: sports events found in the
    /// look-back, but none begins today. For the viewer that is the same
    /// — for the diagnosis the number stands beside it.
    @Test("Events without a single one today count as without sport")
    func nothingToday() {
        let state = downloads()

        #expect(SportModel.state(downloads: state, sportsEvents: 94, inWindow: 0) == .noSport)
    }

    @Test("With events the schedule is ready")
    func ready() {
        let state = downloads()

        #expect(SportModel.state(downloads: state, sportsEvents: 94, inWindow: 54) == .ready)
    }

    /// The age in the diagnostic line — English like every trace line. What the viewer reads
    /// comes from the catalog since AP96 (M7: until then a fixed German sentence stood in the
    /// header of the Turkish and English interface).
    @Test("The age of the programme guide is named, even if there is none")
    func alter() {
        #expect(SportModel.ageForTrace(nil) == "never fetched")
        #expect(SportModel.ageForTrace(Date().addingTimeInterval(-600)) == "less than an hour ago")
        #expect(SportModel.ageForTrace(Date().addingTimeInterval(-3 * 3600)) == "3 h ago")
        #expect(SportModel.ageForTrace(Date().addingTimeInterval(-72 * 3600)) == "3 days ago")
    }

    /// **The header no longer carries a German sentence** (M7): the words come from the shared
    /// catalog, per language.
    @Test("The age in the header is translated (M7)")
    func ageIsTranslated() {
        let hours = SportsSchedule.ageWords(.hours(3))
        #expect(!hours.contains("sport.age"))
        #expect(hours.contains("3"))
        let perLanguage = ["de", "en", "tr"].map {
            AppLanguageSetting.word("sport.age.hours \(3)", language: $0)
        }
        #expect(Set(perLanguage).count == 3)
        #expect(perLanguage.allSatisfy { !$0.contains("sport.age") })
    }

    @Test("The span of an empty store claims no times")
    func spanEmpty() {
        let emptyState = LiveLibrary.DownloadsState(
            broadcasts: 0, inWindow: 0, oldest: nil, newest: nil, lastFetched: nil)

        #expect(SportModel.stockSpan(emptyState) == "leer")
        #expect(SportModel.stockSpan(downloads()).contains("–"))
    }
}

/// **The self-refresh of the schedule stops when a channel starts** (AP96, Gegenprüfung
/// MUSS-1). The model holds the fetch as a task of its own; `MainView` cancels it as soon as
/// `playing` is set — the cancellation runs on into `LiveLibrary.syncGuide()`. The phone test
/// `GuideAutoRefreshTests` proves the same chain against a source that notes its
/// cancellation.
@MainActor
@Suite("The self-refresh stops for a channel")
struct SportSelfRefreshWiringTests {

    @Test("MainView stops the self-refresh on playing, the view does not hold the fetch")
    func wired() throws {
        let shell = SourceText.strippingCommentLines(try SourceText.readType("MainView", in: .features))
        #expect(shell.contains("if current != nil { sportKeeper.stopFetch() }"))
        let view = SourceText.strippingCommentLines(try SourceText.read("SportView.swift", in: .features))
        #expect(view.contains("model.refreshIfOld(isPlaying: isPlaying())"))
        #expect(!view.contains("await model.refreshIfOld("))
    }
}

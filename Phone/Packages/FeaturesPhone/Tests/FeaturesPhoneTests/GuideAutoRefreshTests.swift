import Core
import Flows
import Foundation
import PlaylistKit
import SourceProbe
import Sport
import Testing

@testable import FeaturesPhone

/// **The schedule's self-refresh stops when a picture starts** (AP96, Gegenprüfung MUSS-1).
///
/// Until then the rule was asked once on entering, with `isPlaying: false` written in, and the
/// fetch — 75 MiB over the provider's only connection — kept loading beside the stream the
/// viewer had just started from the schedule. What is tested is the **connection**: the stop
/// must arrive at the source, not only at a flag.
///
/// Serialized: ``GuideAutoRefresh`` is one for the app.
@MainActor
@Suite("Guide self-refresh stops for a picture", .serialized)
struct GuideAutoRefreshTests {

    actor Ledger {
        private(set) var started = false
        private(set) var cancelled = false
        func start() { started = true }
        func cancel() { cancelled = true }
    }

    /// A source whose guide fetch takes long — and notes whether it was cancelled.
    struct SlowGuideSource: ChannelListingSource {
        let ledger = Ledger()
        let recent: Date?
        var failedAt: Date?

        func channels() async -> ChannelCatalog { .empty }
        func program(forItem channels: [Channel]) async -> [String: [Programme]] { [:] }
        func freshProgramme() async -> Int {
            await ledger.start()
            do {
                try await Task.sleep(for: .seconds(10))
            } catch {
                await ledger.cancel()
            }
            return 0
        }
        func sport(from: Date, until: Date) async -> [SportEvent] { [] }
        func downloadsState() async -> ProgrammeState {
            ProgrammeState(broadcasts: 100, recent: recent, failedAt: failedAt)
        }
    }

    private func waitFor(_ condition: () async -> Bool) async {
        for _ in 0..<100 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test("A running self-refresh is cancelled at the source when a channel starts")
    func stopReachesTheSource() async {
        let source = SlowGuideSource(recent: Date().addingTimeInterval(-7 * 3600))
        let model = LiveModel(source: source)
        #expect(await model.refreshByItself(isPlaying: false))
        await waitFor { await source.ledger.started }
        #expect(model.isAutoRefreshing)

        model.stopRefresh()
        await waitFor { await source.ledger.cancelled }
        #expect(await source.ledger.cancelled)
        #expect(!GuideAutoRefresh.isRunning)
        #expect(!model.isAutoRefreshing)
    }

    @Test("While a picture runs, nothing is fetched")
    func notWhilePlaying() async {
        let source = SlowGuideSource(recent: Date().addingTimeInterval(-7 * 3600))
        let model = LiveModel(source: source)
        #expect(await !model.refreshByItself(isPlaying: true))
        #expect(await !source.ledger.started)
    }

    /// Gegenprüfung SOLL-3: without a network every entry started a new attempt.
    @Test("After a failed attempt the self-refresh pauses")
    func pauseAfterFailure() async {
        let source = SlowGuideSource(
            recent: Date().addingTimeInterval(-7 * 3600), failedAt: Date().addingTimeInterval(-300))
        let model = LiveModel(source: source)
        #expect(await !model.refreshByItself(isPlaying: false))
    }

    /// Every way a picture starts stops it: the taps of the Live tab and the player of the shell.
    @Test("The taps of the Live tab and the shell's player stop the self-refresh")
    func wired() throws {
        let live = SourceText.strippingCommentLines(
            try SourceText.read("Live/LiveView.swift", in: .featuresPhone))
        let tap = try #require(live.range(of: "private func playAndRemember("))
        #expect(live[tap.upperBound...].prefix(200).contains("model.stopRefresh()"))
        let recording = try #require(live.range(of: "private func playAfter("))
        #expect(live[recording.upperBound...].prefix(200).contains("model.stopRefresh()"))

        let shell = SourceText.strippingCommentLines(
            try SourceText.read("Shell/ShellView.swift", in: .featuresPhone))
        #expect(shell.contains("if isPlaying { GuideAutoRefresh.stop() }"))
    }
}

/// **The same age line on both devices** (Gegenprüfung SOLL-9, M7): the schedule's line reads
/// the TV's words, and the Live tab's schedule actually asks for them.
@MainActor
@Suite("Schedule age line like the TV")
struct ScheduleAgeLineTests {

    @Test("The schedule's age line is the TV's sentence")
    func sameSentence() {
        let recent = Date().addingTimeInterval(-3 * 3600 - 60)
        let age = ProgramAge(
            state: ProgrammeState(broadcasts: 100, recent: recent), isRefreshing: false,
            inAgeWords: true, fresh: {})
        #expect(age.text == SportsSchedule.ageWords(SportsSchedule.age(of: recent, now: Date())))
        let list = ProgramAge(
            state: ProgrammeState(broadcasts: 100, recent: recent), isRefreshing: false, fresh: {})
        #expect(list.text != age.text)
    }

    @Test("Both schedule states of the Live tab pass the TV's words")
    func wired() throws {
        let live = SourceText.strippingCommentLines(
            try SourceText.read("Live/LiveView.swift", in: .featuresPhone))
        #expect(live.components(separatedBy: "inAgeWords: true").count - 1 >= 2)
    }
}

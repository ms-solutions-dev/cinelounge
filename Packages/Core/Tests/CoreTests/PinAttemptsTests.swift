import Foundation
import Testing

@testable import Core

@Suite("PIN attempts", .serialized)
struct PinAttemptsTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func fail(_ attempts: PinAttempts, times: Int, at now: Date) {
        for _ in 0..<times { #expect(!attempts.check(now: now) { false }) }
    }

    @Test("After ten failures even the right PIN waits a minute")
    func pausesAfterTen() {
        let attempts = PinAttempts(store: InMemoryStore(), pin: "p")
        fail(attempts, times: 9, at: now)
        #expect(!PinAttempts.lastWasPaused)
        fail(attempts, times: 1, at: now)
        #expect(PinAttempts.lastWasPaused)

        var asked = false
        #expect(
            !attempts.check(now: now + 59) {
                asked = true; return true
            })
        #expect(!asked, "during the pause nothing is compared")
        #expect(attempts.check(now: now + 61) { true })
        #expect(!PinAttempts.lastWasPaused)
    }

    @Test("The right PIN starts the count over")
    func successResets() {
        let attempts = PinAttempts(store: InMemoryStore(), pin: "p")
        fail(attempts, times: 9, at: now)
        #expect(attempts.check(now: now) { true })
        fail(attempts, times: 9, at: now)
        #expect(attempts.check(now: now) { true })
    }

    @Test("The pause survives a restart and belongs to one PIN")
    func storedPerPin() {
        let store = InMemoryStore()
        fail(PinAttempts(store: store, pin: "a"), times: 10, at: now)
        #expect(!PinAttempts(store: store, pin: "a").check(now: now + 5) { true })
        #expect(PinAttempts(store: store, pin: "b").check(now: now + 5) { true })
    }

    @Test("A clock set back does not lock for days")
    func clockSetBack() {
        let attempts = PinAttempts(store: InMemoryStore(), pin: "p")
        fail(attempts, times: 10, at: now)
        #expect(attempts.check(now: now - 86_400) { true })
    }
}

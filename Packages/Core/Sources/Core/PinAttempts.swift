import Foundation
import Synchronization

/// How often a PIN may be wrong before a short pause — **ten times, then a minute.**
///
/// **Decision of 2026-12-25** (AP97, M2). Until then there was no limit, and the reason still
/// holds: a lock after three attempts first hits the parent who mistypes. Ten in a row is no
/// typo any more, and with the pause trying out all 10,000 combinations takes days of sitting
/// there instead of an evening.
///
/// **In the same store as the PIN**, so that ending the app does not lift the pause.
public struct PinAttempts: Sendable {

    public static let limit = 10
    public static let pause: TimeInterval = 60

    private let store: any KeyValueStore
    private let key: String

    /// - Parameter pin: the key the PIN itself lies under — every PIN counts on its own.
    public init(store: any KeyValueStore, pin: String) {
        self.store = store
        self.key = pin + ".versuche"
    }

    /// Runs a check — **or refuses it while the pause lasts**, even for the right digits.
    public func check(now: Date = Date(), _ verify: () -> Bool) -> Bool {
        let (count, until) = state
        // A clock that was set back must not turn the minute into days.
        let left = until.timeIntervalSince(now)
        if left > 0, left <= Self.pause {
            Self.paused.withLock { $0 = true }
            return false
        }
        if verify() {
            Self.paused.withLock { $0 = false }
            if count > 0 { clear() }
            return true
        }
        let reached = count + 1 >= Self.limit
        write(
            count: reached ? 0 : count + 1,
            until: reached ? now.addingTimeInterval(Self.pause) : .distantPast)
        Self.paused.withLock { $0 = reached }
        return false
    }

    /// Forgets the failures — with the PIN they belong to.
    public func clear() { try? store.remove(key) }

    /// Whether the last check was refused because of the pause — **the sentence on the sheet.**
    ///
    /// The checks answer yes or no through many hands; the sheet asks here right after a "no"
    /// instead of every path in between learning a third answer.
    public static var lastWasPaused: Bool { paused.withLock { $0 } }

    private static let paused = Mutex(false)

    private var state: (count: Int, until: Date) {
        let parts = ((try? store.value(for: key)) ?? "").split(separator: ";")
        guard parts.count == 2, let count = Int(parts[0]), let until = Double(parts[1])
        else { return (0, .distantPast) }
        return (count, Date(timeIntervalSince1970: until))
    }

    private func write(count: Int, until: Date) {
        try? store.set("\(count);\(until.timeIntervalSince1970)", for: key)
    }
}

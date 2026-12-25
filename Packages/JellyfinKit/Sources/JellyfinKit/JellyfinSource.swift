import Core
import Foundation
import JellyfinAPI

// Note: the server package ships its own types named `ItemFilter` and
// `Library`. Wherever these names appear, `Core.` is therefore prefixed —
// without it there is no telling which one is meant.

/// Jellyfin as a content source — the first implementation of ``ContentSource``.
///
/// Everything server-specific ends here. What sits above knows only the models
/// from ``Core`` and does not know where they come from. That is why another
/// source later costs a new implementation of this contract instead of a rebuild.
public actor JellyfinSource: ContentSource {

    public let displayName: String

    /// Jellyfin can do this: it repackages the stream and starts wherever you want.
    ///
    /// The implementation is `startTimeTicks` in ``streamQuery(for:accessToken:)``.
    /// Verified against the running server — the request with a start point answers
    /// with 200 and delivers from the given position.
    public nonisolated let canStartAtOffset = true

    /// **The media server owns it**, and that has to stay that way: Jellyfin knows what
    /// has been watched and where someone stopped. If the app kept its own copy on the
    /// side, two truths would drift apart as soon as someone watches something on a
    /// phone or in the web interface — see ``Core/ContentSource/setPlayed(_:for:)``.
    /// ``PlaylistKit/StateSource`` therefore passes this source through unchanged.
    public nonisolated let tracksStateItself = true

    let credentials: ServerCredentials
    let deviceID: String
    let session: URLSession

    /// Whether ``close()`` has already been called.
    ///
    /// A finished `URLSession` accepts no more requests — and it does not say so with
    /// an error but with an Objective-C exception that terminates the app. That is
    /// exactly what happened on a profile switch: the old source was finished while
    /// the startup check of the main view still held it in its hands.
    var closed = false
    let decoder = JellyfinDecoder.make()

    /// Cache for lists.
    ///
    /// The most common complaint about comparable apps is that the library is reloaded
    /// in full on every launch. With a few thousand titles that takes noticeable time.
    /// That is why responses are kept — and since the snapshots (``ListSnapshotStore``)
    /// they also survive a restart.
    ///
    /// **Expired does not mean worthless.** An expired entry is served immediately
    /// anyway, and a background fetch replaces it as soon as the server has answered —
    /// anyone who listens through ``listChanges()`` then shows the new data. Before
    /// this, there was a wait in front of an empty screen at this point, for content
    /// that is 99 % the same.
    var cache: [String: CachedList] = [:]
    let cacheLifetime: Duration

    struct CachedList {
        var items: [MediaItem]
        var stored: ContinuousClock.Instant
        /// From the snapshot of the last session — counts as expired until the server
        /// has confirmed it once.
        var fromSnapshot: Bool
    }

    /// In-flight list fetches, per key.
    ///
    /// The same pattern as in the image cache: whoever requests the same list while it
    /// is already on its way attaches to it instead of asking twice. Without this, the
    /// prewarm and the view loaded the same library at the same time on launch — on a
    /// connection that does not tolerate simultaneous fetches in the first place.
    ///
    /// The tasks are **detached from the waiter**: if the view cancels — area switch,
    /// TV falls asleep — the fetch runs to completion and fills the cache. The result
    /// is needed again shortly anyway.
    var inFlightLists: [String: Task<[MediaItem], any Error>] = [:]

    /// The library list, separately — a different value type, same treatment.
    /// It used to be fetched **three times** on launch (prewarm, Home, library switch)
    /// because it was the only one that was not kept at all.
    var libraryList: (libraries: [Core.Library], stored: ContinuousClock.Instant, fromSnapshot: Bool)?
    var inFlightLibraries: Task<[Core.Library], any Error>?

    /// The catalog counts, separately — a third value type, same treatment.
    ///
    /// **Until 2026-09-13 the count was the only fetch without a memory**, and on the
    /// phone that cost the launch: Home waits for the count of every library before it
    /// shows anything (`JellyfinStartSource`), and the library does too. All other
    /// fetches had long come from the snapshot — the count went to the network every
    /// time, and on a poor cell connection that meant a twelve-second timeout times
    /// two attempts in front of an empty screen, for a number that is the same as last
    /// time. The report `F-021` shows exactly this: `Views` and nine `Items`
    /// fetches, all hitting the timeout.
    ///
    /// `nil` as a value is an answer ("the server gives no number") and is kept; only
    /// an actual number goes to disk.
    var counts: [String: CachedCount] = [:]
    var inFlightCounts: [String: Task<Int?, any Error>] = [:]

    struct CachedCount {
        var value: Int?
        var stored: ContinuousClock.Instant
        var fromSnapshot: Bool
    }

    /// Snapshots on disk, per server and user.
    let snapshots: ListSnapshotStore

    /// The ratings of the series, kept for this session — see
    /// ``mapped(_:)`` and ``Core/SeriesClearances``.
    let seriesApprovals = SeriesClearances()

    /// For whoever wants to learn that a list was replaced in the background.
    var listObservers: [UUID: AsyncStream<Void>.Continuation] = [:]

    /// "Continue Watching" expires faster than the rest: the list changes through
    /// the user's own watching, and progress an hour old would be wrong information.
    /// After a playback it is discarded anyway.
    static let resumableLifetime: Duration = .seconds(60)

    /// When a request last ran — see the reasoning in ``get(_:query:)``.
    var lastCompleted: Date?

    /// The current playback session, as the server issued it.
    ///
    /// Exactly **one**, not one per title: this device only ever plays one, and the
    /// previous session is explicitly cleaned up on the next URL build.
    /// Readable from outside so that carrying it along can be tested.
    var activeSession: PlaybackSession?

    /// How much idle time makes an existing connection suspect.
    ///
    /// **Two seconds, and the number was lowered from twenty.**
    ///
    /// Twenty came from the assumption that connections only died after longer idle
    /// periods. The next report refuted that: at 6:20:53 it shows an answer after 5.8
    /// seconds and at 6:20:59 — six seconds later — none at all. Likewise at 6:23:20
    /// and 6:23:26. Six seconds of pause are therefore enough.
    ///
    /// Two seconds separate a burst of related fetches (a Home screen fires its
    /// fetches within milliseconds) from everything that comes after. The handshake costs
    /// nothing at a 6 ms response time; a dead line costs six seconds of waiting.
    static let idleLimit: TimeInterval = 2

    public init(
        credentials: ServerCredentials,
        deviceID: String,
        cacheLifetime: Duration = .seconds(3600),
        trustStore: CertificateTrustStore = CertificateTrustStore()
    ) {
        self.init(
            credentials: credentials, deviceID: deviceID, cacheLifetime: cacheLifetime,
            trustStore: trustStore, protocols: [])
    }

    /// - Parameter protokolle: For checks only — `URLProtocol` classes that supply
    ///   the server's responses (track K). **A parameter and not a global
    ///   `URLProtocol.registerClass`:** the global registration does not reach this
    ///   dedicated session — tried on 2026-09-25, the fetch bypassed the stub.
    ///   Not public, so that the shared interface stays as it is.
    init(
        credentials: ServerCredentials,
        deviceID: String,
        cacheLifetime: Duration,
        trustStore: CertificateTrustStore,
        protocols: [AnyClass]
    ) {
        self.credentials = credentials
        self.deviceID = deviceID
        self.cacheLifetime = cacheLifetime
        self.displayName = credentials.serverURL.host() ?? credentials.serverURL.absoluteString
        self.snapshots = ListSnapshotStore(
            serverURL: credentials.serverURL,
            userID: credentials.userID
        )

        let config = URLSessionConfiguration.default
        // **Six seconds, and the number is measured.** The server answers this
        // device in 6 milliseconds; the throughput is 120 Mbit/s. What has not arrived
        // after six seconds will not arrive — it is stuck on a connection that has
        // died. Twelve seconds was the right choice as long as the line was
        // suspect; it is not.
        //
        // Short is better here because the second attempt runs on a fresh connection,
        // which then answers in milliseconds. A wait of 24 seconds becomes one of a
        // good six.
        // Back to fifteen. Six came from the assumption that whatever takes longer will
        // not arrive anyway — yet the report contains answers after 5.4 and 5.8
        // seconds, which would have just made it through.
        config.timeoutIntervalForRequest = 15
        config.waitsForConnectivity = false
        // Six, as the default already provides. Lowering it to three was
        // another attempt without evidence — it did not reduce the failures.
        config.httpMaximumConnectionsPerHost = 6
        if !protocols.isEmpty { config.protocolClasses = protocols }
        self.session = URLSession(
            configuration: config,
            delegate: TrustingSessionDelegate(trustStore: trustStore),
            delegateQueue: nil
        )
    }

    /// The enumeration originally belonged here; it now lives in Core so that
    /// the source contract can name it. The alias keeps all existing
    /// spellings (`JellyfinSource.ImageKind`) alive.
    public typealias ImageKind = Core.ImageKind

    // MARK: - Interner Unterbau

    public enum SourceFailure: Error, Equatable {
        case notFound
        case badRequest
        case unauthorized
        case server(status: Int)
        case unreachable
    }

    /// Ends the session and releases its connections.
    ///
    /// Must be called when a source is no longer needed — a
    /// `URLSession` with a delegate otherwise keeps itself alive, along with everything in
    /// its connection pool.
    ///
    /// Afterwards the source rejects every request with `URLError(.cancelled)` instead of handing it to the
    /// finished session. The session itself is ended only after a grace period:
    /// a request that has already passed the lock but is still on its way
    /// to `data(for:)` would otherwise land exactly in the gap in between.
    public func close() {
        guard !closed else { return }
        closed = true
        session.getAllTasks { $0.forEach { $0.cancel() } }
        Task { [session] in
            try? await Task.sleep(for: .seconds(30))
            session.invalidateAndCancel()
        }
    }

    // MARK: - Antwortformen
}

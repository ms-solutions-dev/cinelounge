import Core
import Foundation
import JellyfinAPI

/// The requests underneath.
extension JellyfinSource {

    var authorization: String {
        JellyfinConnection.authorizationHeader(
            deviceID: deviceID,
            deviceName: JellyfinConnection.deviceKind,
            token: credentials.accessToken
        )
    }

    func get<T: Decodable>(_ path: String, query: [String: String] = [:]) async throws -> T {
        var components = URLComponents(
            url: credentials.serverURL.appending(path: path),
            resolvingAgainstBaseURL: false
        )
        if !query.isEmpty {
            components?.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = components?.url else { throw SourceFailure.badRequest }

        var request = URLRequest(url: url)
        request.setValue(authorization, forHTTPHeaderField: "Authorization")

        // **A discarding of the connection pool before almost every request used to be here,
        // and it destroyed more than it helped.**
        //
        // The reasoning: a reused connection sometimes does not answer at all, a fresh
        // one in 6 ms — so discard before every request after a short idle.
        // The report afterwards showed something that did not exist before:
        // "**new** connection, no response received". `flush` clears the pool for
        // the whole session, and whatever was still in flight at that moment goes with it.
        // A problem that hit individual requests became one that hit all of them.
        //
        // The finding about reused connections remains correct. The remedy was
        // wrong, and it is not replaced here by the next attempt: as long as
        // it is not proven that a remedy helps, none is better than one that
        // knocks over something else on the side.

        // **Two attempts, and the reason is in the device's diagnostic report.**
        //
        // It contains timeouts on ordinary fetches on the home network —
        // once even on `Users/…/Views`, while nothing else was running. Measured,
        // the read rate of the same server fluctuates between 9 and 500 Mbit/s, depending
        // on which part of the file is being fetched. A connection that
        // hits such a dip stalls; a new one usually gets through immediately.
        //
        // So better **wait shorter and ask again** than wait once for long:
        // the timeout stands at twelve seconds, and two attempts take, in the
        // worst case, as long as one did before — only the second often ends with
        // a result instead of an error message.
        for attempt in 0..<2 {
            do {
                let (data, response) = try await load(request)
                guard let http = response as? HTTPURLResponse else {
                    throw SourceFailure.unreachable
                }

                switch http.statusCode {
                case 200...299:
                    // **Parsing gets a step of its own.** When it was in the same
                    // block, a format error became "unreachable" — that is, the
                    // message that points to the server. Whoever then reads the diagnostic report
                    // searches the network, while in truth a response does not match
                    // the expected fields.
                    do {
                        return try decoder.decode(T.self, from: data)
                    } catch {
                        Diagnostics.failure(url, step: "Parse response", error: error)
                        throw SourceFailure.badRequest
                    }
                case 401:
                    throw SourceFailure.unauthorized
                case 404:
                    throw SourceFailure.notFound
                default:
                    throw SourceFailure.server(status: http.statusCode)
                }
            } catch let failure as SourceFailure {
                throw failure
            } catch  where Self.wasCancelled(error) {
                // **A cancellation is not a server problem, and reporting it as one was
                // the bug behind "No response. Is the server running?".**
                //
                // Cancellation happens with every ordinary action: the viewer
                // switches the area while Home is still loading, or the
                // TV falls asleep and tvOS suspends the app. Both end the
                // running requests — and both ended up here as "unreachable", that is,
                // as a message that points to the server, while nothing is wrong with it.
                //
                // This can be read in the server log: not a single rejected
                // login, but "Unexpected end of request content" at exactly those
                // times. The message stayed afterwards because nothing cleared it —
                // so only signing out and in again helped, which rebuilds
                // everything.
                //
                // The cancellation is passed on as what it is. Whoever catches it
                // should be able to recognise it.
                throw CancellationError()
            } catch  where attempt == 0 && Self.isWorthRetrying(error) {
                // **The attempt number and not a declaration of intent.** Here
                // "second attempt" stood, written *before* the second one ran — in the
                // report that looked like three attempts, and which took how long was
                // not recognisable at all.
                Diagnostics.failure(url, step: "Load data (attempt 1 of 2)", error: error)
                // **The second attempt needs a fresh line, otherwise it is
                // the same attempt.** That is exactly why the first approach failed: the
                // device's diagnostic report showed two timeouts
                // in a row on the same address — with a server that answers in fifty
                // milliseconds from another machine.
                //
                // tvOS releases network connections when an app goes to the background
                // ("socket resource reclaim", Technote 2277), but keeps the socket
                // in the pool. Whoever writes to it waits until the timeout and
                // gets no error — and because the pool holds several, it also catches
                // the second attempt. Apple names no remedy for this other than
                // one: catch it.
                //
                // `flush` is the place intended for this; its description says it
                // literally: future requests run over a **new** connection.
                guard !closed else { throw URLError(.cancelled) }
                await withCheckedContinuation { continuation in
                    session.flush { continuation.resume() }
                }
                continue
            } catch {
                Diagnostics.failure(url, step: "Load data", error: error)
                throw SourceFailure.unreachable
            }
        }
        // Reachable only if the second attempt also ended with `continue` — which
        // does not happen, because `attempt == 0` rules it out. The compiler does not know
        // that, and a `fatalError` at this point would be a bet.
        throw SourceFailure.unreachable
    }

    /// A tiny request, only to measure the response time.
    ///
    /// `System/Info/Public` and not the library: the response is a few hundred
    /// bytes and needs no key. What is to be measured is the path, not
    /// the server's work.
    public func reachable() async -> Bool {
        var request = URLRequest(url: credentials.serverURL.appending(path: "System/Info/Public"))
        // No cache — otherwise the second pass measures the device's
        // memory and not the network.
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.timeoutInterval = 5
        guard let (_, response) = try? await load(request),
            let http = response as? HTTPURLResponse
        else { return false }
        return http.statusCode == 200
    }

    /// Every request of this source goes through here — see ``closed``.
    func load(_ request: URLRequest) async throws -> (Data, URLResponse) {
        guard !closed else { throw URLError(.cancelled) }
        return try await session.data(for: request)
    }

    /// Whether a second attempt can help.
    ///
    /// Only for line disturbances. Everything else — a rejected login, an
    /// unreadable result — would come back the same way the second time and would cost only
    /// waiting before the same message.
    static func isWorthRetrying(_ error: any Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .timedOut, .networkConnectionLost, .cannotConnectToHost, .notConnectedToInternet:
            return true
        default:
            return false
        }
    }

    /// Whether an error was in truth a cancellation.
    ///
    /// Two forms occur, and both do happen: `CancellationError` from Swift's
    /// concurrency, and `URLError.cancelled` from `URLSession` — depending
    /// on whether the cancellation catches the task or the request first.
    static func wasCancelled(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        return false
    }

    /// Sends a message about the playback state and does **not** evaluate the response.
    ///
    /// Intent, not negligence. These three messages accompany
    /// playback, they do not carry it: a failure must not abort a running movie.
    /// With progress that would happen every few seconds.
    ///
    /// That this is no hypothetical case was shown by the test server: if no user is attached
    /// to the session — when signing in via a server key instead
    /// of via a user account —, a plugin module of the server interferes in the
    /// aftermath, and `Sessions/Playing/Progress` answers with 400 **although**
    /// the state arrived and could be read under `Sessions` with position and pause flag.
    /// Whoever takes the status code for the truth aborts on an
    /// error that does not exist.
    func announce<Body: Encodable>(_ path: String, body: Body, step: String) async {
        let url = credentials.serverURL.appending(path: path)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(authorization, forHTTPHeaderField: "Authorization")

        do {
            request.httpBody = try JSONEncoder().encode(body)
            // **The status code counts here too** (AP6 · Q5). A rejected
            // session report used to pass as done: in the
            // server's web interface the device then does not appear, the
            // progress has nothing to attach to — and the trace
            // says nothing about it.
            //
            // Nothing is thrown anyway: ``beginSession(for:)`` and
            // ``endSession(for:at:)`` carry their `throws` as inherited decoration,
            // and their error path in the player never runs. What was missing is the
            // **information**, not a second dead path.
            let (_, response) = try await load(request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                Diagnostics.failure(url, step: step, error: SourceFailure.badRequest)
            }
        } catch {
            Diagnostics.failure(url, step: step, error: error)
        }
    }

    /// Seconds into the hundred-nanosecond units the server expects.
    ///
    /// Unusable values become zero and are not passed on. The reason lies
    /// with the engines: whoever asks for the position before the first frame gets
    /// an occasional value below zero from VLC and `NaN` from AVFoundation when the
    /// duration is still unknown. The server would take the former as state —
    /// "Continue Watching" then starts at a time that does not exist. The latter
    /// and any value beyond the number range aborts the program at the conversion to `Int`,
    /// right in the middle of a running playback.
    static func ticks(_ seconds: TimeInterval) -> Int {
        guard seconds > 0, seconds.isFinite,
            let ticks = Int(exactly: (seconds * ItemMapping.ticksPerSecond).rounded())
        else { return 0 }
        return ticks
    }
}

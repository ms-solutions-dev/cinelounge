import Core
import Foundation
import ImageIO

/// **The crests of the schedule, fetched with the sync and kept on disk** (AP96).
///
/// The section opens without a network, from the store — that is one of the things that are
/// good about it and must stay. A crest that only arrives when the card is drawn would break
/// that: without a network the rail would show empty circles, with a thin line it would fill in
/// piece by piece. The crests are therefore fetched where the fixtures are fetched
/// (``LiveLibrary/syncFixtures(from:)``), once per address, and the cards read them from here.
///
/// **A card never depends on a crest.** Rows from the guide alone never have one, Formula 1
/// has none at ESPN either; the cards draw the initials instead
/// (``Flows/SportsSchedule/initials(_:)`` in the views).
///
/// **The caches folder and not the documents.** A crest can be fetched again at any time; on
/// the TV the caches folder is the only place that may be written anyway, and if the system
/// clears it, the next sync fills it again — until then the view falls back to the web
/// address.
public struct SportCrestStore: Sendable {

    /// Fetches an address — `nil` for anything other than an answer with content.
    public typealias Fetch = @Sendable (URL) async -> Data?

    private let folder: URL
    private let fetch: Fetch

    /// The store of the app — one folder for both devices.
    public static let shared = SportCrestStore()

    public init(folder: URL? = nil, session: URLSession = .shared) {
        self.init(
            folder: folder ?? Self.defaultFolder,
            fetch: { address in
                guard let (bytes, reply) = try? await session.data(from: address),
                    (reply as? HTTPURLResponse)?.statusCode == 200, !bytes.isEmpty
                else { return nil }
                return bytes
            })
    }

    init(folder: URL, fetch: @escaping Fetch) {
        self.folder = folder
        self.fetch = fetch
    }

    static var defaultFolder: URL {
        let caches =
            FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("SportCrests", isDirectory: true)
    }

    /// How many crests are fetched at the same time — the same courtesy towards someone
    /// else's free server as ``SportFixtureSource/concurrently``.
    static let concurrently = 4

    /// **A file name per address that stays the same across program runs.**
    ///
    /// FNV-1a over the address, not `hashValue`: Swift seeds its hashes anew on every start,
    /// and a name that changes with every start finds nothing it stored yesterday.
    static func fileName(for remote: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in remote.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        let suffix = URL(string: remote)?.pathExtension.lowercased() ?? ""
        // No `svg`: ImageIO does not read it, so it is never a crest here (Gegenprüfung SOLL-5).
        let known = ["png", "jpg", "jpeg", "webp"].contains(suffix) ? suffix : "img"
        return String(hash, radix: 16) + "." + known
    }

    /// The stored file of a crest — `nil` if it was never fetched.
    public func file(for remote: String) -> URL? {
        let file = folder.appendingPathComponent(Self.fileName(for: remote))
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    /// **Whether bytes are an image** — what ImageIO can read (Gegenprüfung SOLL-5).
    ///
    /// Every answer with status 200 used to be stored: the login page of a hotel Wi-Fi or an
    /// error page lay in the store as a "crest" for good, because only missing files are
    /// fetched again.
    static func isImage(_ bytes: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
            CGImageSourceGetCount(source) > 0
        else { return false }
        return CGImageSourceCreateImageAtIndex(source, 0, nil) != nil
    }

    /// Where a crest is fetched from — **ESPN's scaled version** for ESPN's logos
    /// (Gegenprüfung SOLL-5): the plain address delivers 500 × 500 pixels (15 KB, measured),
    /// drawn at 24 to 48 points; the combiner delivers 160 × 160 for a third of it.
    static func fetchAddress(for remote: URL) -> URL {
        guard remote.host == "a.espncdn.com", remote.path.hasPrefix("/i/") else { return remote }
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "a.espncdn.com"
        parts.path = "/combiner/i"
        parts.queryItems = [
            URLQueryItem(name: "img", value: remote.path),
            URLQueryItem(name: "h", value: "160"),
            URLQueryItem(name: "w", value: "160"),
        ]
        return parts.url ?? remote
    }

    /// Whether a crest has to be fetched — never stored, or stored as something that is not an
    /// image. **Broken entries heal on the next sync.**
    private func needsFetch(_ remote: String) -> Bool {
        guard let stored = file(for: remote) else { return true }
        guard let bytes = try? Data(contentsOf: stored), Self.isImage(bytes) else {
            try? FileManager.default.removeItem(at: stored)
            return true
        }
        return false
    }

    /// **What a card loads**: the stored file, otherwise the web address — `nil` without a crest.
    public func address(for remote: String?) -> URL? {
        guard let remote, !remote.isEmpty else { return nil }
        return file(for: remote) ?? URL(string: remote)
    }

    /// Fetches every crest that is not stored yet.
    ///
    /// - Returns: How many were newly stored.
    @discardableResult
    public func fetchMissing(_ remotes: [String]) async -> Int {
        var missing: [(remote: String, address: URL)] = []
        var seen: Set<String> = []
        for remote in remotes where !remote.isEmpty && seen.insert(remote).inserted {
            guard needsFetch(remote), let address = URL(string: remote) else { continue }
            missing.append((remote, Self.fetchAddress(for: address)))
        }
        guard !missing.isEmpty else { return 0 }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let folder = folder
        let fetch = fetch
        return await withTaskGroup(of: Bool.self) { group in
            var next = 0
            var stored = 0
            func trigger() {
                guard next < missing.count else { return }
                let entry = missing[next]
                next += 1
                group.addTask {
                    guard let bytes = await fetch(entry.address), Self.isImage(bytes) else { return false }
                    let target = folder.appendingPathComponent(Self.fileName(for: entry.remote))
                    return (try? bytes.write(to: target, options: .atomic)) != nil
                }
            }
            for _ in 0..<Self.concurrently { trigger() }
            while let written = await group.next() {
                if written { stored += 1 }
                trigger()
            }
            return stored
        }
    }
}

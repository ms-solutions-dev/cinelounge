import Foundation

/// A set of fields as JSON in a ``KeyValueStore`` — **the form that ``FileStore``
/// means.**
///
/// **Why this exists and why not six lines in every type.** Storing a structure in a
/// string store forces a decision: delimiters or JSON. Delimiters have already caused damage
/// three times in this project — `;` against `\n`, U+001F against `\t`, and `fresh:from` in one
/// word, because "`UserDefaults` does not tolerate nested dictionaries". Each time the
/// character was chosen correctly and was still wrong, because the **other side** took a
/// different one.
///
/// Here the decision is made once: JSON, readably indented, keys sorted. Indented, because a
/// file should be viewable — that was one of the reasons to make it a file. Sorted, so that
/// two equal states look equal; otherwise a comparison would depend on the whim of the
/// dictionary.
///
/// **Unreadable yields `nil` and no error.** ``FileStore`` cannot leave a half file behind
/// — it writes completely and replaces. But something can still be written into it by hand,
/// and then "like new" is the only answer that keeps the app running. **What was there is set
/// aside first** (AP97): the next write would otherwise replace it for good.
public enum RecordSheet {

    /// Reads a stored set of fields.
    public static func read<Content: Decodable>(
        _ contentType: Content.Type = Content.self, under key: String, from store: any KeyValueStore
    ) -> Content? {
        guard let text = try? store.value(for: key), let raw = text.data(using: .utf8)
        else { return nil }
        do {
            return try JSONDecoder().decode(Content.self, from: raw)
        } catch {
            // **Another shape is not damage:** some readers try the old format after the new one.
            // Only what is no JSON at all counts.
            if (try? JSONSerialization.jsonObject(with: raw, options: .fragmentsAllowed)) == nil,
                reported.memorize("read " + key)
            {
                try? store.set(text, for: key + damagedSuffix)
                Diagnostics.defect(
                    "Structure store: “\(key)” is damaged and starts anew — the old content is kept aside",
                    since: nil, area: "Ablage")
            }
            return nil
        }
    }

    /// Where a damaged entry is set aside.
    static let damagedSuffix = ".beschaedigt"

    private static let reported = ReportedKeys()

    /// Writes a set of fields.
    ///
    /// **A failure is reported once per key** (AP97, 2026-12-25). Until then it was silent, with
    /// the reasoning that ``FileStore`` reports at startup if it may not write anywhere — but a
    /// disk that fills up later was seen by nobody.
    public static func write(
        _ content: some Encodable, under key: String, in store: any KeyValueStore
    ) {
        let writer = JSONEncoder()
        writer.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let raw = try? writer.encode(content),
            let text = String(data: raw, encoding: .utf8)
        else { return }
        do {
            try store.set(text, for: key)
        } catch {
            guard reported.memorize("write " + key) else { return }
            Diagnostics.defect(
                "Structure store: “\(key)” not written: \(Diagnostics.explain(error))",
                since: nil, area: "Ablage")
        }
    }

    /// **Nothing remembered means: no entry.** A file with an empty list says the same thing
    /// and looks like a setting that nobody made.
    public static func cleanUp(_ key: String, in store: any KeyValueStore) {
        try? store.remove(key)
    }
}

/// Which keys have already been reported in this run.
final class ReportedKeys: @unchecked Sendable {
    private let lock = NSLock()
    private var keys: Set<String> = []

    /// `true` if the key is new — then it is reported.
    func memorize(_ key: String) -> Bool {
        lock.withLock { keys.insert(key).inserted }
    }
}

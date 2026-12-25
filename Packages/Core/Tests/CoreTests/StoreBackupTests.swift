import Foundation
import Testing

@testable import Core

/// **The structure survives the clearing of the cache** (2026-10-03): On the TV it
/// lives in Caches, and tvOS may empty Caches.
@Suite("Store backup")
struct StoreBackupTests {

    private func newStore() -> (FileStore, URL, UserDefaults) {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "store-backup-\(UUID().uuidString)", directoryHint: .isDirectory)
        let suite = "store-backup-\(UUID().uuidString)"
        let backup = UserDefaults(suiteName: suite)!
        return (FileStore(folder: folder, backup: backup), folder, backup)
    }

    @Test("A cleared folder comes back from the backup, with the old modification time")
    func clearedFolderComesBack() throws {
        let (store, folder, _) = newStore()
        try store.set("{\"regal\":[1,2,3]}", for: "regalordnung")
        let previous = try #require(store.changed("regalordnung"))

        try FileManager.default.removeItem(at: folder)  // the system clears

        #expect(try store.value(for: "regalordnung") == "{\"regal\":[1,2,3]}")
        let following = try #require(store.changed("regalordnung"))
        #expect(abs(following.timeIntervalSince(previous)) < 1, "restored does not count as freshly changed")
    }

    @Test("Deleted is deleted — also in the backup")
    func deletionHitsBoth() throws {
        let (store, folder, _) = newStore()
        try store.set("x", for: "pin")
        try store.remove("pin")
        try? FileManager.default.removeItem(at: folder)
        #expect(throws: SecureStore.Failure.notFound) { try store.value(for: "pin") }
    }

    @Test("Oversized stays only in the file, and an old state disappears from the backup")
    func oversizedIsDropped() throws {
        let (store, folder, _) = newStore()
        try store.set("klein", for: "bild")
        try store.set(String(repeating: "a", count: StoreBackup.entryLimit + 1), for: "bild")
        try FileManager.default.removeItem(at: folder)
        #expect(throws: SecureStore.Failure.notFound) { try store.value(for: "bild") }
    }

    /// **The still-frame ledger fits** (AP71, 2026-10-11): indented JSON just over the
    /// limit is saved compactly and comes back after the clearing as the same JSON.
    @Test("Indented JSON over the limit is backed up compactly")
    func backedUpCompactly() throws {
        let (store, folder, _) = newStore()
        let entries = (0..<2200).map { ["id": "titel-\($0)", "stelle": "\($0 * 7)"] }
        let writer = JSONEncoder()
        writer.outputFormatting = [.prettyPrinted, .sortedKeys]
        let pretty = String(data: try writer.encode(["journal": entries]), encoding: .utf8)!
        #expect(pretty.utf8.count > StoreBackup.entryLimit, "\(pretty.utf8.count) Bytes")
        #expect(StoreBackup.compact(pretty).utf8.count <= StoreBackup.entryLimit)
        try store.set(pretty, for: "stand.p1")
        try FileManager.default.removeItem(at: folder)
        let back = try store.value(for: "stand.p1")
        let read = try JSONDecoder().decode([String: [[String: String]]].self, from: Data(back.utf8))
        #expect(read["journal"] == entries)
    }

    @Test("What is not JSON stays as it is")
    func noJSON() {
        #expect(StoreBackup.compact("a\tb") == "a\tb")
    }

    @Test("The budget holds")
    func budgetHolds() throws {
        let (store, folder, backup) = newStore()
        let storeName = folder.lastPathComponent
        let block = String(repeating: "b", count: StoreBackup.entryLimit)
        for i in 0..<20 { try store.set(block, for: "eintrag\(i)") }
        let backedUp = (0..<20).filter { backup.data(forKey: "ablage§\(storeName)§eintrag\($0)") != nil }
        #expect(!backedUp.isEmpty)
        #expect(backedUp.count * StoreBackup.entryLimit <= StoreBackup.budget)
    }

    /// Three full ledgers used to leave no place for the profile book (AP97, M4).
    @Test("A small entry gets a place, the largest gives way")
    func smallBeforeLarge() throws {
        let (store, folder, _) = newStore()
        for number in 1...3 {
            try store.set(String(repeating: "a", count: 90 * 1024 + number), for: "stand.p\(number)")
        }
        try store.set(String(repeating: "b", count: 40 * 1024), for: "profiles")
        try FileManager.default.removeItem(at: folder)

        #expect(try store.value(for: "profiles").count == 40 * 1024)
        #expect(try store.value(for: "stand.p1").count == 90 * 1024 + 1)
        #expect(throws: SecureStore.Failure.notFound) { try store.value(for: "stand.p3") }
    }

    @Test("A large entry does not push a smaller one out")
    func largeDoesNotDisplace() throws {
        let (store, folder, _) = newStore()
        for number in 1...6 {
            try store.set(String(repeating: "a", count: 48 * 1024), for: "klein\(number)")
        }
        try store.set(String(repeating: "b", count: 90 * 1024), for: "gross")
        try FileManager.default.removeItem(at: folder)
        for number in 1...6 { #expect((try? store.value(for: "klein\(number)")) != nil) }
    }
}

@Suite("Record sheet")
struct RecordSheetDamageTests {

    @Test("A damaged entry is set aside before the next write replaces it")
    func damagedIsKept() throws {
        let store = InMemoryStore()
        let key = "stand.\(UUID().uuidString)"
        try store.set("{\"stand\": {\"titel", for: key)

        #expect(RecordSheet.read([String: Int].self, under: key, from: store) == nil)
        RecordSheet.write(["neu": 1], under: key, in: store)

        #expect(try store.value(for: key + RecordSheet.damagedSuffix) == "{\"stand\": {\"titel")
        #expect(RecordSheet.read([String: Int].self, under: key, from: store) == ["neu": 1])
    }

    /// Readers that try an older format after the new one must not leave copies behind.
    @Test("Another shape is not damage")
    func otherShapeIsNoDamage() throws {
        let store = InMemoryStore()
        let key = "liste.\(UUID().uuidString)"
        try store.set("[\"a\"]", for: key)
        #expect(RecordSheet.read([String: Int].self, under: key, from: store) == nil)
        #expect((try? store.value(for: key + RecordSheet.damagedSuffix)) == nil)
    }
}

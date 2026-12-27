// Copyright Ayers Electronics Inc. All rights reserved.
import Foundation
import SQLite3

/// The words found in the photos and files the person chose, kept only in the app's private storage.
/// It holds no copy of a photo or file. Used from one queue.
final class PhoneIndex {
    struct Failure: LocalizedError {
        var errorDescription: String? { "Howland could not open what it has read. Unlock the phone, or delete it and start again." }
    }

    struct Place {
        let id: Int
        let kind: String
        let name: String
        /// The system's saved permission for a folder. Photos need none.
        let bookmark: Data?
        let items: Int
    }

    struct Item {
        let id: Int
        let place: Int
        let kind: String
        let key: String
        let name: String
        /// Read from the small copy the phone keeps of a photo in iCloud, where small print may be missing.
        let small: Bool
    }

    struct Match {
        let id: Int
        let item: Item
        /// A PDF page, or a part of a text file. Zero for a picture.
        let page: Int
        let text: String
        let about: String
        let snippet: String
        /// False when only some of the words were found.
        let whole: Bool
    }

    private enum Value { case text(String), number(Int), data(Data?) }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private static let columns = "words.rowid, item.id, item.place, item.kind, item.key, item.name, passage.page, words.text, words.about, item.small"
    private static let joined = "words JOIN passage ON passage.id = words.rowid JOIN item ON item.id = passage.item"
    private var db: OpaquePointer?

    init(file: URL) throws {
        #if os(iOS)
        // The file and everything SQLite writes beside it can be read only while the phone is unlocked.
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FILEPROTECTION_COMPLETE
        #else
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
        #endif
        guard sqlite3_open_v2(file.path, &db, flags, nil) == SQLITE_OK else {
            sqlite3_close(db)
            db = nil
            throw Failure()
        }
        try run("PRAGMA secure_delete = ON")
        try run("PRAGMA temp_store = MEMORY")
        try run("CREATE TABLE IF NOT EXISTS place(id INTEGER PRIMARY KEY, kind TEXT NOT NULL, name TEXT NOT NULL, bookmark BLOB)")
        try run("""
            CREATE TABLE IF NOT EXISTS item(id INTEGER PRIMARY KEY, place INTEGER NOT NULL, kind TEXT NOT NULL,
            key TEXT NOT NULL, name TEXT NOT NULL, stamp TEXT NOT NULL,
            small INTEGER NOT NULL, UNIQUE(place, key))
            """)
        try run("CREATE TABLE IF NOT EXISTS passage(id INTEGER PRIMARY KEY, item INTEGER NOT NULL, page INTEGER NOT NULL)")
        try run("CREATE INDEX IF NOT EXISTS passage_item ON passage(item)")
        try run("CREATE VIRTUAL TABLE IF NOT EXISTS words USING fts5(text, about, tokenize = 'porter unicode61 remove_diacritics 2')")
    }

    deinit { sqlite3_close(db) }

    // MARK: Places

    func places() throws -> [Place] {
        var all: [Place] = []
        try run("SELECT id, kind, name, bookmark, (SELECT count(*) FROM item WHERE place = place.id) FROM place ORDER BY id") { row in
            all.append(Place(id: Self.number(row, 0), kind: Self.text(row, 1), name: Self.text(row, 2),
                             bookmark: Self.data(row, 3), items: Self.number(row, 4)))
        }
        return all
    }

    func addPlace(kind: String, name: String, bookmark: Data? = nil) throws {
        try run("INSERT INTO place(kind, name, bookmark) VALUES(?, ?, ?)", [.text(kind), .text(name), .data(bookmark)])
    }

    func renew(_ place: Int, bookmark: Data) throws {
        try run("UPDATE place SET bookmark = ? WHERE id = ?", [.data(bookmark), .number(place)])
    }

    func removePlace(_ id: Int) throws {
        try all {
            try clear("SELECT id FROM item WHERE place = ?", [.number(id)])
            try run("DELETE FROM place WHERE id = ?", [.number(id)])
        }
    }

    // MARK: Items

    /// What is already read in one place: its key, number and when it last changed.
    func known(_ place: Int) throws -> [String: (id: Int, stamp: String)] {
        var all: [String: (id: Int, stamp: String)] = [:]
        try run("SELECT key, id, stamp FROM item WHERE place = ?", [.number(place)]) { row in
            all[Self.text(row, 0)] = (Self.number(row, 1), Self.text(row, 2))
        }
        return all
    }

    func put(place: Int, kind: String, key: String, name: String, stamp: String, small: Bool = false, about: String,
             passages: [(page: Int, text: String)]) throws {
        try all {
            try clear("SELECT id FROM item WHERE place = ? AND key = ?", [.number(place), .text(key)])
            try run("INSERT INTO item(place, kind, key, name, stamp, small) VALUES(?, ?, ?, ?, ?, ?)",
                    [.number(place), .text(kind), .text(key), .text(name), .text(stamp), .number(small ? 1 : 0)])
            let item = Int(sqlite3_last_insert_rowid(db))
            for passage in passages {
                try run("INSERT INTO passage(item, page) VALUES(?, ?)", [.number(item), .number(passage.page)])
                try run("INSERT INTO words(rowid, text, about) VALUES(?, ?, ?)",
                        [.number(Int(sqlite3_last_insert_rowid(db))), .text(passage.text), .text(about)])
            }
        }
    }

    func remove(items: [Int]) throws {
        guard !items.isEmpty else { return }
        try all { for id in items { try clear("SELECT ?", [.number(id)]) } }
    }

    func item(ofPassage id: Int) throws -> (item: Item, page: Int, text: String)? {
        try matches("SELECT \(Self.columns), '' FROM \(Self.joined) WHERE words.rowid = ?", [.number(id)], whole: true)
            .first.map { ($0.item, $0.page, $0.text) }
    }

    // MARK: Search

    /// Passages with every word first, then those with some. One long file cannot fill the list.
    func search(_ question: String, limit: Int = 6) throws -> [Match] {
        let terms = PhoneText.terms(question)
        guard !terms.isEmpty else { return [] }
        var found: [Match] = []
        for (joiner, whole) in [(" AND ", true), (" OR ", false)] {
            let list = try matches("""
                SELECT \(Self.columns), snippet(words, 0, '', '', '…', 32) FROM \(Self.joined)
                WHERE words MATCH ? ORDER BY bm25(words, 1.0, 2.0) LIMIT 60
                """, [.text(terms.joined(separator: joiner))], whole: whole)
            for match in list where found.count < limit {
                let same = found.filter { $0.item.id == match.item.id }
                if same.count < 2, !same.contains(where: { $0.page == match.page }) { found.append(match) }
            }
            if terms.count == 1 { break }
        }
        return found
    }

    private func matches(_ sql: String, _ values: [Value], whole: Bool) throws -> [Match] {
        var all: [Match] = []
        try run(sql, values) { row in
            let item = Item(id: Self.number(row, 1), place: Self.number(row, 2), kind: Self.text(row, 3),
                            key: Self.text(row, 4), name: Self.text(row, 5), small: Self.number(row, 9) == 1)
            all.append(Match(id: Self.number(row, 0), item: item, page: Self.number(row, 6), text: Self.text(row, 7),
                             about: Self.text(row, 8), snippet: Self.text(row, 10), whole: whole))
        }
        return all
    }

    // MARK: SQLite

    private func clear(_ items: String, _ values: [Value]) throws {
        try run("DELETE FROM words WHERE rowid IN (SELECT id FROM passage WHERE item IN (\(items)))", values)
        try run("DELETE FROM passage WHERE item IN (\(items))", values)
        try run("DELETE FROM item WHERE id IN (\(items))", values)
    }

    /// Everything or nothing, so a stop or a locked phone never leaves half an item.
    private func all(_ changes: () throws -> Void) throws {
        try run("BEGIN IMMEDIATE")
        do {
            try changes()
            try run("COMMIT")
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    private func run(_ sql: String, _ values: [Value] = [], row: ((OpaquePointer) -> Void)? = nil) throws {
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &prepared, nil) == SQLITE_OK, let statement = prepared else { throw Failure() }
        defer { sqlite3_finalize(statement) }
        for (offset, value) in values.enumerated() {
            let place = Int32(offset + 1)
            switch value {
            case .text(let text): sqlite3_bind_text(statement, place, text, -1, Self.transient)
            case .number(let number): sqlite3_bind_int64(statement, place, Int64(number))
            case .data(.some(let data)):
                _ = data.withUnsafeBytes { sqlite3_bind_blob(statement, place, $0.baseAddress, Int32($0.count), Self.transient) }
            case .data(.none): sqlite3_bind_null(statement, place)
            }
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: row?(statement)
            case SQLITE_DONE: return
            default: throw Failure()
            }
        }
    }

    private static func number(_ row: OpaquePointer, _ column: Int32) -> Int { Int(sqlite3_column_int64(row, column)) }

    private static func text(_ row: OpaquePointer, _ column: Int32) -> String {
        sqlite3_column_text(row, column).map { String(cString: $0) } ?? ""
    }

    private static func data(_ row: OpaquePointer, _ column: Int32) -> Data? {
        sqlite3_column_blob(row, column).map { Data(bytes: $0, count: Int(sqlite3_column_bytes(row, column))) }
    }
}

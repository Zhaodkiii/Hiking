import CryptoKit
import Foundation
import Security
import SQLite3

/// A single connection, confined to ChatStore. Never interpolate a value into SQL.
nonisolated final class ChatDatabase {
    private var handle: OpaquePointer?
    private let key: SymmetricKey
    private let managesMedia: Bool
    let directory: URL?
    let files: URL

    static func fingerprint(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    static func root(server: URL, account: Int64) -> URL {
        URL.applicationSupportDirectory.appending(path: "MapChat", directoryHint: .isDirectory)
            .appending(path: fingerprint(Data(server.absoluteString.utf8)), directoryHint: .isDirectory)
            .appending(path: String(account), directoryHint: .isDirectory)
    }

    private static func keyQuery(_ directory: URL) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "Hiking.MapChat.v1",
         kSecAttrAccount as String: directory.deletingLastPathComponent().lastPathComponent + "/" + directory.lastPathComponent]
    }

    private static func loadKey(_ directory: URL) throws -> SymmetricKey {
        var query = keyQuery(directory)
        query[kSecReturnData as String] = true
        var data: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &data)
        if status == errSecSuccess, let bytes = data as? Data { return SymmetricKey(data: bytes) }
        guard status == errSecItemNotFound else { throw ChatFailure.storage }
        let key = SymmetricKey(size: .bits256)
        query.removeValue(forKey: kSecReturnData as String)
        query[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { throw ChatFailure.storage }
        return key
    }

    init(directory: URL?, notificationSchema: String? = nil) throws {
        self.directory = directory
        managesMedia = notificationSchema == nil
        files = directory ?? FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        if var folder = directory {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.protectionKey: FileProtectionType.complete])
            var flags = URLResourceValues()
            flags.isExcludedFromBackup = true
            try folder.setResourceValues(flags)
            key = try Self.loadKey(folder)
        } else {
            key = SymmetricKey(size: .bits256)
        }
        for name in managesMedia ? ["Outbound", "Media"] : [] {
            try FileManager.default.createDirectory(at: files.appending(path: name), withIntermediateDirectories: true,
                                                     attributes: [.protectionKey: FileProtectionType.complete])
        }
        let filename = directory?.appending(path: notificationSchema == nil ? "chat-18l-v14.sqlite" : "notifications.sqlite").path ?? ":memory:"
        guard sqlite3_open(filename, &handle) == SQLITE_OK else { throw ChatFailure.storage }
        try script("PRAGMA foreign_keys=ON; PRAGMA recursive_triggers=ON; PRAGMA busy_timeout=1000;")
        if let notificationSchema { try script(notificationSchema); return }
        switch try rows("PRAGMA user_version").first?.first {
        case "0": try script(ChatSchema.initial)
        case "14": break
        default: throw ChatFailure.storage
        }

    }

    deinit {
        sqlite3_close_v2(handle)
        if directory == nil { try? FileManager.default.removeItem(at: files) }
    }

    func erase() {
        sqlite3_close_v2(handle)
        handle = nil
        if let directory { Self.removeAccount(at: directory) }
        else { try? FileManager.default.removeItem(at: files) }
    }

    static func removeAccount(at directory: URL) {
        SecItemDelete(Self.keyQuery(directory) as CFDictionary)
        try? FileManager.default.removeItem(at: directory)
    }

    private func script(_ sql: String) throws {
        guard let handle, sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw ChatFailure.storage }
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try script("BEGIN IMMEDIATE")
        do {
            let value = try body()
            try script("COMMIT")
            if managesMedia { try? reclaim() }
            return value
        } catch {
            try? script("ROLLBACK")
            throw error
        }
    }

    @discardableResult
    func rows(_ sql: String, _ arguments: [(any Sendable)?] = []) throws -> [[String]] {
        var statement: OpaquePointer?
        guard let handle, sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { throw ChatFailure.storage }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_bind_parameter_count(statement) == arguments.count else { throw ChatFailure.storage }
        for (index, item) in arguments.enumerated() {
            let parameter = Int32(index + 1)
            let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            let code: Int32
            switch item {
            case nil: code = sqlite3_bind_null(statement, parameter)
            case let text as String:
                code = sqlite3_bind_text(statement, parameter, text, Int32(text.utf8.count), copy)
            case let bytes as Data:
                code = bytes.withUnsafeBytes { sqlite3_bind_blob(statement, parameter, $0.baseAddress, Int32($0.count), copy) }
            case let integer as Int: code = sqlite3_bind_int64(statement, parameter, Int64(integer))
            case let integer as Int64: code = sqlite3_bind_int64(statement, parameter, integer)
            case let real as Double: code = sqlite3_bind_double(statement, parameter, real)
            default: throw ChatFailure.storage
            }
            guard code == SQLITE_OK else { throw ChatFailure.storage }
        }
        var result: [[String]] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                result.append((0..<sqlite3_column_count(statement)).map {
                    let count = Int(sqlite3_column_bytes(statement, $0))
                    if sqlite3_column_type(statement, $0) == SQLITE_BLOB, let blob = sqlite3_column_blob(statement, $0) {
                        return Data(bytes: blob, count: count).base64EncodedString()
                    }
                    guard let bytes = sqlite3_column_text(statement, $0) else { return "" }
                    return String(decoding: UnsafeBufferPointer(start: bytes, count: count), as: UTF8.self)
                })
            case SQLITE_DONE: return result
            default: throw ChatFailure.storage
            }
        }
    }

    private func location(_ relative: String) throws -> URL {
        let parts = relative.components(separatedBy: "/")
        guard parts.count == 2, ["Outbound", "Media"].contains(parts[0]),
              UUID(uuidString: parts[1]) != nil else { throw ChatFailure.storage }
        return files.appending(path: relative)
    }

    /// Journal a unique name before touching disk. A crash before the owner commits leaves a recoverable orphan.
    func stage(_ bytes: Data, outbound: Bool) throws -> String {
        guard let handle, sqlite3_get_autocommit(handle) != 0 else { throw ChatFailure.storage }
        let path = (outbound ? "Outbound/" : "Media/") + UUID().uuidString
        try rows("INSERT INTO file_gc VALUES(?)", [path])
        guard let protected = try AES.GCM.seal(bytes, using: key).combined else { throw ChatFailure.storage }
        try protected.write(to: location(path), options: [.atomic, .completeFileProtection])
        return path
    }

    func readFile(_ path: String) throws -> Data {
        let bytes = try Data(contentsOf: location(path), options: .mappedIfSafe)
        return try AES.GCM.open(AES.GCM.SealedBox(combined: bytes), using: key)
    }

    /// Deletion triggers run in the same transaction as the owning rows. Never unlink before COMMIT.
    func reclaim(all: Bool = false) throws {
        guard let handle, sqlite3_get_autocommit(handle) != 0 else { return }
        for row in try rows("SELECT path FROM file_gc ORDER BY rowid LIMIT ?", [all ? -1 : 128]) {
            let path = row[0]
            if try rows("""
                SELECT 1 FROM transfer WHERE path=? UNION ALL SELECT 1 FROM image_draft WHERE path=?
                UNION ALL SELECT 1 FROM media_cache WHERE path=? LIMIT 1
                """, [path,path,path]).isEmpty {
                do { try FileManager.default.removeItem(at: location(path)) }
                catch CocoaError.fileNoSuchFile {}
                catch { continue }
            }
            try rows("DELETE FROM file_gc WHERE path=?", [path])
        }
    }

    func seal(_ item: some Encodable) throws -> Data {
        let data = try JSONEncoder().encode(item)
        guard let bytes = try AES.GCM.seal(data, using: key).combined else { throw ChatFailure.storage }
        return bytes
    }

    func unseal<T: Decodable>(_ value: String) throws -> T {
        guard let data = Data(base64Encoded: value) else { throw ChatFailure.storage }
        let bytes = try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key)
        return try JSONDecoder().decode(T.self, from: bytes)
    }
}

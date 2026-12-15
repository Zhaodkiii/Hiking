import CryptoKit
import Foundation
import Security
import SQLite3

/// A single connection, confined to ChatStore. Never interpolate a value into SQL.
nonisolated final class ChatDatabase {
    private var handle: OpaquePointer?
    private let key: SymmetricKey
    let directory: URL?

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

    init(directory: URL?) throws {
        self.directory = directory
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
        let filename = directory?.appending(path: "chat-v1.sqlite").path ?? ":memory:"
        guard sqlite3_open(filename, &handle) == SQLITE_OK else { throw ChatFailure.storage }
        try script("PRAGMA foreign_keys=ON; PRAGMA busy_timeout=1000;")
        switch try rows("PRAGMA user_version").first?.first {
        case "0": try script(ChatSchema.initial)
        case "1": break
        default: throw ChatFailure.storage
        }
        try script("""
            CREATE TABLE IF NOT EXISTS image_draft(
                room TEXT PRIMARY KEY REFERENCES thread ON DELETE CASCADE,
                selection TEXT NOT NULL, info BLOB NOT NULL, bytes BLOB NOT NULL, expires_ms INTEGER NOT NULL
            );
            """)
    }

    deinit { sqlite3_close_v2(handle) }

    func erase() {
        sqlite3_close_v2(handle)
        handle = nil
        if let directory {
            SecItemDelete(Self.keyQuery(directory) as CFDictionary)
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private func script(_ sql: String) throws {
        guard let handle, sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw ChatFailure.storage }
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try script("BEGIN IMMEDIATE")
        do {
            let value = try body()
            try script("COMMIT")
            return value
        } catch {
            try? script("ROLLBACK")
            throw error
        }
    }

    @discardableResult
    func rows(_ sql: String, _ arguments: [String?] = []) throws -> [[String]] {
        var statement: OpaquePointer?
        guard let handle, sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { throw ChatFailure.storage }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_bind_parameter_count(statement) == arguments.count else { throw ChatFailure.storage }
        for (index, item) in arguments.enumerated() {
            let parameter = Int32(index + 1)
            let code = item.map { sqlite3_bind_text(statement, parameter, $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
                ?? sqlite3_bind_null(statement, parameter)
            guard code == SQLITE_OK else { throw ChatFailure.storage }
        }
        var result: [[String]] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                result.append((0..<sqlite3_column_count(statement)).map {
                    sqlite3_column_text(statement, $0).map { String(cString: $0) } ?? ""
                })
            case SQLITE_DONE: return result
            default: throw ChatFailure.storage
            }
        }
    }

    func seal(_ item: some Encodable) throws -> String {
        let data = try JSONEncoder().encode(item)
        guard let bytes = try AES.GCM.seal(data, using: key).combined else { throw ChatFailure.storage }
        return bytes.base64EncodedString()
    }

    func unseal<T: Decodable>(_ value: String) throws -> T {
        guard let data = Data(base64Encoded: value) else { throw ChatFailure.storage }
        let bytes = try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key)
        return try JSONDecoder().decode(T.self, from: bytes)
    }
}

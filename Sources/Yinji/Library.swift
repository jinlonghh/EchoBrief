import CryptoKit
import Foundation
import SQLite3

struct Recording: Identifiable, Equatable, Sendable {
    let id: String
    let url: URL
    let title: String
    let date: Date
    let size: Int
    let modified: Date

    // A rename retains the cached notes. Replacing or trimming the audio invalidates them.
    var revision: String {
        let identity = "\(id)|\(modified.timeIntervalSinceReferenceDate)|\(size)"
        return SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

enum Library {
    static let voiceMemos = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Library/Group Containers/group.com.apple.VoiceMemos.shared/Recordings")
    static let formats: Set<String> = ["m4a", "mp3", "wav", "aif", "aiff", "aac", "caf", "flac"]
    static func scan(_ folder: URL, voiceMemos: Bool) throws -> [Recording] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
                                         .creationDateKey, .contentModificationDateKey]
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys),
                                                                options: [.skipsHiddenFiles])
        let metadata = voiceMemos ? memoMetadata(in: folder) : [:]
        return files.compactMap { url -> Recording? in
            guard formats.contains(url.pathExtension.lowercased()),
                  let info = try? url.resourceValues(forKeys: keys), info.isRegularFile == true,
                  info.isSymbolicLink != true else { return nil }
            let memo = metadata[url.lastPathComponent]
            if memo?.deleted == true { return nil }
            let created = info.creationDate ?? .distantPast
            let modified = info.contentModificationDate ?? created
            var statInfo = stat()
            let id = stat(url.path, &statInfo) == 0
                ? "\(statInfo.st_dev)-\(statInfo.st_ino)-\(created.timeIntervalSinceReferenceDate)" : url.path
            return Recording(id: id, url: url, title: memo?.title ?? url.deletingPathExtension().lastPathComponent,
                             date: memo?.date ?? created, size: info.fileSize ?? 0, modified: modified)
        }.sorted { ($0.date, $0.url.path) > ($1.date, $1.url.path) }
    }

    private struct Memo {
        let title: String?
        let date: Date?
        let deleted: Bool
    }

    // Voice Memos uses a private schema. Only query known columns that exist on this Mac.
    private static func memoMetadata(in folder: URL) -> [String: Memo] {
        var db: OpaquePointer?
        let path = folder.appending(path: "CloudRecordings.db").path
        guard FileManager.default.fileExists(atPath: path) else { return [:] }
        let opened = sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(db) }
        guard opened == SQLITE_OK else { return [:] }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(ZCLOUDRECORDING)", -1, &statement, nil) == SQLITE_OK else { return [:] }
        var columns = Set<String>()
        while sqlite3_step(statement) == SQLITE_ROW {
            columns.insert(String(cString: sqlite3_column_text(statement, 1)).uppercased())
        }
        sqlite3_finalize(statement)
        guard columns.contains("ZPATH") else { return [:] }
        let titles = ["ZCUSTOMLABELFORSORTING", "ZENCRYPTEDTITLE", "ZCUSTOMLABEL"].filter(columns.contains)
        let title = (titles.map { "NULLIF(\($0), '')" } + ["NULL"]).joined(separator: ", ")
        let date = columns.contains("ZDATE") ? "ZDATE" : "NULL"
        let deleted = columns.contains("ZEVICTIONDATE") ? "ZEVICTIONDATE IS NOT NULL AND ZEVICTIONDATE > 0" : "0"
        let sql = "SELECT ZPATH, \(titles.isEmpty ? "NULL" : "COALESCE(\(title))"), \(date), \(deleted) FROM ZCLOUDRECORDING"
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [:] }
        defer { sqlite3_finalize(statement) }
        var result: [String: Memo] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let path = sqlite3_column_text(statement, 0) else { continue }
            let name = (String(cString: path) as NSString).lastPathComponent
            let title = sqlite3_column_text(statement, 1).map { String(cString: $0) }
            let date = sqlite3_column_type(statement, 2) == SQLITE_NULL ? nil :
                Date(timeIntervalSinceReferenceDate: sqlite3_column_double(statement, 2))
            result[name] = Memo(title: title, date: date, deleted: sqlite3_column_int(statement, 3) != 0)
        }
        return result
    }
}

struct YinjiError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

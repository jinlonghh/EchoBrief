import CryptoKit
import Foundation
import SQLite3

struct Recording: Identifiable, Equatable, Sendable {
    let id: String
    let url: URL?
    let title: String
    let date: Date
    let size: Int
    let modified: Date
    let fileIdentity: String?
    let isFromWatch: Bool

    // Keep existing notes attached to the audio file across renames and library metadata changes.
    var revision: String {
        let identity = "\(fileIdentity ?? id)|\(modified.timeIntervalSinceReferenceDate)|\(size)"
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
        let memos = voiceMemos ? memoMetadata(in: folder) : nil
        let localFiles = Dictionary(uniqueKeysWithValues: files.map { ($0.lastPathComponent, $0) })

        func recording(file: URL?, memo: Memo?) -> Recording? {
            var audio: URL?
            var identity: String?
            var created = Date.distantPast
            var modified = Date.distantPast
            var size = 0
            if let file, let info = try? file.resourceValues(forKeys: keys),
               info.isRegularFile == true, info.isSymbolicLink != true {
                audio = file
                created = info.creationDate ?? .distantPast
                modified = info.contentModificationDate ?? created
                size = info.fileSize ?? 0
                var statInfo = stat()
                identity = stat(file.path, &statInfo) == 0
                    ? "\(statInfo.st_dev)-\(statInfo.st_ino)-\(created.timeIntervalSinceReferenceDate)" : file.path
            }
            guard let id = memo?.id ?? identity else { return nil }
            let filename = memo?.filename ?? audio?.lastPathComponent
            let title = memo?.title ?? filename.map { ($0 as NSString).deletingPathExtension } ?? "未命名录音"
            return Recording(id: id, url: audio, title: title, date: memo?.date ?? created,
                             size: size, modified: modified, fileIdentity: identity, isFromWatch: memo?.isFromWatch ?? false)
        }

        let result: [Recording]
        if let memos {
            result = memos.compactMap { memo in
                recording(file: memo.filename.flatMap { localFiles[$0] }, memo: memo)
            }
        } else {
            result = files.filter { formats.contains($0.pathExtension.lowercased()) }
                .compactMap { recording(file: $0, memo: nil) }
        }
        return result.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
    }

    private struct Memo {
        let id: String
        let filename: String?
        let title: String?
        let date: Date?
        let isFromWatch: Bool
    }

    // Return nil for an unreadable/unsupported schema, [] for a genuinely empty collection.
    private static func memoMetadata(in folder: URL) -> [Memo]? {
        var db: OpaquePointer?
        let path = folder.appending(path: "CloudRecordings.db").path
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let opened = sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(db) }
        guard opened == SQLITE_OK else { return nil }
        sqlite3_busy_timeout(db, 300)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(ZCLOUDRECORDING)", -1, &statement, nil) == SQLITE_OK else { return nil }
        var columns = Set<String>()
        while sqlite3_step(statement) == SQLITE_ROW {
            columns.insert(String(cString: sqlite3_column_text(statement, 1)).uppercased())
        }
        sqlite3_finalize(statement)
        guard columns.contains("ZPATH") else { return nil }
        let titles = ["ZCUSTOMLABELFORSORTING", "ZENCRYPTEDTITLE", "ZCUSTOMLABEL"].filter(columns.contains)
        let title = (titles.map { "NULLIF(\($0), '')" } + ["NULL"]).joined(separator: ", ")
        let date = columns.contains("ZDATE") ? "ZDATE" : "NULL"
        // macOS 26 Voice Memos' All Recordings and CapturedOnWatch smart-folder predicates.
        let playable = columns.contains("ZFLAGS") ? "(ZFLAGS & 6) != 0" : "1"
        let active = columns.contains("ZEVICTIONDATE") ? "ZEVICTIONDATE IS NULL" : "1"
        let watch = columns.contains("ZSHAREDFLAGS") ? "(ZSHAREDFLAGS & 64) != 0" : "0"
        let sql = """
            SELECT ROWID, ZPATH, \(titles.isEmpty ? "NULL" : "COALESCE(\(title))"), \(date), \(watch)
            FROM ZCLOUDRECORDING WHERE \(active) AND \(playable)
            """
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        var result: [Memo] = []
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            let path = sqlite3_column_text(statement, 1).map { String(cString: $0) }
            let filename = path.flatMap { $0.isEmpty ? nil : ($0 as NSString).lastPathComponent }
            let title = sqlite3_column_text(statement, 2).map { String(cString: $0) }
            let date = sqlite3_column_type(statement, 3) == SQLITE_NULL ? nil :
                Date(timeIntervalSinceReferenceDate: sqlite3_column_double(statement, 3))
            result.append(Memo(id: "voice-memo-\(sqlite3_column_int64(statement, 0))", filename: filename,
                               title: title, date: date, isFromWatch: sqlite3_column_int(statement, 4) != 0))
            status = sqlite3_step(statement)
        }
        return status == SQLITE_DONE ? result : nil
    }
}

struct YinjiError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

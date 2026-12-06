import Foundation
import SQLite3

private func check(_ condition: @autoclosure () throws -> Bool, line: Int = #line) throws {
    guard try condition() else { throw YinjiError("Check failed on line \(line)") }
}

private func require<T>(_ value: T?, line: Int = #line) throws -> T {
    guard let value else { throw YinjiError("Missing value on line \(line)") }
    return value
}

private func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
}

func libraryTracksRenamesAndMemoTitles() throws {
    let dir = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let first = dir.appending(path: "memo.m4a")
    try Data([1]).write(to: first)
    try Data().write(to: dir.appending(path: "other.txt"))
    let initial = try require(Library.scan(dir, voiceMemos: false).only)
    let renamed = dir.appending(path: "renamed.m4a")
    try FileManager.default.moveItem(at: first, to: renamed)
    let next = try require(Library.scan(dir, voiceMemos: false).only)
    try check(next.title == "renamed")
    try check(initial.revision == next.revision)
    try Data([1, 2]).write(to: renamed)
    try check(try Library.scan(dir, voiceMemos: false).only?.revision != next.revision)

    var db: OpaquePointer?
    try check(sqlite3_open(dir.appending(path: "CloudRecordings.db").path, &db) == SQLITE_OK)
    defer { sqlite3_close(db) }
    try check(sqlite3_exec(db, "CREATE TABLE ZCLOUDRECORDING (ZPATH TEXT, ZENCRYPTEDTITLE TEXT, ZDATE REAL); INSERT INTO ZCLOUDRECORDING VALUES ('renamed.m4a','会议',123);", nil, nil, nil) == SQLITE_OK)
    let memo = try require(Library.scan(dir, voiceMemos: true).only)
    try check(memo.title == "会议")
    try check(memo.date == Date(timeIntervalSinceReferenceDate: 123))
    try check(sqlite3_exec(db, "UPDATE ZCLOUDRECORDING SET ZENCRYPTEDTITLE='例会';", nil, nil, nil) == SQLITE_OK)
    try check(try Library.scan(dir, voiceMemos: true).only?.title == "例会")
    try FileManager.default.removeItem(at: renamed)
    try check(try Library.scan(dir, voiceMemos: true).only?.id == memo.id)
    try check(try Library.scan(dir, voiceMemos: true).only?.url == nil)
}

// A Watch recording is part of both collections. Its synchronized origin may be
// the only available metadata while the audio is still on another device.
func voiceMemoCollections() throws {
    let dir = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appending(path: "local.m4a")
    try Data([1]).write(to: file)
    let previous = try require(Library.scan(dir, voiceMemos: false).only)
    var db: OpaquePointer?
    try check(sqlite3_open(dir.appending(path: "CloudRecordings.db").path, &db) == SQLITE_OK)
    defer { sqlite3_close(db) }
    let setup = """
        CREATE TABLE ZCLOUDRECORDING (ZPATH TEXT, ZCUSTOMLABEL TEXT, ZFLAGS INTEGER, ZSHAREDFLAGS INTEGER, ZEVICTIONDATE REAL);
        INSERT INTO ZCLOUDRECORDING VALUES
            ('local.m4a', 'Local', 66, 0, NULL),
            ('watch.m4a', 'Watch', 4, 65, NULL),
            (NULL, 'Pending', 2, NULL, NULL),
            ('deleted.m4a', 'Deleted', 4, 64, 0),
            (NULL, 'Not playable', 1, 64, NULL);
        """
    try check(sqlite3_exec(db, setup, nil, nil, nil) == SQLITE_OK)
    let first = try Library.scan(dir, voiceMemos: true)
    try check(first.count == 3)
    let watch = try require(first.filter(\.isFromWatch).only)
    try check(watch.title == "Watch" && watch.url == nil)
    try check(first.first { $0.title == "Local" }?.revision == previous.revision)
    try Data([2]).write(to: dir.appending(path: "watch.m4a"))
    let downloaded = try require(Library.scan(dir, voiceMemos: true).filter(\.isFromWatch).only)
    try check(downloaded.id == watch.id && downloaded.url?.lastPathComponent == "watch.m4a")
    try check(try Library.scan(dir, voiceMemos: false).allSatisfy { !$0.isFromWatch })
}

private extension Array {
    var only: Element? { count == 1 ? first : nil }
}

func cliPropagatesFailureAndTimeout() async throws {
    let dir = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let text = try await CLI.run(URL(filePath: "/bin/cat"), [], in: dir, input: "录音摘要")
    try check(text == "录音摘要")
    for (tool, args) in [("/usr/bin/false", []), ("/bin/sleep", ["30"])] {
        do {
            _ = try await CLI.run(URL(filePath: tool), args, in: dir, timeout: .milliseconds(100))
        } catch is YinjiError {
            continue
        }
        throw YinjiError("Expected a CLI failure for \(tool)")
    }
}

// Exercise both Kimi CLI contracts without using an account or sending requests.
func kimiReceivesTranscript() async throws {
    let dir = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let audio = dir.appending(path: "memo.m4a")
    try Data([1]).write(to: audio)
    let recording = try require(Library.scan(dir, voiceMemos: false).only)
    let cache = try Notes.directory(for: recording)
    defer { try? FileManager.default.removeItem(at: cache) }
    try "周五读书会".write(to: cache.appending(path: "transcript-zh-CN.txt"), atomically: true, encoding: .utf8)
    let stub = dir.appending(path: "kimi")
    let variants = [
        ("--print --quiet", "test \"$1\" = --agent-file && test -f \"$2\" && test \"$3\" = --quiet && grep -q 周五读书会"),
        ("--prompt", "test \"$1\" = --agent-file && test -f \"$2\" && test \"$3\" = -p && grep -q 周五读书会 transcript.txt")
    ]
    for (help, verify) in variants {
        let script = "#!/bin/sh\nif [ \"$1\" = --help ]; then echo '\(help)'; exit; fi\n\(verify) || exit 1\necho 测试摘要\n"
        try script.write(to: stub, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stub.path)
        let summary = try await Notes.summarize(recording: recording, agent: .kimi, executable: stub, language: "zh-CN") { _ in }
        try check(summary == "测试摘要")
    }
}

// Opt-in because this test sends its generated sample to the selected CLI's model service.
func summarizeSyntheticRecording() async throws {
    let dir = try temporaryFolder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let agent = try require(Agent(rawValue: ProcessInfo.processInfo.environment["YINJI_TEST_AGENT"] ?? ""))
    let executable = try require(agent.executable)
    let audio = dir.appending(path: "test.m4a")
    _ = try await CLI.run(URL(filePath: "/usr/bin/say"), ["-v", "Tingting", "-o", "sample.aiff",
        "明天下午三点去图书馆参加读书会。请记得带上那本蓝色的书。"], in: dir)
    _ = try await CLI.run(URL(filePath: "/usr/bin/afconvert"), ["-f", "m4af", "-d", "aac", "sample.aiff", audio.path], in: dir)
    let recording = try require(Library.scan(dir, voiceMemos: false).first { $0.url?.lastPathComponent == "test.m4a" })
    let cache = try Notes.directory(for: recording)
    defer { try? FileManager.default.removeItem(at: cache) }
    let summary = try await Notes.summarize(recording: recording, agent: agent, executable: executable,
                                            language: "zh-CN", model: ProcessInfo.processInfo.environment["YINJI_TEST_MODEL"] ?? "",
                                            progress: { print($0) })
    try check(summary.contains("图书馆"))
    try check(try String(contentsOf: cache.appending(path: Notes.resultName(agent, "zh-CN")), encoding: .utf8) == summary)
}

@main
enum Smoke {
    static func main() async {
        do { try await verify() }
        catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }

    static func verify() async throws {
        try libraryTracksRenamesAndMemoTitles()
        try voiceMemoCollections()
        try await cliPropagatesFailureAndTimeout()
        try await kimiReceivesTranscript()
        if ProcessInfo.processInfo.environment["YINJI_TEST_AGENT"] != nil {
            try await summarizeSyntheticRecording()
        }
        print("Yinji checks passed")
    }
}

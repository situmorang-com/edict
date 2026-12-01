import Foundation
import Testing
@testable import EdictKit

@Suite("Watch folder — the scan")
struct WatchFolderScanTests {

    private let start = Date(timeIntervalSinceReferenceDate: 1_000)
    private func entry(_ name: String, size: Int, added: TimeInterval) -> WatchFolderScan.Entry {
        .init(path: "/watch/\(name)", size: size, added: start.addingTimeInterval(added))
    }
    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(100 + seconds) }

    @Test("A new file is handed over once its size has held for the settle time")
    func settles() {
        var scan = WatchFolderScan(since: start, settle: 1.5)
        #expect(scan.step([entry("a.m4a", size: 100, added: 5)], now: at(0)).isEmpty)
        #expect(scan.isWaiting)
        // Still growing: the wait starts again.
        #expect(scan.step([entry("a.m4a", size: 400, added: 5)], now: at(2)).isEmpty)
        #expect(scan.step([entry("a.m4a", size: 400, added: 5)], now: at(3)).isEmpty)
        #expect(scan.step([entry("a.m4a", size: 400, added: 5)], now: at(3.5)) == ["/watch/a.m4a"])
        #expect(!scan.isWaiting)
    }

    @Test("Two looks a moment apart are not proof the file is whole")
    func burst() {
        var scan = WatchFolderScan(since: start, settle: 1.5)
        let a = entry("a.m4a", size: 100, added: 5)
        #expect(scan.step([a], now: at(0)).isEmpty)
        #expect(scan.step([a], now: at(0.01)).isEmpty)
        #expect(scan.step([a], now: at(0.02)).isEmpty)
        #expect(scan.isWaiting)
    }

    @Test("Files that were there before the watch began are never touched")
    func olderFiles() {
        var scan = WatchFolderScan(since: start)
        let old = entry("old.m4a", size: 100, added: -60)
        #expect(scan.step([old], now: at(0)).isEmpty)
        #expect(scan.step([old], now: at(10)).isEmpty)
        #expect(!scan.isWaiting)
    }

    @Test("A file is handed over once, however often the folder changes afterwards")
    func once() {
        var scan = WatchFolderScan(since: start)
        let a = entry("a.m4a", size: 100, added: 5)
        _ = scan.step([a], now: at(0))
        #expect(scan.step([a], now: at(2)) == ["/watch/a.m4a"])
        #expect(scan.step([a], now: at(4)).isEmpty)
        // b arrived before a did: the watch has already moved past it.
        let both = [a, entry("b.m4a", size: 50, added: 3)]
        _ = scan.step(both, now: at(6))
        #expect(scan.step(both, now: at(8)).isEmpty)
    }

    @Test("The watch moves forward to the newest file handed over, for the next launch")
    func since() {
        var scan = WatchFolderScan(since: start)
        let files = [entry("b.m4a", size: 1, added: 9), entry("a.m4a", size: 1, added: 4)]
        _ = scan.step(files, now: at(0))
        #expect(scan.step(files, now: at(2)) == ["/watch/a.m4a", "/watch/b.m4a"])     // oldest arrival first
        #expect(scan.since == start.addingTimeInterval(9))
        // A new scan started from there, as after a relaunch, takes neither again.
        var next = WatchFolderScan(since: scan.since)
        _ = next.step(files, now: at(10))
        #expect(next.step(files, now: at(12)).isEmpty)
    }

    @Test("Empty files, hidden files and half-written downloads wait or are ignored")
    func partials() {
        var scan = WatchFolderScan(since: start)
        let entries = [
            entry("empty.m4a", size: 0, added: 5),
            entry(".hidden.m4a", size: 10, added: 5),
            entry("talk.m4a.crdownload", size: 10, added: 5),
            entry("talk.m4a.icloud", size: 10, added: 5),
        ]
        _ = scan.step(entries, now: at(0))
        #expect(scan.step(entries, now: at(5)).isEmpty)
        // The empty one is still being waited for; the others never were.
        #expect(scan.isWaiting)
    }

    @Test("A file that disappears while settling is forgotten")
    func vanished() {
        var scan = WatchFolderScan(since: start)
        _ = scan.step([entry("a.m4a", size: 100, added: 5)], now: at(0))
        #expect(scan.step([], now: at(2)).isEmpty)
        #expect(!scan.isWaiting)
    }
}

@Suite("Watch folder — a real folder", .serialized)
@MainActor
struct WatchFolderLiveTests {

    private func makeFolder() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("edict-watch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("A recording dropped into the folder is handed over; one already there is not")
    func dropped() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(repeating: 1, count: 64).write(to: folder.appendingPathComponent("before.m4a"))
        try await Task.sleep(for: .milliseconds(50))

        var received: [String] = []
        var progress: [Date] = []
        let watcher = WatchFolder(
            accepts: { $0.pathExtension == "m4a" },
            onProgress: { progress.append($0) },
            onFiles: { received += $0.map(\.lastPathComponent) }
        )
        let began = Date()
        #expect(watcher.start(folder: folder, since: began))
        defer { watcher.stop() }

        try await Task.sleep(for: .milliseconds(50))
        try Data(repeating: 2, count: 128).write(to: folder.appendingPathComponent("after.m4a"))
        try Data(repeating: 3, count: 128).write(to: folder.appendingPathComponent("notes.txt"))

        // One settle interval for the second look, with room to spare.
        for _ in 0..<80 where received.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
        #expect(received == ["after.m4a"])
        #expect(progress.count == 1)
        #expect((progress.first ?? .distantPast) > began)
    }

    @Test("A folder that does not exist cannot be watched, and stopping is safe twice")
    func missing() {
        let watcher = WatchFolder(accepts: { _ in true }, onFiles: { _ in })
        #expect(!watcher.start(folder: URL(fileURLWithPath: "/nonexistent/edict-\(UUID().uuidString)"), since: Date()))
        #expect(!watcher.isWatching)
        watcher.stop()
        watcher.stop()
    }
}

@Suite("Watch folder — settings")
@MainActor
struct WatchFolderSettingsTests {

    @Test("Choosing a folder starts the watch from now; clearing it stops")
    func choose() {
        let settings = Settings(defaults: EphemeralDefaults())
        let now = Date(timeIntervalSinceReferenceDate: 5_000)
        settings.setWatchFolder(URL(fileURLWithPath: "/Users/budi/Recordings"), now: now)
        #expect(settings.watchFolderPath == "/Users/budi/Recordings")
        #expect(settings.watchFolderSince == now)
        settings.setWatchFolder(nil)
        #expect(settings.watchFolderPath == nil)
    }

    @Test("The folder is shown the way the user knows it")
    func display() {
        #expect(ImportSection.displayPath("/Users/budi/Recordings", home: "/Users/budi") == "~/Recordings")
        #expect(ImportSection.displayPath("/Users/budi", home: "/Users/budi") == "~")
        #expect(ImportSection.displayPath("/Volumes/Audio", home: "/Users/budi") == "/Volumes/Audio")
        #expect(ImportSection.displayPath("/Users/budiman/x", home: "/Users/budi") == "/Users/budiman/x")
    }
}

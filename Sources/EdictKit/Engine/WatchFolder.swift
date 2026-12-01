import Foundation

// MARK: - The scan, as a pure function

/// Decides which files in a watched folder are new recordings ready to transcribe.
///
/// Three rules, each from a way this goes wrong:
///
/// - **New means added to the folder after the watch began**, by the date the file arrived there
///   and not the date it was last changed. A voice memo copied in today keeps the modification date
///   of the day it was recorded, and a rule on that date would never see it.
/// - **Ready means the same size for a while.** A recording still being copied or downloaded is a
///   file that exists and cannot be read yet; queueing it would file a failed import. Two looks
///   are not enough by themselves: a copy raises a burst of folder events, and two looks a
///   millisecond apart see the same size mid-write. The size has to hold for `settle`.
/// - **Once only.** A file handed over is remembered, so a later change to the folder does not
///   queue it again.
public struct WatchFolderScan: Sendable {

    public struct Entry: Sendable, Hashable {
        public var path: String
        public var size: Int
        /// When the file arrived in the folder.
        public var added: Date

        public init(path: String, size: Int, added: Date) {
            self.path = path
            self.size = size
            self.added = added
        }
    }

    /// Files added at or before this are not touched: they were there before the watch began, or
    /// were handed over in an earlier run.
    public private(set) var since: Date
    /// How long a file's size must hold before the file is taken to be whole.
    public let settle: TimeInterval
    /// Seen, by path, with the size they had and when they first had it.
    private var settling: [String: (size: Int, at: Date)] = [:]
    private var handedOver: Set<String> = []

    public init(since: Date, settle: TimeInterval = 1.5) {
        self.since = since
        self.settle = settle
    }

    /// True while a file has been seen and is not yet known to be whole: look again soon.
    public var isWaiting: Bool { !settling.isEmpty }

    /// Names a browser or a sync client gives a file it has not finished writing.
    static let partialExtensions: Set<String> = ["crdownload", "download", "part", "partial", "tmp", "icloud"]

    static func isCandidate(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        if name.hasPrefix(".") { return false }
        return !partialExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    /// One look at the folder.
    ///
    /// - Returns: the paths ready to transcribe, oldest arrival first.
    public mutating func step(_ entries: [Entry], now: Date = Date()) -> [String] {
        var ready: [Entry] = []
        var stillSettling: [String: (size: Int, at: Date)] = [:]
        for entry in entries {
            guard Self.isCandidate(entry.path), entry.added > since, !handedOver.contains(entry.path) else { continue }
            if let seen = settling[entry.path], seen.size == entry.size {
                if entry.size > 0, now.timeIntervalSince(seen.at) >= settle {
                    ready.append(entry)
                } else {
                    stillSettling[entry.path] = seen
                }
            } else {
                // New, or its size moved: the wait starts again.
                stillSettling[entry.path] = (entry.size, now)
            }
        }
        // A file that vanished between looks is dropped with the old table.
        settling = stillSettling
        ready.sort { ($0.added, $0.path) < ($1.added, $1.path) }
        for entry in ready { handedOver.insert(entry.path) }
        if let newest = ready.map(\.added).max() { since = max(since, newest) }
        return ready.map(\.path)
    }
}

// MARK: - The watcher

/// Watches one folder and hands new recordings to a callback.
///
/// A kernel event on the folder starts a look, and while a file is still settling a two-second
/// timer looks again. Nothing polls an idle folder. The folder's contents are never logged: file
/// names here are the user's (CLAUDE.md), so the log carries counts.
@MainActor
public final class WatchFolder {

    public static let settleInterval: Duration = .seconds(2)

    private let accepts: @Sendable (URL) -> Bool
    private let onFiles: @MainActor ([URL]) -> Void
    /// Told the newest arrival date handed over, to be stored so the next launch starts after it.
    private let onProgress: @MainActor (Date) -> Void

    private var folder: URL?
    private var scan: WatchFolderScan?
    private var source: DispatchSourceFileSystemObject?
    private var recheck: Task<Void, Never>?

    public init(
        accepts: @escaping @Sendable (URL) -> Bool,
        onProgress: @escaping @MainActor (Date) -> Void = { _ in },
        onFiles: @escaping @MainActor ([URL]) -> Void
    ) {
        self.accepts = accepts
        self.onProgress = onProgress
        self.onFiles = onFiles
    }

    public var isWatching: Bool { source != nil }

    /// Start watching `folder` for files added after `since`. Replaces any earlier watch.
    ///
    /// - Returns: false when the folder cannot be opened.
    @discardableResult
    public func start(folder: URL, since: Date) -> Bool {
        stop()
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else {
            Log.data.error("watch folder: could not open the folder (errno \(errno, privacy: .public))")
            return false
        }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .extend, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.look() }
        }
        source.setCancelHandler { close(descriptor) }
        self.folder = folder
        self.scan = WatchFolderScan(since: since)
        self.source = source
        source.resume()
        Log.data.info("watch folder: watching")
        // Whatever arrived while Edict was not running.
        look()
        return true
    }

    public func stop() {
        recheck?.cancel()
        recheck = nil
        source?.cancel()
        source = nil
        scan = nil
        folder = nil
    }

    static func entries(in folder: URL) -> [WatchFolderScan.Entry] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .addedToDirectoryDateKey, .creationDateKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return [] }
        return urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  let added = values.addedToDirectoryDate ?? values.creationDate else { return nil }
            return WatchFolderScan.Entry(path: url.path, size: values.fileSize ?? 0, added: added)
        }
    }

    private func look() {
        guard let folder, var scan else { return }
        let entries = Self.entries(in: folder).filter { accepts(URL(fileURLWithPath: $0.path)) }
        let before = scan.since
        let ready = scan.step(entries)
        self.scan = scan
        if !ready.isEmpty {
            Log.data.info("watch folder: \(ready.count, privacy: .public) new recordings queued")
            if scan.since > before { onProgress(scan.since) }
            onFiles(ready.map { URL(fileURLWithPath: $0) })
        }
        recheck?.cancel()
        recheck = nil
        if scan.isWaiting {
            recheck = Task { [weak self] in
                try? await Task.sleep(for: Self.settleInterval)
                guard !Task.isCancelled else { return }
                self?.look()
            }
        }
    }
}

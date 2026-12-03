//
//  MeetingMethod.swift
//  File transcription by Whisper, two readers, through an external tool.
//
//  WHY THIS EXISTS
//
//  CONTRACTS amendment 37: Apple's models emit nothing rather than guess, so a far-field meeting
//  with several voices comes back at 16 words a minute, and "this class of recording needs a
//  Whisper-class model, which this app deliberately does not ship". That is still true. Edict ships
//  no model and links no third-party code. What it does here is run a command the user has
//  installed themselves — `transcribe-meeting` — and read the JSON it writes.
//
//  WHAT THE TOOL DOES (its README holds the measurements; none were taken in this repository)
//
//  It cuts the recording at pauses into pieces of 1–3 minutes, has Whisper large-v3 and large-v2
//  each read every piece with no prompt, and compares them: where they disagree the line is
//  flagged, where only large-v2 heard words they fill the gap, and a line only large-v3 heard and
//  had to retry is dropped as invented. SpeakerKit then says who spoke when. On a 2 h 19 min
//  recording that took about 42 minutes, against under 3 for Apple's model at 66x — so this route
//  is slow on purpose and the queue estimates its progress with its own speed.
//
//  WHAT EDICT KEEPS AND WHAT IT DROPS
//
//  Kept: the text, a speaker label per turn when more than one voice was found, word times for
//  subtitle export, and one sentence of caution built from the counts. Dropped: the second reading
//  of each disputed line. `TranscriptSegment` has nowhere to put it, and the honest alternative to
//  inventing a confidence number for it is to say how many lines were disputed and stop.
//
//  Word times are spread across each line by word length inside the tool, so a subtitle cue is good
//  to a second or two, not to the word.
//

import Foundation

// MARK: - The tool's result

/// What `transcribe-meeting` writes as `transcript.json`.
public struct MeetingTranscript: Sendable, Hashable, Decodable {

    /// One word with its approximate times, written by the tool as `[start, end, "word"]`.
    public struct Word: Sendable, Hashable, Decodable {
        public var start: Double
        public var end: Double
        public var text: String

        public init(start: Double, end: Double, text: String) {
            self.start = start
            self.end = end
            self.text = text
        }

        public init(from decoder: Decoder) throws {
            var container = try decoder.unkeyedContainer()
            start = try container.decode(Double.self)
            end = try container.decode(Double.self)
            text = try container.decode(String.self)
        }
    }

    /// One speaker turn, or one line of the base pass when no speakers were found.
    public struct Line: Sendable, Hashable, Decodable {
        public var start: Double
        public var end: Double
        /// "A", "B"… as SpeakerKit labelled them, "?" where nobody was detected talking, and `nil`
        /// when speaker detection did not run at all.
        public var speaker: String?
        public var text: String
        /// The tool's own notes on the line: "retried", "models disagree — …", "large-v2 only".
        public var flags: [String]
        public var words: [Word]
        /// Whisper's code for the language the turn was read in ("en", "id"). `nil` from a tool
        /// that does not say, which read everything in the one language it was given.
        public var language: String?

        public init(
            start: Double,
            end: Double,
            speaker: String?,
            text: String,
            flags: [String] = [],
            words: [Word] = [],
            language: String? = nil
        ) {
            self.start = start
            self.end = end
            self.speaker = speaker
            self.text = text
            self.flags = flags
            self.words = words
            self.language = language
        }
    }

    /// How the two models compared. `nil` when only one model ran.
    public struct TwoReaders: Sendable, Hashable, Decodable {
        public var agree: Int
        public var disagree: Int
        /// Lines only large-v2 heard, added where large-v3 had nothing.
        public var filled: Int

        /// Of the lines long enough to judge, the share the two readers dispute. `nil` from a tool
        /// older than 2026-12-03.
        public var disputedShare: Double?
        /// The tool's own verdict that the recording may not be in the language it was forced
        /// to: the readers dispute most lines over at least half of it, which is what two
        /// translations look like beside each other.
        public var languageInDoubt: Bool?

        public init(agree: Int, disagree: Int, filled: Int, disputedShare: Double? = nil, languageInDoubt: Bool? = nil) {
            self.agree = agree
            self.disagree = disagree
            self.filled = filled
            self.disputedShare = disputedShare
            self.languageInDoubt = languageInDoubt
        }

        enum CodingKeys: String, CodingKey {
            case agree, disagree, filled
            case disputedShare = "disputed_share"
            case languageInDoubt = "language_in_doubt"
        }
    }

    /// Speech SpeakerKit heard against what the transcript has text over. `nil` without speakers.
    public struct Coverage: Sendable, Hashable, Decodable {
        public var speechSeconds: Double
        /// `[start, end]` of each stretch of speech with no text at all.
        public var skipped: [[Double]]

        public init(speechSeconds: Double, skipped: [[Double]]) {
            self.speechSeconds = speechSeconds
            self.skipped = skipped
        }

        enum CodingKeys: String, CodingKey {
            case speechSeconds = "speech_seconds"
            case skipped
        }

        public var skippedSeconds: Double {
            skipped.reduce(0) { $0 + ($1.count == 2 ? max(0, $1[1] - $1[0]) : 0) }
        }
    }

    public var version: Int
    /// "large-v3 + large-v2", or "large-v3-turbo" for the tool's fast mode.
    public var method: String
    /// The language the base pass was forced to: "en", "id".
    public var language: String
    public var twoReaders: TwoReaders?
    /// Lines dropped because only large-v3 heard them and it had to retry to say them.
    public var invented: Int
    public var speakers: [String]
    public var coverage: Coverage?
    public var lines: [Line]

    public init(
        version: Int = 1,
        method: String,
        language: String,
        twoReaders: TwoReaders? = nil,
        invented: Int = 0,
        speakers: [String] = [],
        coverage: Coverage? = nil,
        lines: [Line]
    ) {
        self.version = version
        self.method = method
        self.language = language
        self.twoReaders = twoReaders
        self.invented = invented
        self.speakers = speakers
        self.coverage = coverage
        self.lines = lines
    }

    enum CodingKeys: String, CodingKey {
        case version, method, language, invented, speakers, coverage, lines
        case twoReaders = "two_readers"
    }

    /// The only layout this build reads. A tool that writes a later one is refused rather than
    /// half-understood.
    public static let supportedVersion = 1

    // MARK: Derived

    /// The transcript without speaker labels, one turn per paragraph. This is what gets counted —
    /// a "Speaker A:" in front of every turn is not two words anyone said.
    public var plainText: String {
        lines.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// The transcript as saved: one paragraph per turn, labelled when there is more than one voice.
    ///
    /// A single voice gets no labels. "Speaker A:" in front of every paragraph of a voice memo says
    /// nothing and would be pasted into whatever the user copies the text to.
    public var text: String {
        guard speakers.count > 1 else { return plainText }
        return lines
            .filter { !$0.text.isEmpty }
            .map { "\(Self.label(for: $0.speaker)): \($0.text)" }
            .joined(separator: "\n\n")
    }

    /// "Speaker A", or "Unknown" where the tool found words but nobody detected as talking.
    static func label(for speaker: String?) -> String {
        guard let speaker, speaker != "?" else { return "Unknown" }
        return "Speaker \(speaker)"
    }

    /// One segment per word, the shape `TranscriptExport` expects. No confidence: Whisper's
    /// per-segment log-probability does not predict what matters (the tool's README records a
    /// better-scoring model missing names a worse-scoring one got), so none is passed off as one.
    public var segments: [TranscriptSegment] {
        lines.flatMap { line in
            line.words.map { TranscriptSegment(start: $0.start, end: $0.end, text: $0.text) }
        }
    }

    /// Written into `Transcript.engine`: "whisperkit.large-v3+large-v2".
    public var engineIdentifier: String {
        "whisperkit." + method.replacingOccurrences(of: " ", with: "")
    }

    /// What a reader should know before trusting the text, or `nil` when there is nothing to say.
    ///
    /// Counts, never content. Each clause is something the two-reader comparison or the coverage
    /// check actually found; a transcript where the readers agreed throughout and no speech went
    /// without text says nothing at all.
    public var caution: String? {
        var parts: [String] = []
        if let readers = twoReaders, readers.disagree > 0 {
            let total = readers.agree + readers.disagree
            parts.append(
                "The two Whisper models read \(readers.disagree) of \(total) "
                    + (total == 1 ? "line" : "lines") + " differently; the first model's reading was kept."
            )
        }
        if invented > 0 {
            parts.append(
                "\(invented) " + (invented == 1 ? "line was" : "lines were")
                    + " left out because only one model heard "
                    + (invented == 1 ? "it" : "them") + "."
            )
        }
        if let coverage, !coverage.skipped.isEmpty {
            let count = coverage.skipped.count
            parts.append(
                "\(count) " + (count == 1 ? "stretch" : "stretches") + " of speech, "
                    + "\(Int(coverage.skippedSeconds.rounded())) s in all, "
                    + (count == 1 ? "has" : "have") + " no text."
            )
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

// MARK: - Errors

public enum MeetingToolError: Error, Sendable, Hashable, LocalizedError {
    /// The command exists but could not be launched.
    case couldNotStart(String)
    /// It ran and exited non-zero. The string is the tool's own last message, shown to the user and
    /// never logged in the clear, because it can name a path.
    case failed(String)
    /// It exited zero and the result is missing or unreadable.
    case unreadableResult(String)

    public var errorDescription: String? {
        let turnOff = " Turn the Whisper method off in Settings, under Import, to use Apple's model instead."
        switch self {
        case .couldNotStart(let reason):
            return "The Whisper method could not start: \(reason)." + turnOff
        case .failed(let message):
            return "The Whisper method stopped: \(message)." + turnOff
        case .unreadableResult(let reason):
            return "The Whisper method finished but its result could not be read: \(reason)." + turnOff
        }
    }
}

// MARK: - The tool

/// The installed `transcribe-meeting` command.
public struct MeetingTool: Sendable, Hashable {

    public static let commandName = "transcribe-meeting"
    /// Names a specific executable, for a test or a checkout that is not on the search path.
    public static let overrideVariable = "EDICT_MEETING_TOOL"

    public var executable: URL

    public init(executable: URL) {
        self.executable = executable
    }

    /// Where a command the user installed lives. An app started from Finder gets a `PATH` of
    /// `/usr/bin:/bin:/usr/sbin:/sbin`, so these are named outright rather than read from it.
    static func searchDirectories(home: URL) -> [URL] {
        [
            home.appendingPathComponent(".local/bin", isDirectory: true),
            URL(fileURLWithPath: "/opt/homebrew/bin", isDirectory: true),
            URL(fileURLWithPath: "/usr/local/bin", isDirectory: true),
        ]
    }

    /// The tool, or `nil` when it is not installed — which is every Mac but one until the tool is
    /// published, and is why a missing tool is "use Apple's model", never an error.
    public static func locate(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> MeetingTool? {
        if let override = environment[overrideVariable] {
            // Set and wrong means "none", not "go and look elsewhere": whoever set it meant it.
            return isExecutable(override) ? MeetingTool(executable: URL(fileURLWithPath: override)) : nil
        }
        for directory in searchDirectories(home: home) {
            let candidate = directory.appendingPathComponent(commandName)
            if isExecutable(candidate.path) { return MeetingTool(executable: candidate) }
        }
        return nil
    }

    /// The tool's arguments for the stretches spoken in the recording's other language. None when
    /// there are no stretches, or when the other language is the main one.
    static func stretchArguments(_ stretches: [ClosedRange<TimeInterval>], otherLanguage: String?, mainLanguage: String) -> [String] {
        guard !stretches.isEmpty, let otherLanguage, otherLanguage != mainLanguage else { return [] }
        let ranges = stretches.map { String(format: "%.1f-%.1f", $0.lowerBound, $0.upperBound) }.joined(separator: ",")
        return ["--other-language", otherLanguage, "--other", ranges]
    }

    /// Whisper's code for an Edict locale: "en-US" → "en", "id-ID" → "id".
    public static func languageCode(forLocale identifier: String) -> String {
        let language = Locale(identifier: identifier).language.languageCode?.identifier
        return (language?.isEmpty == false ? language : nil)
            ?? identifier.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init)?.lowercased()
            ?? "en"
    }

    /// A step the user can be shown, from one line of the tool's output. `nil` for every line that
    /// is not a step — which includes the ones that name the file, so those never leave this type.
    static func step(fromLine line: String) -> String? {
        let prefix = "[\(commandName)] "
        guard line.hasPrefix(prefix) else { return nil }
        let message = line.dropFirst(prefix.count)
        if message.hasPrefix("pass 1/3") { return "Cutting the recording into pieces" }
        if message.hasPrefix("reading: ") {
            // "reading: large-v3 (1 of 2)"
            return "Whisper " + message.dropFirst("reading: ".count)
        }
        if message.hasPrefix("pass 2/3") { return "Finding who spoke when" }
        return nil
    }

    /// The tool's own explanation of a failure: the text after its last "error:".
    ///
    /// A crash in the tool's Python never prints that marker, so without it the answer is the
    /// crash's own last line (a Python exception says what broke) and the exit code — never "no
    /// reason", which left a crashed run looking like a mystery. The tool's own progress lines are
    /// skipped: they can name the file.
    static func failureMessage(fromOutput output: String, status: Int32? = nil) -> String {
        let marker = "[\(commandName)] error: "
        if let range = output.range(of: marker, options: .backwards) {
            let message = output[range.upperBound...]
                .split(separator: "\n", omittingEmptySubsequences: true).first
                .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            if !message.isEmpty { return message }
        }
        let code = status.map { " (exit code \($0))" } ?? ""
        let last = output.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .last { !$0.isEmpty && !$0.hasPrefix("[\(commandName)]") }
        guard let last else { return "the tool quit\(code) without saying why" }
        let clipped = last.count > 200 ? String(last.prefix(200)) + "…" : last
        return "the tool crashed\(code) — \(clipped)"
    }

    /// Run the whole method over one file.
    ///
    /// Nothing is downloaded: the tool refuses to fetch a model unless it is passed a flag this
    /// never passes, so a missing model is a failure with the tool's own sentence about it.
    /// Cancelling the task sends the tool SIGTERM, which it answers by stopping its own children.
    /// - Parameters:
    ///   - language: Whisper's code for the language most of the recording is in.
    ///   - stretches: the parts of it spoken in `otherLanguage` instead, in seconds. Each is read
    ///     again forced to that language and takes the place of the main reading there.
    public func run(
        audio: URL,
        language: String,
        stretches: [ClosedRange<TimeInterval>] = [],
        otherLanguage: String? = nil,
        onStep: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> MeetingTranscript {
        // The tool writes the transcript several times over into this folder, in files this app has
        // no use for. It is removed whatever happens, so no copy outlives the history entry.
        Self.sweepAbandonedFolders()
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(Self.folderPrefix)\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let run = ToolRun(folder: folder)
        ToolRun.register(run)
        defer { ToolRun.unregister(run) }
        let (status, output) = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<(Int32, String), Error>) in
                let process = Process()
                process.executableURL = executable
                process.arguments = [audio.path, "--out", folder.path, "--language", language]
                    + Self.stretchArguments(stretches, otherLanguage: otherLanguage, mainLanguage: language)
                process.environment = Self.childEnvironment()
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = pipe
                process.standardInput = FileHandle.nullDevice
                let reader = pipe.fileHandleForReading
                reader.readabilityHandler = { handle in
                    for line in run.append(handle.availableData) {
                        if let step = Self.step(fromLine: line) { onStep(step) }
                    }
                }
                process.terminationHandler = { finished in
                    reader.readabilityHandler = nil
                    if let rest = try? reader.readToEnd() { _ = run.append(rest) }
                    continuation.resume(returning: (finished.terminationStatus, run.output))
                }
                do {
                    try process.run()
                } catch {
                    reader.readabilityHandler = nil
                    continuation.resume(throwing: MeetingToolError.couldNotStart(error.localizedDescription))
                    return
                }
                run.started(process)
            }
        } onCancel: {
            run.cancel()
        }

        try Task.checkCancellation()
        guard status == 0 else {
            throw MeetingToolError.failed(Self.failureMessage(fromOutput: output, status: status))
        }

        let resultURL = folder.appendingPathComponent("transcript.json")
        let transcript: MeetingTranscript
        do {
            transcript = try JSONDecoder().decode(MeetingTranscript.self, from: Data(contentsOf: resultURL))
        } catch {
            throw MeetingToolError.unreadableResult(
                (error as? DecodingError).map { _ in "it is not in the expected layout" }
                    ?? "the tool is older than this build of Edict expects"
            )
        }
        guard transcript.version == MeetingTranscript.supportedVersion else {
            throw MeetingToolError.unreadableResult("it is layout \(transcript.version), which this build does not read")
        }
        return transcript
    }

    static let folderPrefix = "edict-meeting-run-"

    /// Stop every run in flight and delete its folder, synchronously. For `applicationWillTerminate`.
    ///
    /// Cancelling the run's task is not enough at quit: the process exits before the cancellation
    /// is delivered, and an orphaned tool keeps `whisperkit-cli` on the Neural Engine for the rest
    /// of its pass and leaves the transcript in the temporary folder. SIGTERM reaches the tool, and
    /// the tool passes it on to its own children before it exits.
    public static func stopAllRuns() {
        for run in ToolRun.drainAll() {
            run.cancel()
            try? FileManager.default.removeItem(at: run.folder)
        }
    }

    /// Folders left by a run that was force-quit or crashed, which no `defer` and no quit handler
    /// reached. Only those older than a day, so a run in another copy of Edict is never touched.
    static func sweepAbandonedFolders(now: Date = Date()) {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory
        guard let names = try? fm.contentsOfDirectory(atPath: temp.path) else { return }
        for name in names where name.hasPrefix(folderPrefix) {
            let url = temp.appendingPathComponent(name, isDirectory: true)
            let modified = (try? fm.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
            if let modified, now.timeIntervalSince(modified) > 24 * 3600 {
                try? fm.removeItem(at: url)
            }
        }
    }

    /// The parent's environment with the usual install locations put first on `PATH`, because the
    /// tool finds `python3`, `whisperkit-cli` and `ffmpeg` by name.
    static func childEnvironment(
        base: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [String: String] {
        var environment = base
        let wanted = searchDirectories(home: home).map(\.path) + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let existing = (base["PATH"] ?? "").split(separator: ":").map(String.init)
        var seen = Set<String>()
        environment["PATH"] = (wanted + existing).filter { seen.insert($0).inserted }.joined(separator: ":")
        return environment
    }
}

/// The state one run shares between the pipe's reader, the termination handler and a cancel that
/// can arrive from any thread, before or after the process exists.
private final class ToolRun: @unchecked Sendable {
    let folder: URL
    private let lock = NSLock()

    init(folder: URL) {
        self.folder = folder
    }

    // Every run in flight, so quit can reach them without an `await`.
    private static let registryLock = NSLock()
    nonisolated(unsafe) private static var registry: [ObjectIdentifier: ToolRun] = [:]

    static func register(_ run: ToolRun) {
        registryLock.withLock { registry[ObjectIdentifier(run)] = run }
    }

    static func unregister(_ run: ToolRun) {
        _ = registryLock.withLock { registry.removeValue(forKey: ObjectIdentifier(run)) }
    }

    static func drainAll() -> [ToolRun] {
        registryLock.withLock {
            let all = Array(registry.values)
            registry.removeAll()
            return all
        }
    }
    private var process: Process?
    private var cancelled = false
    private var pending = Data()
    private var text = ""

    /// Everything the tool printed. Bounded: only the tail can explain a failure.
    var output: String { lock.withLock { text + String(decoding: pending, as: UTF8.self) } }

    /// Add bytes, and hand back the complete lines they finished.
    func append(_ data: Data) -> [String] {
        guard !data.isEmpty else { return [] }
        return lock.withLock {
            pending.append(data)
            var lines: [String] = []
            while let newline = pending.firstIndex(of: 0x0A) {
                let line = String(decoding: pending[pending.startIndex..<newline], as: UTF8.self)
                pending.removeSubrange(pending.startIndex...newline)
                lines.append(line)
                text += line + "\n"
            }
            if text.count > 8_000 { text = String(text.suffix(4_000)) }
            return lines
        }
    }

    func started(_ process: Process) {
        let alreadyCancelled = lock.withLock {
            self.process = process
            return cancelled
        }
        if alreadyCancelled { process.terminate() }
    }

    func cancel() {
        let running = lock.withLock {
            cancelled = true
            return process
        }
        running?.terminate()
    }
}

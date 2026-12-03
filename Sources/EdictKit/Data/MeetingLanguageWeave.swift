import Foundation

// MARK: - MeetingLanguageWeave

/// Keeps each stretch of a meeting in the language it was spoken in.
///
/// A meeting between people who share two languages moves between them, and a speech model reads
/// only one. So every track is read twice for the whole meeting, once in each of the user's
/// languages, and this type chooses, stretch by stretch, which reading is the transcript.
///
/// The meeting is cut into bins of `bin` seconds. In each, a reading's evidence is the function
/// words it holds in its own language (`MeetingLanguageWatch.evidence`). The language of every
/// bin is then the path through them that collects the most evidence, where changing language
/// costs `switchCost`. The cost is what keeps one odd bin from flipping the transcript: a model
/// reading the wrong language still writes a few real-looking words, and now and then more of
/// them than the right one finds in the same ten seconds.
///
/// The choice lags. A bin is final only once `settleAfter` seconds of later speech have been
/// heard, because whether a language has changed is only clear from what follows. Until then the
/// lines of the newest stretch are shown in the language the path gives them now, and are swapped
/// for the other reading's if the path changes. RECON, "A meeting in two languages", has the
/// measurements the numbers below come from.
public struct MeetingLanguageWeave: Sendable {

    /// The length of one bin, in seconds.
    public static let bin: TimeInterval = 15
    /// What changing language costs, in function words.
    public static let switchCost = 6.0
    /// How much later speech must be heard before a bin's language is final.
    public static let settleAfter: TimeInterval = 45
    /// How much the other side's evidence counts towards a track's language. People answer in the
    /// language they are spoken to in, and a short answer holds no function words of its own.
    public static let otherSide = 0.5
    /// The share of a meeting's words a language must hold to count as one of its languages.
    public static let countedShare = 0.05

    /// What a new line changes in the transcript.
    public struct Change: Sendable, Equatable {
        /// Lines to put into the transcript, in the order they were said.
        public var keep: [MeetingLine] = []
        /// Lines to take out of it: the other reading turned out to be the one for their stretch.
        public var drop: [UUID] = []

        public var isEmpty: Bool { keep.isEmpty && drop.isEmpty }
    }

    /// The language the meeting started in, and the one read beside it.
    public let first: String
    public let second: String
    /// The tracks that have both readings. Any other track's lines pass straight through.
    public let readTwice: Set<MeetingSpeaker>

    private struct Pending {
        var line: MeetingLine
        var second: Bool
        var bin: Int
        var markers: Double
        var shown = false
    }

    /// Per track and bin: the evidence of the first reading and of the second.
    private var tallies: [MeetingSpeaker: [[Double]]] = [:]
    /// Per track and bin: `true` where the second reading is the transcript.
    private var path: [MeetingSpeaker: [Bool]] = [:]
    /// How many bins, from the start, will not change any more.
    private var settledBins = 0
    private var pending: [Pending] = []
    private var newest: TimeInterval = 0
    private var finished = false

    public init(first: String, second: String, readTwice: Set<MeetingSpeaker>) {
        self.first = first
        self.second = second
        self.readTwice = readTwice
    }

    // MARK: Lines in

    /// Take one finished line from either reading and say what it changes.
    /// - Parameter second: the line is the second reading's.
    public mutating func add(_ line: MeetingLine, second: Bool) -> Change {
        var line = line
        line.language = second ? self.second : first
        guard readTwice.contains(line.speaker) else { return second ? Change() : Change(keep: [line]) }

        let bin = max(0, Int(((line.start + line.end) / 2) / Self.bin))
        guard bin >= settledBins, !finished else {
            // A final that arrives after its stretch was settled: nothing left to weigh. A
            // revised final replaces the line it revises.
            let chosen = path[line.speaker].flatMap { bin < $0.count ? $0[bin] : $0.last } ?? false
            return chosen == second ? Change(keep: [line], drop: [line.id]) : Change()
        }
        let markers = Double(MeetingLanguageWatch.evidence(of: [line.text], as: line.language ?? first).markers)
        var change = Change()
        if let index = pending.firstIndex(where: { $0.line.id == line.id && $0.second == second }) {
            // The analyzer revised a final: its evidence and its text are replaced.
            let old = pending.remove(at: index)
            tallies[line.speaker]?[old.bin][second ? 1 : 0] -= old.markers
            if old.shown { change.drop.append(old.line.id) }
        }
        grow(to: bin)
        tallies[line.speaker, default: []][bin][second ? 1 : 0] += markers
        pending.append(Pending(line: line, second: second, bin: bin, markers: markers))
        newest = max(newest, line.end)
        grow(to: Int(newest / Self.bin))
        settle(through: Int((newest - Self.settleAfter) / Self.bin), into: &change)
        return change
    }

    /// The recording is over: every stretch gets its language now.
    public mutating func finish() -> Change {
        var change = Change()
        settle(through: binCount, into: &change)
        finished = true
        return change
    }

    // MARK: What is settled

    /// Whether the newest stretch of `speaker` is being read in the second language: whose live
    /// text to show.
    public func readingSecond(_ speaker: MeetingSpeaker) -> Bool {
        path[speaker]?.last ?? false
    }

    /// How many times the language changed, over all tracks.
    public var changes: Int {
        path.values.reduce(0) { total, bins in total + zip(bins, bins.dropFirst()).filter { $0 != $1 }.count }
    }

    /// Lines that end before this will not change any more. Notes are written only from those.
    public var settledThrough: TimeInterval {
        finished ? .infinity : Double(settledBins) * Self.bin
    }

    // MARK: The path

    private var binCount: Int { tallies.values.map(\.count).max() ?? 0 }

    private mutating func grow(to bin: Int) {
        for speaker in readTwice {
            var own = tallies[speaker] ?? []
            while own.count <= bin { own.append([0, 0]) }
            tallies[speaker] = own
        }
    }

    /// Choose the language of every bin not yet settled, settle those before `limit`, and note
    /// which waiting lines that puts into the transcript or takes out of it.
    private mutating func settle(through limit: Int, into change: inout Change) {
        let count = binCount
        for speaker in readTwice {
            let own = tallies[speaker] ?? []
            let others = readTwice.subtracting([speaker]).compactMap { tallies[$0] }
            let evidence = (settledBins..<count).map { bin -> [Double] in
                (0...1).map { reading in
                    own[bin][reading] + Self.otherSide * others.reduce(0) { $0 + $1[bin][reading] }
                }
            }
            var chosen = Array((path[speaker] ?? []).prefix(settledBins))
            chosen += Self.path(through: evidence, from: chosen.last ?? false)
            path[speaker] = chosen
        }
        settledBins = max(settledBins, min(limit, count))

        var keep: [MeetingLine] = []
        for index in pending.indices {
            let wanted = path[pending[index].line.speaker]?[pending[index].bin] == pending[index].second
            guard wanted != pending[index].shown else { continue }
            pending[index].shown = wanted
            if wanted { keep.append(pending[index].line) } else { change.drop.append(pending[index].line.id) }
        }
        change.keep += keep.sorted { $0.start < $1.start }
        pending.removeAll { $0.bin < settledBins }
    }

    /// The path through `evidence` (one `[first, second]` pair per bin) that collects the most,
    /// paying `switchCost` at every change of language. `true` where the second reading wins.
    /// - Parameter start: the language of the bin before the first one.
    static func path(through evidence: [[Double]], from start: Bool) -> [Bool] {
        guard !evidence.isEmpty else { return [] }
        // best[s]: the most a path ending in language s can have collected so far.
        var best = [start ? -switchCost : 0, start ? 0 : -switchCost]
        var cameFrom: [[Int]] = []
        for bin in evidence {
            var next = [0.0, 0.0], from = [0, 0]
            for state in 0...1 {
                let stay = best[state], change = best[1 - state] - switchCost
                from[state] = stay >= change ? state : 1 - state
                next[state] = max(stay, change) + bin[state]
            }
            cameFrom.append(from)
            best = next
        }
        // A tie stays in the language the stretch began in.
        let home = start ? 1 : 0
        var state = best[home] >= best[1 - home] ? home : 1 - home
        var path = [Bool](repeating: false, count: evidence.count)
        for index in evidence.indices.reversed() {
            path[index] = state == 1
            state = cameFrom[index][state]
        }
        return path
    }

    // MARK: What a transcript holds

    /// The languages `lines` are in, the one with most words first. A language holding less than
    /// `countedShare` of the words is not counted: one misread stretch does not make a meeting
    /// bilingual.
    /// - Parameter fallback: the language of a line that names none (the record's).
    public static func languages(of lines: [MeetingLine], fallback: String) -> [String] {
        var words: [String: Int] = [:]
        for line in lines { words[line.language ?? fallback, default: 0] += line.wordCount }
        let total = words.values.reduce(0, +)
        guard total > 0 else { return [fallback] }
        let counted = words.filter { Double($0.value) >= countedShare * Double(total) }
        return counted.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key)
    }

    /// The language most of `lines` are in.
    public static func language(of lines: [MeetingLine], fallback: String) -> String {
        languages(of: lines, fallback: fallback).first ?? fallback
    }

    /// The language most of what was said between `from` and `to` is in.
    public static func language(of lines: [MeetingLine], from: TimeInterval, to: TimeInterval, fallback: String) -> String {
        language(of: lines.filter { ($0.start + $0.end) / 2 >= from - 0.001 && ($0.start + $0.end) / 2 <= to + 0.001 }, fallback: fallback)
    }

    /// The stretches of a meeting that are not in `language`, for the after-call pass to read in
    /// the other one. Lines closer together than `join` seconds make one stretch, each is padded
    /// by `pad`, and a stretch of fewer than `fewestWords` words is left to the main language: a
    /// clip that short gives Whisper nothing to hold on to.
    public static func stretches(
        of lines: [MeetingLine], notIn language: String, join: TimeInterval = 20, pad: TimeInterval = 2, fewestWords: Int = 8
    ) -> [ClosedRange<TimeInterval>] {
        let key = code(language)
        var found: [(from: TimeInterval, to: TimeInterval, words: Int)] = []
        for line in lines.sorted(by: { $0.start < $1.start }) {
            guard let own = line.language, code(own) != key else { continue }
            if let last = found.last, line.start - last.to <= join {
                found[found.count - 1].to = max(last.to, line.end)
                found[found.count - 1].words += line.wordCount
            } else {
                found.append((line.start, line.end, line.wordCount))
            }
        }
        return found.filter { $0.words >= fewestWords }.map { max(0, $0.from - pad)...($0.to + pad) }
    }

    /// "id" for "id-ID": two identifiers are the same language when these match.
    static func code(_ identifier: String) -> String {
        Locale(identifier: identifier).language.languageCode?.identifier ?? identifier.lowercased()
    }

    /// "English + Indonesian" for a meeting held in both, "Indonesian" for one held in one.
    public static func label(of lines: [MeetingLine], fallback: String) -> String {
        languages(of: lines, fallback: fallback).map(MeetingLanguageWatch.name).joined(separator: " + ")
    }
}

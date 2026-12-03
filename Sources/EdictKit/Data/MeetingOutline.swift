import Foundation

// MARK: - MeetingOutline

/// The mechanical half of a meeting's notes: which cards belong to one topic, how a long transcript
/// is cut into stretches, and which of two near-identical items is kept.
///
/// ## Why the notes are built this way
///
/// The first notes were one rolling recap of 120 words, rewritten after every card, over a list of
/// every card's decisions and to-dos. On a two-hour call (2026-12-02) that gave 99 words that
/// mostly described the last few minutes, 22 "decisions" and 34 "to-dos", many of them the same
/// thing in other words — and nothing that said what the meeting had been about.
///
/// What other note takers do, read on their own pages on 2026-12-02 (RECON, "Meeting notes by
/// topic"): a few sentences of overview first, then the body **by topic**, each with a heading
/// and a handful of points, then decisions and next steps kept apart and short. So a meeting here
/// is cut into topics — runs of consecutive cards — and the model is asked, per topic, only for a
/// title and the points that matter.
///
/// ## What is decided here, in code
///
/// - **Where one topic ends.** By what the talk is about: two stretches that share few of their
///   content words are about different things. While the meeting runs the newest card is compared
///   with the one before it, against what is usual in this meeting
///   (``continues(neighbours:openCards:)``); at the end every boundary is chosen at once
///   (``chapters(texts:count:)``), which can do better because it sees the whole meeting.
/// - **How many topics.** One for about every twelve minutes, at most eight
///   (``topicCount(cards:duration:)``): notes with twenty headings are a second transcript.
/// - **Repeats.** The same decision noted twice in slightly different words is one decision
///   (``same(_:_:)``).
///
/// Pure. Words only ever stay in memory here.
public enum MeetingOutline {

    // MARK: Constants

    /// The most cards the open topic takes before the next card opens a new one whatever it is
    /// about: twelve minutes at the two-minute cadence.
    public static let maxOpenCards = 6
    /// A topic is not closed before it has this many cards: one card is too little to judge a
    /// change of subject by.
    public static let minOpenCards = 2
    /// A card starts a new topic when it is less like the card before it than this share of what
    /// is usual between neighbours in this meeting. See ``continues(neighbours:openCards:)``.
    public static let dip = 0.7
    /// Minutes of meeting per topic in the closing pass.
    public static let minutesPerTopic = 12.0
    /// The most topics a meeting's notes have.
    public static let maxTopics = 8
    /// Minutes per topic in a short meeting, and the most topics that rule alone gives.
    public static let shortMinutesPerTopic = 4.0
    public static let shortMeetingTopics = 3
    /// The words in one stretch when a transcript is cut up for notes after the call.
    public static let stretchWords = 400
    /// A turn longer than this is cut at sentence ends first, so no stretch is one endless turn.
    public static let turnWords = 200
    /// The smallest stretch: a short transcript is cut finer, so that it still gives several cards
    /// for the topics to be cut from. At 400 a nine-minute call was two stretches.
    public static let shortStretchWords = 150
    /// The stretches a transcript is cut into at least, where it is long enough to allow it.
    public static let fewestStretches = 6
    /// The share of the shorter item's telling words the longer must hold for the two to be one.
    public static let sameItem = 0.75

    // MARK: Likeness

    /// Words that say nothing about the subject, in the two languages meetings are held in. Short
    /// words are dropped by length; these are the long ones.
    private static let fillerWords: Set<String> = [
        "that", "this", "these", "those", "there", "their", "they", "them", "then", "than", "with", "from",
        "have", "has", "had", "having", "will", "would", "could", "should", "shall", "been", "being", "were",
        "what", "when", "where", "which", "while", "who", "whom", "whose", "your", "yours", "ours", "about",
        "also", "just", "like", "okay", "yeah", "right", "well", "really", "actually", "basically", "thing",
        "things", "going", "gonna", "want", "need", "know", "think", "mean", "said", "says", "into", "some",
        "more", "very", "much", "many", "because", "here", "does", "doing", "done", "don't", "it's", "that's",
        "we're", "i'll", "we'll", "can't", "yang", "untuk", "dengan", "akan", "sudah", "belum", "juga",
        "tidak", "bisa", "saja", "kalau", "karena", "atau", "pada", "dari", "kita", "kami", "saya", "anda",
        "mereka", "nanti", "jadi", "tapi", "tetapi", "seperti", "adalah", "dalam", "oleh", "harus", "lagi",
        "masih", "sama", "lebih", "banyak", "begitu", "gitu", "kayak", "terus", "udah", "nggak", "enggak",
    ]

    /// The words of `text` that say what it is about, with how often each occurs.
    static func telling(_ text: String) -> [String: Int] {
        var counts: [String: Int] = [:]
        for word in MeetingEcho.words(text) where word.count > 3 && !fillerWords.contains(word) {
            counts[word, default: 0] += 1
        }
        return counts
    }

    /// How alike two stretches of talk are in what they are about, from 0 (no telling word in
    /// common) to 1: the cosine of their word counts. Zero when either has no telling word.
    static func likeness(_ a: [String: Int], _ b: [String: Int]) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        let (small, large) = a.count <= b.count ? (a, b) : (b, a)
        var dot = 0.0
        for (word, count) in small { if let other = large[word] { dot += Double(count * other) } }
        guard dot > 0 else { return 0 }
        func norm(_ counts: [String: Int]) -> Double { counts.values.reduce(0.0) { $0 + Double($1 * $1) }.squareRoot() }
        return dot / (norm(a) * norm(b))
    }

    public static func likeness(_ a: String, _ b: String) -> Double { likeness(telling(a), telling(b)) }

    // MARK: While the meeting runs

    /// How alike each stretch is to the one before it, in order. One fewer than `texts`.
    public static func neighbours(_ texts: [String]) -> [Double] {
        let bags = texts.map(telling)
        return zip(bags, bags.dropFirst()).map { likeness($0, $1) }
    }

    /// Whether the newest card belongs to the topic still open, or starts the next.
    ///
    /// A new topic starts where the talk dips: where the newest card is less like the one before
    /// it than ``dip`` of the median between neighbours so far. Measured against the meeting's own
    /// median, not a fixed figure, because the figure moves with how much is said in a stretch:
    /// on a two-hour call (2026-12-02, 36 cards of about 650 words) neighbours measured 0.00–0.48
    /// with a median of 0.29, while the 90-word stretches of the test briefing sit between 0.00
    /// and 0.5 with a median near 0.1. A fixed 0.12 never fired once on the call.
    ///
    /// - Parameters:
    ///   - neighbours: ``neighbours(_:)`` of every card so far, the newest card's value last.
    ///   - openCards: how many cards the open topic already has.
    public static func continues(neighbours: [Double], openCards: Int) -> Bool {
        if openCards < minOpenCards { return true }
        if openCards >= maxOpenCards { return false }
        guard let newest = neighbours.last, neighbours.count >= 2 else { return true }
        let sorted = neighbours.sorted()
        let middle = sorted.count / 2
        let median = sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
        return newest >= median * dip
    }

    /// Whether the newest of `cards` joins the topic `open`, by what was said in `lines`.
    /// `cards` are the ones with notes, oldest first, the newest last.
    public static func joinsOpenTopic(_ cards: [MeetingCard], lines: [MeetingLine], open: MeetingTopic?) -> Bool {
        guard let open, cards.count >= 2 else { return false }
        let openCards = cards.dropLast().filter { $0.from >= open.from - 0.001 }.count
        guard openCards > 0 else { return false }
        return continues(neighbours: neighbours(cards.map { text(of: $0, in: lines) }), openCards: openCards)
    }

    // MARK: At the end

    /// How many topics the closing pass cuts a meeting into: one for about every twelve minutes,
    /// but a short meeting gets one for every four, up to three. A nine-minute call (2026-12-02)
    /// covered a start date, a product, a postponed project and a price; as one topic of five
    /// points it lost half of them.
    public static func topicCount(cards: Int, duration: TimeInterval) -> Int {
        guard cards > 0 else { return 0 }
        let minutes = duration / 60
        let byLength = Int((minutes / minutesPerTopic).rounded(.up))
        let whenShort = min(shortMeetingTopics, Int((minutes / shortMinutesPerTopic).rounded(.up)))
        return min(cards, min(maxTopics, max(1, byLength, whenShort)))
    }

    /// Cut `texts` — one per card, in order — into `count` runs, each a topic, with the cuts where
    /// neighbouring stretches are least alike.
    ///
    /// No run is shorter than half the even share or longer than twice it, so one odd stretch
    /// cannot leave a topic of one card beside a topic of an hour. Within that, the cuts minimise
    /// the summed likeness across them. Words that turn up in more than half the stretches are left
    /// out first: in a meeting about one customer the customer's name says nothing about where
    /// the subject changed.
    public static func chapters(texts: [String], count: Int) -> [Range<Int>] {
        let n = texts.count
        guard n > 0 else { return [] }
        let k = max(1, min(count, n))
        guard k > 1 else { return [0..<n] }

        var bags = texts.map(telling)
        var spread: [String: Int] = [:]
        for bag in bags { for word in bag.keys { spread[word, default: 0] += 1 } }
        let everywhere = Set(spread.filter { $0.value * 2 > n }.keys)
        if !everywhere.isEmpty {
            bags = bags.map { $0.filter { !everywhere.contains($0.key) } }
        }
        // cost[i]: what cutting between stretch i and i+1 loses.
        let cost = (0..<(n - 1)).map { likeness(bags[$0], bags[$0 + 1]) }

        let even = Double(n) / Double(k)
        let smallest = max(1, Int(even / 2))
        let largest = max(smallest, Int((even * 2).rounded(.up)))

        // best[g][i]: the least cost of cutting the first i stretches into g runs.
        let unreachable = Double.infinity
        var best = [[Double]](repeating: [Double](repeating: unreachable, count: n + 1), count: k + 1)
        var from = [[Int]](repeating: [Int](repeating: -1, count: n + 1), count: k + 1)
        best[0][0] = 0
        for g in 1...k {
            for end in g...n {
                let lowest = max(g - 1, end - largest)
                let highest = end - smallest
                guard lowest <= highest else { continue }
                for start in lowest...highest where best[g - 1][start] < unreachable {
                    let total = best[g - 1][start] + (start > 0 ? cost[start - 1] : 0)
                    if total < best[g][end] {
                        best[g][end] = total
                        from[g][end] = start
                    }
                }
            }
        }
        guard best[k][n] < unreachable else { return evenRuns(n, k) }
        var runs: [Range<Int>] = []
        var end = n
        for g in stride(from: k, to: 0, by: -1) {
            let start = from[g][end]
            runs.insert(start..<end, at: 0)
            end = start
        }
        return runs
    }

    /// `n` items in `k` runs as equal as they can be: what the cuts fall back to.
    static func evenRuns(_ n: Int, _ k: Int) -> [Range<Int>] {
        var runs: [Range<Int>] = []
        var start = 0
        for g in 0..<k {
            let end = (n * (g + 1)) / k
            if end > start { runs.append(start..<end) }
            start = end
        }
        return runs
    }

    // MARK: Cards and lines

    /// The cards a topic was written from: those that start inside its stretch.
    public static func cards(of topic: MeetingTopic, in cards: [MeetingCard]) -> [MeetingCard] {
        cards.filter { !$0.isEmpty && $0.from >= topic.from - 0.001 && $0.to <= topic.to + 0.001 }
            .sorted { $0.from < $1.from }
    }

    /// What was said during a card's stretch, as one text.
    public static func text(of card: MeetingCard, in lines: [MeetingLine]) -> String {
        lines.filter { $0.end > card.from && $0.end <= card.to + 0.001 }
            .sorted { $0.start < $1.start }
            .map(\.text)
            .joined(separator: " ")
    }

    // MARK: Cutting a transcript up after the call

    /// `lines` with every turn longer than ``turnWords`` cut at sentence ends into shorter ones.
    ///
    /// The after-call transcript is one line per speaker turn, and a presenter's turn can run for
    /// minutes. The time is shared out by words, which is as good as a turn's own two times allow.
    public static func split(_ lines: [MeetingLine], maxWords: Int = turnWords) -> [MeetingLine] {
        var out: [MeetingLine] = []
        for line in lines.sorted(by: { $0.start < $1.start }) {
            let total = line.wordCount
            guard total > maxWords else { out.append(line); continue }
            var pieces: [String] = []
            var current: [String] = []
            var count = 0
            for sentence in sentences(in: line.text) {
                let words = sentence.split(whereSeparator: \.isWhitespace).map(String.init)
                // A "sentence" longer than the limit — speech with no full stops — is cut by count.
                for chunk in stride(from: 0, to: words.count, by: maxWords).map({ Array(words[$0..<min($0 + maxWords, words.count)]) }) {
                    if count + chunk.count > maxWords, !current.isEmpty {
                        pieces.append(current.joined(separator: " "))
                        current = []
                        count = 0
                    }
                    current.append(contentsOf: chunk)
                    count += chunk.count
                }
            }
            if !current.isEmpty { pieces.append(current.joined(separator: " ")) }
            let length = max(0, line.end - line.start)
            var done = 0
            for piece in pieces {
                let words = piece.split(whereSeparator: \.isWhitespace).count
                let start = line.start + length * Double(done) / Double(max(1, total))
                done += words
                let end = line.start + length * Double(done) / Double(max(1, total))
                out.append(MeetingLine(speaker: line.speaker, start: start, end: end, text: piece, voice: line.voice))
            }
        }
        return out
    }

    /// Sentences by their closing ".", "!" or "?" followed by a space; "2.5" does not split.
    static func sentences(in text: String) -> [String] {
        var result: [String] = []
        var current = ""
        let characters = Array(text)
        for (index, character) in characters.enumerated() {
            current.append(character)
            if ".!?".contains(character), index + 1 == characters.count || characters[index + 1].isWhitespace {
                let sentence = current.trimmingCharacters(in: .whitespaces)
                if !sentence.isEmpty { result.append(sentence) }
                current = ""
            }
        }
        let rest = current.trimmingCharacters(in: .whitespaces)
        if !rest.isEmpty { result.append(rest) }
        return result
    }

    /// The words in a stretch for a transcript of `words` words: `stretchWords`, less for a
    /// transcript that would otherwise be fewer than `fewestStretches` stretches, never under
    /// `shortStretchWords`.
    public static func stretchWords(forTranscriptOf words: Int) -> Int {
        min(stretchWords, max(shortStretchWords, words / fewestStretches))
    }

    /// An after-call transcript as the lines its notes are written from: long turns cut at
    /// sentence ends, to half a stretch at most.
    public static func noteLines(_ lines: [MeetingLine]) -> [MeetingLine] {
        let size = stretchWords(forTranscriptOf: lines.reduce(0) { $0 + $1.wordCount })
        return split(lines, maxWords: min(turnWords, size / 2))
    }

    /// An after-call transcript in the stretches that are each noted on a card.
    ///
    /// A last stretch under a third of the size is joined to the one before it. Left alone, the
    /// closing "Okay, I will check that, thank you" of a real call (2026-12-03) became a card and
    /// then a topic of its own, and with so little to go on the model wrote about the word
    /// "Language" in its own prompt.
    public static func noteStretches(_ lines: [MeetingLine]) -> [[MeetingLine]] {
        let size = stretchWords(forTranscriptOf: lines.reduce(0) { $0 + $1.wordCount })
        var out = stretches(noteLines(lines), maxWords: size)
        if out.count > 1, let tail = out.last, tail.reduce(0, { $0 + $1.wordCount }) < size / 3 {
            out.removeLast()
            out[out.count - 1] += tail
        }
        return out
    }

    /// `lines` in consecutive stretches of at most `maxWords` words, each to be noted on its own.
    public static func stretches(_ lines: [MeetingLine], maxWords: Int = stretchWords) -> [[MeetingLine]] {
        var out: [[MeetingLine]] = []
        var current: [MeetingLine] = []
        var words = 0
        for line in lines.sorted(by: { $0.start < $1.start }) where line.wordCount > 0 {
            if !current.isEmpty, words + line.wordCount > maxWords {
                out.append(current)
                current = []
                words = 0
            }
            current.append(line)
            words += line.wordCount
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    // MARK: Repeats

    /// Whether two noted items say the same thing: equal once normalised, or the shorter one's
    /// telling words are nearly all in the longer.
    ///
    /// Looser than `MeetingNotesCheck.isDuplicate`, which guards one card against the cards before
    /// it. Here whole lists from a long meeting are merged, and the repeats differ by more than a
    /// word: "Clarify the success metrics in an unofficial form" and "Clarify the success metrics
    /// informally" are one item. Counting only telling words is what keeps "Send the quote to
    /// Northwind" and "Send the contract to Northwind" apart — two of their three are shared, not
    /// three of four.
    public static func same(_ a: String, _ b: String) -> Bool {
        if MeetingEcho.words(a) == MeetingEcho.words(b) { return true }
        let first = Array(telling(a).keys)
        let second = Array(telling(b).keys)
        let (fewer, more) = first.count <= second.count ? (first, second) : (second, first)
        guard fewer.count >= 3 else { return false }
        let shared = fewer.filter { word in more.contains { sameWord($0, word) } }.count
        return Double(shared) / Double(fewer.count) >= sameItem
    }

    /// Whether two words are one word in two forms: "rate" and "rates", "complete" and
    /// "completed", "kontrak" and "kontraknya". The shorter opens the longer, or — from five
    /// letters — sits inside it, which is how Indonesian wears its prefixes ("kirim", "dikirim").
    public static func sameWord(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let (short, long) = a.count <= b.count ? (a, b) : (b, a)
        guard short.count >= 4 else { return false }
        return long.hasPrefix(short) || (short.count >= 5 && long.contains(short))
    }

    /// `items` with repeats gone, the first wording kept, oldest first.
    public static func merged(_ items: [String]) -> [String] {
        var out: [String] = []
        for item in items where !out.contains(where: { same($0, item) }) { out.append(item) }
        return out
    }

    /// Tasks with repeats gone. A later mention that names the owner where the first did not gives
    /// the kept task its owner: the second mention is the one that answered "who". The same for
    /// who took it on, who asked, and the date.
    public static func merged(_ actions: [MeetingAction]) -> [MeetingAction] {
        var out: [MeetingAction] = []
        for action in actions {
            if let at = out.firstIndex(where: { same($0.text, action.text) }) {
                if out[at].owner == nil, let owner = action.owner { out[at].owner = owner }
                if out[at].by == nil, let by = action.by { out[at].by = by }
                if out[at].askedBy == nil, let askedBy = action.askedBy { out[at].askedBy = askedBy }
                if out[at].due == nil, let due = action.due { out[at].due = due }
            } else {
                out.append(action)
            }
        }
        return out
    }

    /// Every decision on the cards, oldest first, repeats merged.
    public static func decisions(_ cards: [MeetingCard]) -> [String] {
        merged(cards.sorted { $0.from < $1.from }.flatMap(\.decisions))
    }

    /// Every task on the cards, oldest first, repeats merged.
    public static func followUps(_ cards: [MeetingCard]) -> [MeetingAction] {
        merged(cards.sorted { $0.from < $1.from }.flatMap(\.actions))
    }

    /// Every open question on the cards, oldest first, repeats merged, without any that is one of
    /// the action items: once somebody has taken on finding the answer it is listed there. `nil`
    /// when no card was ever asked for questions.
    public static func openQuestions(_ cards: [MeetingCard]) -> [String]? {
        let asked = cards.sorted { $0.from < $1.from }.compactMap(\.questions)
        guard !asked.isEmpty else { return nil }
        let tasks = followUps(cards)
        return merged(asked.flatMap { $0 }).filter { question in !tasks.contains { same($0.text, question) } }
    }

    /// A topic made without the model, for when it cannot be asked: no title, and the cards' own
    /// items, repeats merged, up to `limit`.
    public static func plainTopic(from cards: [MeetingCard], id: UUID = UUID(), limit: Int = 5) -> MeetingTopic? {
        let own = cards.filter { !$0.isEmpty }.sorted { $0.from < $1.from }
        guard let first = own.first else { return nil }
        let points = merged(own.flatMap(\.points) + own.flatMap(\.decisions))
        return MeetingTopic(
            id: id, title: "", from: first.from, to: own.map(\.to).max() ?? first.to,
            points: Array(points.prefix(limit))
        )
    }
}

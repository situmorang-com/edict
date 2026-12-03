import Foundation
import NaturalLanguage

// MARK: - The deterministic checks

/// What the notes must not do, checked in code after the model has answered. The instructions ask
/// for all of it; this is the part that cannot be talked out of it.
///
/// Pure functions over strings, so every rule is a unit test without the model.
public enum MeetingNotesCheck {

    public enum Firing: String, Sendable, Hashable, CaseIterable, Codable {
        /// An item held a figure that appears nowhere in the stretch.
        case unsupportedNumber
        /// An item repeated one already on the board, or another on the same card.
        case duplicate
        /// An item was empty, or a placeholder such as "None" or "Tidak ada".
        case placeholder
        /// An action's owner was removed because that name was never said.
        case ownerDropped
        /// The answer came back in another language.
        case languageDrift
        /// The overview held a figure that is nowhere in the notes it was written from.
        case summaryNumber
        /// The summary ran past its word limit: asked again shorter, or, on the second attempt, cut at
        /// sentence boundaries.
        case summaryTrimmed
        /// The model judged the stretch to be only small talk, so the card was left empty.
        case smallTalk
        /// A topic's title was a sentence, a placeholder or held a figure nobody said, and was left
        /// off; the topic stands under its times.
        case titleDropped
        /// The model's topic could not be used, so the topic was made from its cards' own items.
        case plainTopic
        /// A "task" nobody in the stretch took on or was asked to do: kept as a point instead.
        case notCommitted
        /// A "decision" nobody in the stretch agreed to: kept as a point instead.
        case notAgreed
    }

    // MARK: Card

    struct VettedCard: Sendable, Hashable {
        var points: [String]
        var decisions: [String]
        var actions: [MeetingAction]
        /// `nil` when no questions were asked for.
        var questions: [String]?
        var firings: [Firing: Int]
    }

    /// The most open questions a card keeps.
    static let cardQuestions = 3

    /// The most points a card keeps: the model's three, and room for "decisions" and "tasks" that
    /// turned out to be neither.
    static let cardPoints = 6

    /// Drop what the stretch does not support. Decisions and actions are vetted before points, so a
    /// point that only restates a decision on the same card is the one that goes.
    ///
    /// With `said` — the stretch, a line at a time — a decision has to have been agreed and a task
    /// taken on (``isAgreed(_:in:)``, ``isCommitted(_:in:source:)``). One that was not is still
    /// something that was said, so it is kept as a point, after the model's own.
    ///
    /// With `discussedLabel` — "Discussed", in the meeting's language — one of those that was
    /// written as a command is kept as "Discussed: start on 1 February".
    ///
    /// With `parties` — who said each line of `said`, where the recording can tell — an action
    /// item also learns who took it on or who asked for it. When it is due comes from the words
    /// that took it on (``MeetingDue``).
    static func vet(
        points: [String],
        decisions: [String],
        actions: [MeetingAction],
        source: String,
        earlier: [String],
        said: [String]? = nil,
        discussedLabel: String? = nil,
        parties: [MeetingAction.Party?]? = nil,
        questions: [String]? = nil
    ) -> VettedCard {
        var firings: [Firing: Int] = [:]
        let supported = supportedNumbers(in: source)
        var seen = earlier
        var points = points
        var decisions = decisions
        var actions = actions
        // The stretch a sentence at a time, each with who said it when that is known.
        var sentences: [String]?
        var sentenceParties: [MeetingAction.Party?] = []
        if let said {
            var all: [String] = []
            for (index, line) in said.enumerated() {
                let own = MeetingOutline.sentences(in: line)
                all += own
                let party = parties.flatMap { $0.count == said.count ? $0[index] : nil }
                sentenceParties += Array(repeating: party, count: own.count)
            }
            sentences = all
        }
        if let sentences {
            let loose = decisions.filter { !isAgreed($0, in: sentences) }
            decisions.removeAll { loose.contains($0) }
            let untaken = actions.filter { !isCommitted($0.text, in: sentences, source: source) }
            actions.removeAll { untaken.contains($0) }
            if !loose.isEmpty { firings[.notAgreed] = loose.count }
            if !untaken.isEmpty { firings[.notCommitted] = untaken.count }
            // Kept, but not as it was worded. "Start on 1 February", standing among the points,
            // reads as something settled or something to do, and it is neither: it was talked
            // about. So a point that was written as a command says so.
            points += (loose + untaken.map(\.text)).map { item in
                guard let discussedLabel else { return item }
                return labelled(item, discussed: discussedLabel, toDo: nil, actions: [])
            }
        }

        func keep(_ raw: String) -> String? {
            let item = tidyItem(raw)
            if isPlaceholder(item) { firings[.placeholder, default: 0] += 1; return nil }
            // Repeats before figures: measured, the model re-emits "already noted" items, whose
            // figures are naturally absent from the new stretch, and they should count as repeats.
            if isDuplicate(item, of: seen) { firings[.duplicate, default: 0] += 1; return nil }
            if unsupportedNumber(in: item, supported: supported) != nil { firings[.unsupportedNumber, default: 0] += 1; return nil }
            seen.append(item)
            return item
        }

        let keptDecisions = decisions.compactMap(keep).prefix(3)
        var keptActions: [MeetingAction] = []
        for action in actions {
            guard let text = keep(action.text) else { continue }
            // "Check that", "send it": a task that does not say what. Measured on a real call
            // (2026-12-03), where "check that" was one of two follow-ups. Nothing to keep, even
            // as a point.
            if isVagueTask(text) { firings[.placeholder, default: 0] += 1; continue }
            var owner = verifiedOwner(action.owner, in: source)
            // A name said somewhere in the stretch is not the owner of every task in it: it has to
            // be in the sentence that took the task on. Measured 2026-12-02: "I will nominate the
            // two customers" was given to Budi, who was named two sentences on. And the other way:
            // a task said of somebody by name is theirs, whether or not the model filled the name
            // in — on a two-hour briefing it filled in none of 18.
            let taken = sentences.flatMap { Self.taken(action.text, in: $0, source: source) }
            if let taken {
                if let name = owner {
                    let first = name.split(separator: " ").first.map(String.init) ?? name
                    if !CleanUpCheck.containsWholePhrase(normalized(taken.sentence), normalized(first)) { owner = nil }
                }
                if owner == nil, taken.kind == .named { owner = assignee(in: taken.sentence, source: source) }
            }
            if action.owner.map({ !$0.trimmingCharacters(in: .whitespaces).isEmpty }) == true, owner == nil {
                firings[.ownerDropped, default: 0] += 1
            }
            var kept = MeetingAction(text: text, owner: owner)
            if let taken {
                // Whoever said "I'll send it" took it on; whoever said "can you send it" asked for
                // it. Who was asked is not written down: with more than two people on a call the
                // words do not say. A time named in the same breath is when it is due.
                let party = taken.cue < sentenceParties.count ? sentenceParties[taken.cue] : nil
                switch taken.kind {
                case .own: kept.by = party
                case .asked: kept.askedBy = party
                case .named, .flagged, .dated: break
                }
                kept.due = MeetingDue.said(in: taken.sentence)
            }
            keptActions.append(kept)
        }
        // Open questions before the points, so a point that only restates one is what goes. They
        // come from ``openQuestions(in:source:)``, not the model; here they only lose the ones
        // that repeat a decision, a task or an earlier question.
        let keptQuestions = questions.map { Array($0.compactMap(keep).prefix(cardQuestions)) }
        let keptPoints = points.compactMap(keep).prefix(said == nil ? 3 : cardPoints)
        return VettedCard(
            points: Array(keptPoints), decisions: Array(keptDecisions), actions: Array(keptActions.prefix(4)),
            questions: keptQuestions, firings: firings
        )
    }

    /// Every item on a card as text, in board order.
    static func items(of card: MeetingCard) -> [String] {
        card.points + card.decisions + card.actions.map(\.text) + (card.questions ?? [])
    }

    /// Trimmed, with a leading bullet or numeral removed.
    static func tidyItem(_ raw: String) -> String {
        var item = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while let first = item.first, "-•*–—".contains(first) {
            item = String(item.dropFirst()).trimmingCharacters(in: .whitespaces)
        }
        if let match = item.firstMatch(of: /^\d{1,2}[.)]\s+/) {
            item = String(item[match.range.upperBound...])
        }
        return TextRefiner.stripLeadingEnumerator(item)
    }

    /// A task of three words or fewer whose object is only a pronoun: "check that", "kirim itu".
    static func isVagueTask(_ item: String) -> Bool {
        let words = normalized(item).split(separator: " ").map(String.init)
        guard words.count <= 3, let last = words.last else { return false }
        return ["that", "it", "this", "them", "those", "these", "itu", "ini", "tersebut"].contains(last)
    }

    static func isPlaceholder(_ item: String) -> Bool {
        let n = normalized(item)
        if n.isEmpty { return true }
        let exact: Set<String> = ["none", "nothing", "n a", "na", "nil", "null", "tidak ada", "belum ada", "nihil", "kosong"]
        if exact.contains(n) { return true }
        let words = n.split(separator: " ")
        // "No decisions were made", "Tidak ada keputusan": short sentences that say a list is empty.
        if words.count <= 5, n.hasPrefix("no ") || n.hasPrefix("tidak ada ") || n.hasPrefix("belum ada ") {
            return true
        }
        return false
    }

    /// Lowercased, diacritics folded, everything but letters and digits turned into single spaces.
    static func normalized(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en"))
        let mapped = folded.map { $0.isLetter || $0.isNumber ? $0 : " " }
        return String(mapped).split(separator: " ").joined(separator: " ")
    }

    /// Equal after normalising, or sharing at least 80% of their words when both have three or
    /// more — "Budget is Rp 15 juta" and "The budget is Rp 15 juta." are the same pointer.
    static func isDuplicate(_ item: String, of seen: [String]) -> Bool {
        let n = normalized(item)
        let tokens = Set(n.split(separator: " "))
        for other in seen {
            let m = normalized(other)
            if m == n { return true }
            let otherTokens = Set(m.split(separator: " "))
            guard tokens.count >= 3, otherTokens.count >= 3 else { continue }
            let shared = Double(tokens.intersection(otherTokens).count)
            let union = Double(tokens.union(otherTokens).count)
            if shared / union >= 0.8 { return true }
        }
        return false
    }

    // MARK: Said, or only noted

    /// How a task was taken on where it was said. `nil` — not at all — is the common case in a
    /// meeting where somebody explains how things work.
    ///
    /// Why this is checked in code. Measured 2026-12-02 on a synthetic briefing in which a programme
    /// manager explains rules ("no work before approval", "claim within forty-five days") and three
    /// things are actually taken on: the model listed eight "tasks", six of them rules, and twelve
    /// "decisions", all of them rules — with the guide saying, in so many words, that a rule is not
    /// a task. Asked afterwards to pick the real tasks out of such a list, it kept one of three and
    /// two rules. What does tell them apart is how they were said: a rule is stated, a task is
    /// taken on.
    ///
    /// Two strengths, because "we will" is not "I will". A presenter says "we will review each
    /// nomination within three days" about how a programme runs; nobody is taking anything on.
    /// So what one person says they will do, asks of the person they are talking to, or says of
    /// somebody by name, counts by itself; "we will", "they will", "I need to" and "please" count
    /// only with a time to have it done by. Counted on a two-hour briefing (2026-12-02, cards over
    /// the after-call transcript): with every cue counting alike 39 "tasks" passed; with the two
    /// strengths, 18 — 13 on "I'll" or "let me" and 5 on a name.
    enum Commitment: String, Sendable, Hashable, CaseIterable {
        /// "I'll send it", "let me check", "saya akan cek".
        case own
        /// "Can you send me the deck?"
        case asked
        /// "Budi will check", "nanti Budi yang kirim".
        case named
        /// "That's an action item", "I'll follow up with them".
        case flagged
        /// "We'll send the quote by Friday", "please confirm this week".
        case dated
    }

    private static let ownCue = pattern(
        #"\bi\s*('ll|’ll| will| shall)\b|\b(i'm|i’m|i am) (going to|gonna)\b|\blet me\b"#
            // "Maybe I can just contact you again for that": an offer to do a thing afterwards.
            + #"|\bi (can|could)( just)? (contact|call|email|message|send|check|confirm|update|ask)\b"#
            + #"|\b(saya|aku|gue|gua)\b(\s+\p{L}+){0,2}\s+(akan|mau|bakal)\b|\b(nanti|biar|akan) (saya|aku|gue|gua)\b"#,
        ignoringCase: true
    )

    /// What follows "I'll" or "let me" when a speaker is only saying what they are about to say or
    /// show: "I'll walk you through", "let me share my screen", "let me know".
    private static let presenting: Set<String> = [
        "explain", "show", "walk", "share", "go", "talk", "start", "begin", "move", "skip", "come", "touch", "cover",
        "repeat", "say", "mention", "present", "recap", "summarise", "summarize", "tell", "stop", "pause",
        "continue", "jump", "open", "pull", "read", "answer", "know", "see", "think", "switch", "scroll", "zoom",
        "click", "type", "highlight", "jelaskan", "tunjukkan", "mulai", "lanjut", "bahas", "coba", "lihat", "ulang",
        "buka",
    ]

    private static let askedCue = pattern(
        #"\b(can|could|would) you\b|\b(bisa|boleh) (tolong|minta|bantu)\b|\bminta tolong\b"#
            // Asking to be told something afterwards. Measured 2026-12-02 on a client call: "please
            // just let me know how much the dedicated service is" was the meeting's one real
            // follow-up, and with no day named it had been demoted to a point.
            + #"|\blet (me|us) know\b|\b(kabari|kasih tahu|beri tahu|infokan)\b"#,
        ignoringCase: true
    )
    /// "Let me know if you have any questions" closes a meeting; it asks for nothing.
    private static let courtesy = pattern(
        #"\blet (me|us) know if (you have|you’ve|you've|there(’s|'s| is| are)|any|anything|needed|necessary)\b"#,
        ignoringCase: true
    )
    /// "Can you hear me", "can you see my screen": asked, but not for anything after the meeting.
    private static let askedAside: Set<String> = ["hear", "see", "all", "guys", "imagine", "believe", "tell", "repeat", "say", "dengar", "lihat"]

    private static let flaggedCue = pattern(
        #"\baction (item|point)s?\b|\bfollow up (with|on)\b|\b(i|we)('ll|’ll| will| can| need to| have to) follow up\b|\btake (it|that|this) offline\b"#
            + #"|\b(get|getting|come|coming) back to (you|me|us)\b|\bcontact (you|me|us) again\b"#,
        ignoringCase: true
    )

    private static let weakCue = pattern(
        #"\b(we|they|he|she|you)\s*('ll|’ll| will| shall)\b|\b(we're|we’re|we are|they're|he's|she's) (going to|gonna)\b"#
            + #"|\b(i|we|you) (need|have) to\b|\bplease\b|\bsend (us|me|them)\b"#
            + #"|\b(kami|kita)\b(\s+\p{L}+){0,2}\s+(akan|mau|bakal|harus|perlu)\b|\btolong\b|\bmohon\b|\bnanti\b"#,
        ignoringCase: true
    )

    /// A time to have a thing done by.
    private static let timeCue = pattern(
        #"\b(by|before|until|on) (monday|tuesday|wednesday|thursday|friday|saturday|sunday)\b"#
            + #"|\b(by|before) ((the )?end of|next|this|tomorrow|tonight|today)\b"#
            + #"|\btomorrow\b|\btonight\b|\b(this|next) week\b|\bafter (this|the|today's|today’s) (call|meeting|session)\b"#
            + #"|\bbesok\b|\blusa\b|\bminggu (ini|depan)\b|\bpaling lambat\b|\b(setelah|habis) (rapat|meeting)\b"#
            + #"|\bsebelum (hari )?(senin|selasa|rabu|kamis|jumat|sabtu|minggu)\b|\bhari (senin|selasa|rabu|kamis|jumat|sabtu|minggu)\b"#,
        ignoringCase: true
    )

    /// A named person being given something to do: "Budi will check", "Budi akan kirim". The name is
    /// then checked to be one (``saidAsName(_:in:)``), since "Payment will follow" has the same shape.
    private static let assignment = pattern(
        #"\b(\p{Lu}\p{L}+(?: \p{Lu}\p{L}+)?) (?:will|shall|is going to|to|akan|yang|bakal)\b"#,
        ignoringCase: false
    )

    /// The person a sentence gives something to do, if it names one. A company or a place is not
    /// a person: "Northwind will pay within sixty days" is how a programme runs.
    static func assignee(in sentence: String, source: String) -> String? {
        let notPeople = Set(names(in: source, tagged: [.organizationName, .placeName]).map(normalized))
        for match in matches(assignment, in: sentence) {
            guard let range = Range(match.range(at: 1), in: sentence) else { continue }
            let full = String(sentence[range])
            // "And Budi will": the first capital may only be the sentence opening.
            let candidates = [full] + (full.contains(" ") ? [String(full.split(separator: " ").last ?? "")] : [])
            for name in candidates where !notNames.contains(normalized(name)) && !notPeople.contains(normalized(name)) {
                if saidAsName(name, in: source) { return name }
            }
        }
        return nil
    }

    /// People agreeing among themselves: "agreed", "let's go with", "that works", "sepakat". Not
    /// "the customer has to agree" or "a decision is needed", which are how a rule talks.
    private static let agreement = pattern(
        #"\bagreed\b|\b(i|we|i'd|we'd) agree\b|\bwe(’ve|'ve| have)? decided\b|\b(i|we)('ll|’ll| will) go with\b|\bgo ahead (with|and)\b"#
            + #"|\blet(’|')s (agree|go with|do (that|it|this)|keep|stick with|use|set|make it|say|plan (on|for)|settle|confirm|lock|proceed)\b"#
            + #"|\bthat works\b|\bworks for (me|us)\b|\bsounds good\b|\bfine by\b"#
            + #"|\bsepakat\b|\bsetuju\b|\bdiputuskan\b|\bkita putuskan\b|\bdisepakati\b|\bjadi kita\b|\boke kita\b"#,
        ignoringCase: true
    )

    /// The words after a match, lowercased, for the asides that undo it.
    private static func words(after match: NSTextCheckingResult, in text: String, count: Int) -> [String] {
        guard let range = Range(match.range, in: text) else { return [] }
        return Array(MeetingEcho.words(String(text[range.upperBound...])).prefix(count))
    }

    /// How `sentence` takes a task on, if it does. `source` is the whole stretch, to tell a name.
    static func commitment(in sentence: String, source: String) -> Commitment? {
        for match in matches(ownCue, in: sentence) {
            if let first = words(after: match, in: sentence, count: 1).first, presenting.contains(first) { continue }
            return .own
        }
        let polite = !matches(courtesy, in: sentence).isEmpty
        for match in matches(askedCue, in: sentence) {
            if let first = words(after: match, in: sentence, count: 1).first, askedAside.contains(first) { continue }
            if polite, let range = Range(match.range, in: sentence), sentence[range].lowercased().hasPrefix("let") { continue }
            return .asked
        }
        if assignee(in: sentence, source: source) != nil { return .named }
        if !matches(flaggedCue, in: sentence).isEmpty { return .flagged }
        if !matches(weakCue, in: sentence).isEmpty, !matches(timeCue, in: sentence).isEmpty { return .dated }
        return nil
    }

    /// `NSRegularExpression` rather than `Regex`: it can be a shared constant, which `Regex` — not
    /// `Sendable` — cannot. The patterns are literals, so a failure to compile is a typo here.
    private static func pattern(_ pattern: String, ignoringCase: Bool) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: ignoringCase ? [.caseInsensitive] : [])
    }

    private static func matches(_ regex: NSRegularExpression, in text: String) -> [NSTextCheckingResult] {
        regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
    }

    /// The share of an item's telling words a sentence must hold to be where the item came from.
    /// A third: the model notes "Obtain the Indonesia rate card from the specified person by
    /// Friday" from "I will ask Budi Santoso to send you the Indonesia rate card by Friday".
    static let sourceShare = 1.0 / 3.0
    /// A reply this short, straight after the sentence an item came from, is read with it: "The
    /// deck still needs the pricing slide." — "I'll add it tonight."
    static let replyWords = 12

    /// The sentences an item was most likely noted from, the likeliest first, each with the one
    /// after it.
    ///
    /// The one after, because a thing and what is done about it are often two sentences by two
    /// people. Not the one before: measured on the tests here, that lent a rule the "I will" of
    /// whatever happened to be said just ahead of it.
    static func sentences(behind item: String, in sentences: [String]) -> [(index: Int, sentence: String, next: String?)] {
        let wanted = Array(MeetingOutline.telling(item).keys)
        guard !wanted.isEmpty else { return [] }
        var out: [(share: Double, index: Int, sentence: String, next: String?)] = []
        for (index, sentence) in sentences.enumerated() {
            let words = Array(MeetingOutline.telling(sentence).keys)
            let shared = wanted.filter { word in words.contains { MeetingOutline.sameWord($0, word) } }.count
            let share = Double(shared) / Double(wanted.count)
            guard share >= sourceShare - 0.0001 else { continue }
            out.append((share, index, sentence, index + 1 < sentences.count ? sentences[index + 1] : nil))
        }
        // The likeliest first; the sort is stable, so equals stay in the order they were said.
        return out.sorted { $0.share > $1.share }.map { ($0.index, $0.sentence, $0.next) }
    }

    /// A task taken on: how, and the sentence that did it.
    struct Taken: Sendable, Hashable {
        var kind: Commitment
        var sentence: String
        /// Which of the stretch's sentences did the taking on: the one the task came from, or the
        /// short answer to it. Whoever said that one is who took the task on, or who asked for it.
        var cue: Int
    }

    /// How a noted task was taken on where it was said: in the likeliest sentence it came from
    /// that takes anything on, or in a short answer to one. `nil` when it was only stated.
    ///
    /// - Parameter source: the whole stretch, to tell a name from a noun that opens a sentence.
    static func taken(_ item: String, in sentences: [String], source: String) -> Taken? {
        for (index, sentence, next) in Self.sentences(behind: item, in: sentences) {
            if let kind = commitment(in: sentence, source: source) { return Taken(kind: kind, sentence: sentence, cue: index) }
            if let next, next.split(whereSeparator: \.isWhitespace).count <= replyWords,
               let kind = commitment(in: next, source: source) {
                return Taken(kind: kind, sentence: sentence + " " + next, cue: index + 1)
            }
        }
        return nil
    }

    static func isCommitted(_ item: String, in sentences: [String], source: String) -> Bool {
        taken(item, in: sentences, source: source) != nil
    }

    /// Whether a noted decision was agreed where it was said: in the sentence it came from, or in
    /// the answer to it.
    static func isAgreed(_ item: String, in sentences: [String]) -> Bool {
        Self.sentences(behind: item, in: sentences).contains { pair in
            !matches(agreement, in: pair.sentence).isEmpty || pair.next.map { !matches(agreement, in: $0).isEmpty } == true
        }
    }

    // MARK: Left open

    /// Somebody in the room saying they do not know: "I'm not sure", "we don't know yet", "we
    /// haven't decided", "kami belum tahu". First person only: "if you are not sure, ask him" and
    /// "they don't know whether it is finished" are advice and report, and were every one of the
    /// nine a looser pattern found in a two-hour briefing.
    private static let unsureCue = pattern(
        #"\b(i'm|i’m|i am|we're|we’re|we are) (still )?not (yet |so |too |really |quite )?(sure|certain)( yet)?\b"#
            + #"|\b(i|we) (still |really )?(don't|don’t|do not) (yet |really )?know( yet)?\b"#
            + #"|\b(i|we) (still )?(haven't|haven’t|have not) (yet )?(decided|agreed|settled|confirmed|figured out|worked out)( yet)?\b"#
            + #"|\b(saya|aku|kami|kita) (juga )?(masih )?(belum|kurang|tidak|nggak|enggak|gak|ga) (tahu|tau|yakin|pasti)\b"#,
        ignoringCase: true
    )

    /// A thing said to be unsettled: "the start date is still to be decided", "that's not
    /// confirmed yet", "harganya belum diputuskan". Not "it depends on …", which is how a rule is
    /// explained, and not a bare "is open", which is also a shop.
    private static let pendingCue = pattern(
        #"\b(is|are|it's|it’s|that's|that’s) (still |also )?(not (yet )?(decided|settled|confirmed|agreed|clear|final|finalized|finalised)|undecided|unclear|to be (decided|confirmed|determined|agreed))\b"#
            + #"|\b(still|remains?) (open|unclear|pending|undecided|to be (decided|confirmed|determined|agreed))\b"#
            + #"|\btb[dc]\b|\bopen question\b"#
            + #"|\bbelum (jelas|pasti|diputuskan|dipastikan|ada keputusan|final)\b|\bmasih (menunggu|terbuka)\b"#,
        ignoringCase: true
    )

    /// What follows "I'm not sure" when it is about something: "… whether training is included",
    /// "… how much it costs". Straight after, with no comma: "I don't know, maybe we could …" is a
    /// way of starting a sentence.
    private static let unsureOf = pattern(
        #"^ (yet |exactly |really )?(whether|if|what|which|who|when|where|how|why|about|apakah|siapa|kapan|berapa|bagaimana|gimana|kenapa|soal|tentang)\b"#,
        ignoringCase: true
    )

    /// "I don't know if you guys have seen this" asks the room nothing.
    private static let unsureOfTheRoom = pattern(
        #"^ (yet |exactly |really )?(if|whether|apakah) (you|anyone|anybody|everyone|everybody|kalian|anda)\b"#,
        ignoringCase: true
    )

    /// "If we're not sure, we escalate": a rule, with nothing open in it.
    private static let conditional = pattern(#"\b(if|when|whenever|unless|in case|kalau|jika|bila|apabila|misalnya)\b[^,;]*$"#, ignoringCase: true)

    /// "I'm not sure you can hear me", "I don't know if you can see this": unsettled, but not
    /// about the meeting's business.
    private static let openAside = pattern(
        #"\b(hear|see) (me|us|you|this|that|it|my|the screen)\b|\b(my|the) (screen|mic|microphone|camera|audio|video|connection)\b"#
            + #"|\b(dengar|kedengaran|kelihatan|layar|suara saya)\b"#,
        ignoringCase: true
    )

    /// The fewest and the most words an open question runs to. Shorter says nothing by itself
    /// ("Not sure yet."); longer is a speech, not a question.
    static let openQuestionWords = 5...32
    /// How far into a sentence "I'm not sure" may start and still be the reply to the question
    /// before it: "Honestly, I don't know."
    static let replyOpening = 3

    /// What a stretch itself says it left unsettled, in the words that were used.
    ///
    /// The model is not asked. It was (2026-12-03): given a fifth list for "questions nobody
    /// answered" it filled it on nearly every stretch, could not tell an answered question from
    /// an open one — 33 came back from a two-hour briefing, a microphone check among them — and
    /// moved the four lists beside it. Whether a question was answered is a judgement; whether
    /// somebody *said* a thing was not settled is something to look for. So this keeps only:
    ///
    /// - a sentence that says so and says what ("We haven't decided whether training is
    ///   included", "The start date is still to be decided"), or
    /// - the question such a sentence replies to ("Is training included?" — "I'm not sure yet").
    ///
    /// And not when the same breath takes on finding out ("I'm not sure, let me check"): that is
    /// an action item, and the standard lists a thing once.
    ///
    /// It misses every question that was simply never answered. That is the side to err on: a
    /// wrong "open" sends somebody chasing an answer the meeting already gave.
    static func openQuestions(in said: [String], source: String) -> [String] {
        let sentences = said.flatMap(MeetingOutline.sentences(in:))
        var out: [String] = []
        for (index, sentence) in sentences.enumerated() {
            guard matches(openAside, in: sentence).isEmpty else { continue }
            let unsure = matches(unsureCue, in: sentence).first { !isConditional($0, in: sentence) }
            let pending = matches(pendingCue, in: sentence).first { !isConditional($0, in: sentence) }
            guard let cue = unsure ?? pending, let range = Range(cue.range, in: sentence) else { continue }

            var text: String?
            let before = sentence[..<range.lowerBound].split(whereSeparator: \.isWhitespace).count
            if index > 0, before <= replyOpening, sentences[index - 1].hasSuffix("?"), matches(openAside, in: sentences[index - 1]).isEmpty,
               openQuestionWords.contains(wordCount(sentences[index - 1])) {
                // The question says what is open better than the "I'm not sure" that answers it.
                text = sentences[index - 1]
            } else if unsure == nil {
                text = sentence
            } else {
                let rest = String(sentence[range.upperBound...])
                if !matches(unsureOf, in: rest).isEmpty, matches(unsureOfTheRoom, in: rest).isEmpty { text = sentence }
            }
            guard let text, openQuestionWords.contains(wordCount(text)) else { continue }

            if commitment(in: sentence, source: source) != nil { continue }
            if index + 1 < sentences.count, wordCount(sentences[index + 1]) <= replyWords, commitment(in: sentences[index + 1], source: source) != nil {
                continue
            }
            if !out.contains(where: { MeetingOutline.same($0, text) }) { out.append(text) }
        }
        return out
    }

    private static func isConditional(_ cue: NSTextCheckingResult, in sentence: String) -> Bool {
        guard let range = Range(cue.range, in: sentence) else { return false }
        return !matches(conditional, in: String(sentence[..<range.lowerBound])).isEmpty
    }

    private static func wordCount(_ text: String) -> Int { text.split(whereSeparator: \.isWhitespace).count }

    // MARK: Topic

    struct VettedTopic: Sendable, Hashable {
        var title: String
        var points: [String]
        var firings: [Firing: Int]
    }

    /// The most words a topic's title may run to. Asked for two to six; past this it is a sentence.
    static let titleWords = 9

    /// Hold a topic to the notes it was written from (`basis`): no point that is empty, said twice
    /// or carrying a figure the notes do not, at most `limit` of them, and a title only if it is
    /// one.
    static func vetTopic(title: String, points: [String], basis: String, limit: Int) -> VettedTopic {
        var firings: [Firing: Int] = [:]
        let supported = supportedNumbers(in: basis)
        var kept: [String] = []
        for raw in points {
            let item = tidyItem(raw)
            if isPlaceholder(item) { firings[.placeholder, default: 0] += 1; continue }
            // The looser test too: within one topic the model says a thing twice in other words.
            if isDuplicate(item, of: kept) || kept.contains(where: { MeetingOutline.same($0, item) }) {
                firings[.duplicate, default: 0] += 1
                continue
            }
            if unsupportedNumber(in: item, supported: supported) != nil { firings[.unsupportedNumber, default: 0] += 1; continue }
            kept.append(item)
        }
        var name = tidyTitle(title)
        if !name.isEmpty, isPlaceholder(name) || unsupportedNumber(in: name, supported: supported) != nil
            || name.split(separator: " ").count > titleWords {
            name = ""
        }
        if name.isEmpty, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { firings[.titleDropped, default: 0] += 1 }
        return VettedTopic(title: name, points: Array(kept.prefix(limit)), firings: firings)
    }

    /// A title as a heading: its first line, without a bullet, wrapping quotes or emphasis marks,
    /// or a closing full stop or colon.
    static func tidyTitle(_ raw: String) -> String {
        let line = raw.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let marks = CharacterSet(charactersIn: "\"“”'*#_").union(.whitespaces)
        return tidyItem(line)
            .replacingOccurrences(of: "**", with: "")
            .trimmingCharacters(in: marks)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".:;,").union(.whitespaces))
    }

    // MARK: Numbers

    /// The first figure in `item` that `supported` does not hold, or `nil`.
    ///
    /// Digits are checked, and so are spelled-out figures ("twelve", "dua puluh"), except a lone
    /// "one" or "satu", which is a word far more often than a figure ("salah satu", "no one").
    static func unsupportedNumber(in item: String, supported: Set<String>) -> String? {
        for token in CleanUpCheck.numbers(in: item) where canonicalForms(of: token).isDisjoint(with: supported) {
            return token
        }
        for run in spokenNumberRuns(in: item) where !(run.words == 1 && run.value == 1) {
            if !supported.contains(String(run.value)) { return String(run.value) }
        }
        return nil
    }

    /// Every figure `source` supports, in canonical form: the digits as written, the digits with
    /// thousands separators removed, a digit scaled by a following "juta", "million", "ribu" and so
    /// on, and spelled-out figures with and without their scale — "lima belas juta" supports both
    /// "15" (for "15 juta") and "15000000" (for "Rp 15.000.000").
    static func supportedNumbers(in source: String) -> Set<String> {
        var supported: Set<String> = []
        for token in CleanUpCheck.numbers(in: source) { supported.formUnion(canonicalForms(of: token)) }

        // "15 juta", "Rp15jt", "2.5 million": a digit run followed by a scale word.
        let words = scaleTokens(source)
        for (index, word) in words.enumerated() where index + 1 < words.count {
            guard let scale = scales[words[index + 1]], let value = Double(word.replacingOccurrences(of: ",", with: ".")) else { continue }
            let scaled = value * Double(scale)
            if scaled == scaled.rounded(), scaled < 1e15 { supported.insert(String(Int(scaled))) }
        }
        for run in spokenNumberRuns(in: source) {
            supported.insert(String(run.value))
            for part in run.parts { supported.insert(String(part)) }
        }
        return supported
    }

    /// The forms one written figure can take: as written, without leading zeros, and — when it is
    /// grouped in threes by "." — as a plain integer ("15.000.000" → "15000000").
    static func canonicalForms(of token: String) -> Set<String> {
        var forms: Set<String> = [token]
        if token.wholeMatch(of: /\d{1,3}(\.\d{3})+/) != nil {
            forms.insert(token.replacingOccurrences(of: ".", with: ""))
        }
        for form in forms where form.allSatisfy(\.isNumber) {
            let stripped = form.drop { $0 == "0" }
            forms.insert(stripped.isEmpty ? "0" : String(stripped))
        }
        return forms
    }

    private static let scales: [String: Int] = [
        "ribu": 1_000, "rb": 1_000, "thousand": 1_000, "k": 1_000,
        "juta": 1_000_000, "jt": 1_000_000, "million": 1_000_000, "m": 1_000_000, "mn": 1_000_000,
        "miliar": 1_000_000_000, "milyar": 1_000_000_000, "billion": 1_000_000_000, "bn": 1_000_000_000,
    ]

    /// Lowercased tokens with digit runs split from letters, so "Rp15jt" reads as "rp 15 jt".
    private static func scaleTokens(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var currentIsDigit = false
        for character in text.lowercased() {
            let isDigit = character.isASCII && (character.isNumber || ((character == "." || character == ",") && currentIsDigit))
            let isLetter = character.isLetter
            if !(isDigit || isLetter) {
                if !current.isEmpty { tokens.append(current); current = "" }
                continue
            }
            if !current.isEmpty, isDigit != currentIsDigit {
                tokens.append(current)
                current = ""
            }
            current.append(character)
            currentIsDigit = isDigit
        }
        if !current.isEmpty { tokens.append(current) }
        // Thousands separators inside a digit run: "15.000" → "15000" only when grouped in threes.
        return tokens.map { token in
            guard let first = token.first, first.isNumber else { return token }
            let trimmed = token.trimmingCharacters(in: CharacterSet(charactersIn: ".,"))
            if trimmed.wholeMatch(of: /\d{1,3}([.,]\d{3})+/) != nil {
                return trimmed.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: "")
            }
            return trimmed
        }
    }

    struct SpokenRun: Hashable {
        var value: Int
        /// The value before each scale word: "lima belas juta" has the part 15.
        var parts: [Int]
        var words: Int
    }

    private static let units: [String: Int] = [
        "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8,
        "nine": 9, "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15,
        "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19, "twenty": 20, "thirty": 30,
        "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90,
        "nol": 0, "satu": 1, "dua": 2, "tiga": 3, "empat": 4, "lima": 5, "enam": 6, "tujuh": 7,
        "delapan": 8, "sembilan": 9, "sepuluh": 10, "sebelas": 11, "seratus": 100,
    ]
    private static let wordScales: [String: Int] = [
        "thousand": 1_000, "ribu": 1_000, "million": 1_000_000, "juta": 1_000_000,
        "billion": 1_000_000_000, "miliar": 1_000_000_000, "milyar": 1_000_000_000,
    ]

    /// Runs of spelled-out figures in English or Indonesian, with their values.
    ///
    /// Deliberately small: units, teens ("fifteen", "lima belas"), tens ("twenty", "dua puluh"),
    /// hundreds and the scale words. It exists to *allow* a figure the speaker said in words and the
    /// model wrote in digits, so a run it cannot read only makes the check stricter, never looser.
    static func spokenNumberRuns(in text: String) -> [SpokenRun] {
        // A comma or full stop ends a figure: "lima belas juta, tiga tahun" is fifteen million, then
        // three — not 15,000,003. `normalized` would erase the comma, so the clause
        // boundaries are marked first.
        let clauses = text.split(whereSeparator: { ",.;:!?()\n".contains($0) })
        let tokens = clauses.flatMap { normalized(String($0)).split(separator: " ").map(String.init) + [""] }
        var runs: [SpokenRun] = []
        var total = 0
        var small = 0
        var lastUnit = 0
        var lastWasScale = false
        var parts: [Int] = []
        var words = 0

        func flush() {
            // The figure after the last scale is a part too: speech without punctuation runs
            // "lima belas juta tiga tahun" together, and "3 tahun" must still be supported.
            if total > 0, small > 0 { parts.append(small) }
            if words > 0 { runs.append(SpokenRun(value: total + small, parts: parts, words: words)) }
            total = 0; small = 0; lastUnit = 0; lastWasScale = false; parts = []; words = 0
        }

        for token in tokens {
            var isScale = false
            if let unit = units[token] {
                small += unit
                lastUnit = unit
            } else if words > 0, token == "belas", lastUnit < 10 {
                // "lima belas": the unit just said, plus ten.
                small += 10
                lastUnit = 0
            } else if words > 0, token == "puluh", lastUnit < 10 {
                // "dua puluh": the unit just said, times ten — not the whole run, so "seratus lima
                // puluh" is 150 and not 1050.
                small += lastUnit * 9 + (lastUnit == 0 ? 10 : 0)
                lastUnit = 0
            } else if words > 0, token == "ratus" || token == "hundred" {
                small = (small == 0 ? 1 : small) * 100
                lastUnit = 0
                isScale = true
            } else if token == "seribu" || token == "sejuta" {
                let scale = token == "seribu" ? 1_000 : 1_000_000
                parts.append(1)
                total += scale
                lastUnit = 0
                isScale = true
            } else if let scale = wordScales[token], words > 0 {
                let part = small == 0 ? 1 : small
                parts.append(part)
                total += part * scale
                small = 0
                lastUnit = 0
                isScale = true
            } else if token == "and", lastWasScale {
                // "one hundred and five" is one figure; "two and three" is two.
                continue
            } else {
                flush()
                continue
            }
            lastWasScale = isScale
            words += 1
        }
        flush()
        return runs
    }

    // MARK: Owners

    /// Words that are never a person's name, whatever the model puts in the owner field.
    private static let notNames: Set<String> = [
        "you", "them", "i", "me", "we", "us", "they", "he", "she", "someone", "everyone", "team", "all",
        "unknown", "none", "nil", "null", "n a", "tbd", "saya", "aku", "kami", "kita", "mereka", "dia",
        "anda", "kamu", "semua", "tim", "seseorang", "tidak ada", "speaker", "pembicara",
    ]

    /// The owner, only if that name was said in `source`, and said as a name. A full name that was
    /// not said falls back to its first word when that was ("Budi Santoso" → "Budi" when only "Budi"
    /// was said). Never guessed: a name that is not in the transcript is removed, not corrected.
    static func verifiedOwner(_ owner: String?, in source: String) -> String? {
        guard let owner = owner?.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)),
              !owner.isEmpty, !notNames.contains(normalized(owner))
        else { return nil }
        if saidAsName(owner, in: source) { return owner }
        let first = owner.split(separator: " ").first.map(String.init) ?? owner
        if first.count >= 3, first != owner, !notNames.contains(normalized(first)), saidAsName(first, in: source) {
            return first
        }
        return nil
    }

    /// `name` occurs in `source` as a whole word and reads as a name there: capitalised somewhere
    /// other than the start of a sentence, or tagged a personal name by `NLTagger`.
    ///
    /// Present-in-the-source alone was not enough. Measured 2026-11-30 on the small-talk fixture, the
    /// model gave "grab a coffee" the owner "Sure" — from "Sure, I'll grab a coffee" — which is in the
    /// source, and capitalised, but only because it opens the sentence. The tagger is the second
    /// route because a name that only ever opens a sentence ("Budi offered to run…") is still a
    /// name; it tags English sentences well and missed "Budi" in "Budi akan cek jadwal", so an
    /// Indonesian owner who is only ever sentence-initial loses the name. That is the safe side.
    static func saidAsName(_ name: String, in source: String) -> Bool {
        let needle = normalized(name)
        guard !needle.isEmpty, CleanUpCheck.containsWholePhrase(normalized(source), needle) else { return false }
        var searchStart = source.startIndex
        while let range = source.range(of: name, options: [.caseInsensitive, .diacriticInsensitive], range: searchStart..<source.endIndex) {
            let beforeOK = range.lowerBound == source.startIndex
                || !isWordCharacter(source[source.index(before: range.lowerBound)])
            let afterOK = range.upperBound == source.endIndex || !isWordCharacter(source[range.upperBound])
            if beforeOK, afterOK, source[range.lowerBound].isUppercase, !opensSentence(source, at: range.lowerBound) {
                return true
            }
            searchStart = source.index(after: range.lowerBound)
        }
        return personalNames(in: source).contains { tagged in
            CleanUpCheck.containsWholePhrase(normalized(tagged), needle)
        }
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }

    /// Nothing but spaces between `index` and the start of the text, a line break, or the end of a
    /// sentence or a label ("You: …").
    private static func opensSentence(_ text: String, at index: String.Index) -> Bool {
        var cursor = index
        while cursor > text.startIndex {
            cursor = text.index(before: cursor)
            let character = text[cursor]
            if character == " " || character == "\t" { continue }
            return character.isNewline || ".!?:;\"\u{201C}(".contains(character)
        }
        return true
    }

    private static func personalNames(in text: String) -> [String] { names(in: text, tagged: [.personalName]) }

    private static func names(in text: String, tagged wanted: Set<NLTag>) -> [String] {
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        var names: [String] = []
        tagger.enumerateTags(
            in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType,
            options: [.omitWhitespace, .omitPunctuation, .joinNames]
        ) { tag, range in
            if let tag, wanted.contains(tag) { names.append(String(text[range])) }
            return true
        }
        return names
    }

    // MARK: Key points

    struct HighlightsVerdict {
        var result: Result<[String], MeetingNotesFailure>
        var firings: [Firing: Int]
    }

    /// Hold the overview's key points to the notes they were written from (`basis`): the same
    /// language, no figure the notes do not hold, nothing said twice, none longer than
    /// `wordLimit`, at most `limit`. A point that fails is dropped; the answer fails only when it
    /// is in another language or nothing is left.
    static func vetHighlights(_ raw: [String], basis: String, limit: Int, wordLimit: Int) -> HighlightsVerdict {
        var firings: [Firing: Int] = [:]
        // A model that answers with one paragraph has still answered: its sentences are the points.
        let items = raw.count == 1 ? MeetingOutline.sentences(in: tidySummary(raw[0])) : raw
        let cleaned = items.map(tidyItem).filter { !$0.isEmpty }
        guard !cleaned.isEmpty else {
            return HighlightsVerdict(result: .failure(.failed("The key points came back empty. The previous ones were kept.")), firings: firings)
        }
        if TextRefiner.languageDrifted(from: basis, to: cleaned.joined(separator: " ")) {
            firings[.languageDrift] = 1
            return HighlightsVerdict(result: .failure(.languageDrifted), firings: firings)
        }
        let supported = supportedNumbers(in: basis)
        var kept: [String] = []
        for item in cleaned {
            if isPlaceholder(item) { firings[.placeholder, default: 0] += 1; continue }
            if isDuplicate(item, of: kept) || kept.contains(where: { MeetingOutline.same($0, item) }) {
                firings[.duplicate, default: 0] += 1
                continue
            }
            if unsupportedNumber(in: item, supported: supported) != nil { firings[.summaryNumber, default: 0] += 1; continue }
            if CleanUpCheck.words(in: item).count > wordLimit {
                firings[.summaryTrimmed, default: 0] += 1
                kept.append(trimmed(item, toWords: wordLimit))
                continue
            }
            kept.append(item)
        }
        guard !kept.isEmpty else {
            return HighlightsVerdict(result: .failure(.inventedNumber), firings: firings)
        }
        return HighlightsVerdict(result: .success(Array(kept.prefix(limit))), firings: firings)
    }

    // MARK: A statement, or a command

    /// Verbs a note opens with when it is written as an order: "Confirm the monthly cost", "Kirim
    /// penawaran revisi". Many are nouns too ("Support tickets fell by a third"), which is why an
    /// English bullet is also put to the tagger.
    private static let commandOpeners: Set<String> = [
        "add", "arrange", "ask", "book", "build", "call", "check", "clarify", "clear", "collect", "complete", "confirm",
        "consider", "contact", "coordinate", "create", "decide", "define", "deliver", "determine", "discuss", "draft",
        "email", "ensure", "evaluate", "explore", "finalise", "finalize", "find", "finish", "fix", "follow", "gather",
        "get", "give", "identify", "implement", "inform", "install", "investigate", "keep", "make", "migrate", "move",
        "notify", "obtain", "organise", "organize", "pay", "plan", "prepare", "provide", "purchase", "remind", "remove",
        "request", "resolve", "review", "revise", "run", "schedule", "send", "set", "share", "sign", "start", "submit",
        "test", "track", "update", "upload", "use", "validate", "verify", "wait", "write",
        "agree", "attend", "bring", "include", "invite", "nominate", "propose", "register", "renew", "reply", "respond",
        "retrieve", "return",
    ]
    private static let commandOpenersIndonesian: Set<String> = [
        "atur", "bahas", "buat", "cek", "diskusikan", "gunakan", "hubungi", "jadwalkan", "kirim", "kirimkan",
        "konfirmasi", "konfirmasikan", "lengkapi", "mulai", "pastikan", "periksa", "selesaikan", "siapkan", "tanyakan",
        "tentukan", "tinjau", "tunggu",
    ]

    /// Whether a note is written as a command — a task — rather than as a statement of what was
    /// said or settled. A summary bullet says what happened; "Confirm the monthly cost" tells the
    /// reader to do something, and belongs under the action items if it belongs anywhere.
    ///
    /// Measured 2026-12-03 on a real client call: all five summary bullets opened this way.
    static func isInstruction(_ item: String) -> Bool {
        let text = tidyItem(item)
        guard let first = normalized(text).split(separator: " ").first.map(String.init) else { return false }
        if commandOpenersIndonesian.contains(first) { return true }
        guard opensLikeCommand(text) else { return false }
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = text
        tagger.setLanguage(.english, range: text.startIndex..<text.endIndex)
        var classes: [NLTag] = []
        tagger.enumerateTags(
            in: text.startIndex..<text.endIndex, unit: .word, scheme: .lexicalClass, options: [.omitWhitespace, .omitPunctuation]
        ) { tag, _ in
            if let tag { classes.append(tag) }
            return true
        }
        // Its opener read as a verb — or no verb read anywhere, as in "Clear internal systems
        // before migration", whose "clear" the tagger takes for an adjective.
        return classes.first == .verb || !classes.contains(.verb)
    }

    /// `item` as something a reader cannot mistake for a decision or an order: a command that is
    /// one of the action items becomes "To do: …", any other command "Discussed: …", and a
    /// statement is left as it is. "Discuss the timeline" becomes "Discussed: the timeline".
    ///
    /// Done in code because the model could not be got to do it. Measured 2026-12-03 on a real
    /// call whose five summary bullets were all commands: asked again to state them, it wrote
    /// "Who asked to start…" when told to begin with who, "The team must clear…" when told to give
    /// each a subject — a duty nobody stated — and the same commands when told to say what was said.
    static func labelled(_ item: String, discussed: String, toDo: String?, actions: [MeetingAction]) -> String {
        let text = tidyItem(item)
        // Being one of the action items is evidence too, so less will do: the bullet opens with a
        // verb of command — "Clear the internal systems and check the cost" has a "clear" the
        // tagger reads as an adjective — or with the very word the action item opens with, and
        // says nothing with "is" or "will".
        let words = normalized(text).split(separator: " ").map(String.init)
        if let toDo, let first = words.first, words.allSatisfy({ !stating.contains($0) }),
           actions.contains(where: { action in
               MeetingOutline.same(action.text, text)
                   && (opensLikeCommand(text) || normalized(action.text).split(separator: " ").first.map(String.init) == first)
           }) {
            return "\(toDo): " + text.prefix(1).lowercased() + text.dropFirst()
        }
        guard isInstruction(text) else { return item }
        var rest = text
        if let first = text.split(separator: " ").first, ["discuss", "bahas", "diskusikan"].contains(first.lowercased()) {
            rest = text.dropFirst(first.count).trimmingCharacters(in: .whitespaces)
        }
        guard !rest.isEmpty else { return item }
        return "\(discussed): " + rest.prefix(1).lowercased() + rest.dropFirst()
    }

    /// The looser half of ``isInstruction(_:)``: opens with a verb of command and has no "is" or
    /// "will" in it. Enough by itself only beside other evidence — "Review meetings move to
    /// Friday" passes it.
    static func opensLikeCommand(_ item: String) -> Bool {
        let words = normalized(tidyItem(item)).split(separator: " ").map(String.init)
        guard let first = words.first else { return false }
        if commandOpenersIndonesian.contains(first) { return true }
        // "Start date is 1 February": a sentence with "is" in it is saying something.
        return commandOpeners.contains(first) && words.allSatisfy { !stating.contains($0) }
    }

    /// Words that make a sentence a statement whatever it opens with.
    private static let stating: Set<String> = [
        "is", "are", "was", "were", "be", "been", "has", "have", "had", "will", "would", "can", "could", "should",
        "must", "may", "might", "does", "did",
    ]

    // MARK: Summary text

    /// One paragraph of prose: a leading "Here is the recap:" line, markdown bullets and emphasis,
    /// and wrapping quotes removed.
    static func tidySummary(_ raw: String) -> String {
        var lines = raw.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if lines.count > 1, let first = lines.first, first.hasSuffix(":") { lines.removeFirst() }
        var text = lines
            .map { line in
                var line = line
                while let first = line.first, "-•*#".contains(first) {
                    line = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
                }
                return line
            }
            .joined(separator: " ")
            .replacingOccurrences(of: "**", with: "")
        let quotes = CharacterSet(charactersIn: "\"“”'")
        text = text.trimmingCharacters(in: quotes.union(.whitespaces))
        return text
    }

    /// Whole sentences within `limit` words: the first, then the newest that fit, in their order.
    ///
    /// Not simply the first sentences. The model appends the new card's sentences at the end of the
    /// recap, so cutting the end would freeze the recap at whatever the first half hour said and
    /// drop exactly the part the room has not heard yet. The opening sentence stays because it is
    /// usually the one that says what the meeting is about; the oldest middle goes first. A first
    /// sentence that alone runs past the limit is cut at the limit and marked with an ellipsis.
    static func trimmed(_ text: String, toWords limit: Int) -> String {
        guard CleanUpCheck.words(in: text).count > limit else { return text }
        let all = sentences(in: text)
        func count(_ sentence: String) -> Int { sentence.split(whereSeparator: \.isWhitespace).count }
        guard let opening = all.first, count(opening) <= limit else {
            return text.split(whereSeparator: \.isWhitespace).prefix(limit).joined(separator: " ") + "\u{2026}"
        }
        var budget = limit - count(opening)
        var newest: [String] = []
        for sentence in all.dropFirst().reversed() {
            let words = count(sentence)
            if words > budget { break }
            newest.insert(sentence, at: 0)
            budget -= words
        }
        return ([opening] + newest).joined(separator: " ")
    }

    /// Sentences by their closing ".", "!" or "?" followed by a space. A decimal point ("2.5") is not
    /// followed by a space, so it does not split.
    static func sentences(in text: String) -> [String] {
        var result: [String] = []
        var current = ""
        let characters = Array(text)
        for (index, character) in characters.enumerated() {
            current.append(character)
            let atEnd = index + 1 == characters.count
            if ".!?".contains(character), atEnd || characters[index + 1].isWhitespace {
                let sentence = current.trimmingCharacters(in: .whitespaces)
                if !sentence.isEmpty { result.append(sentence) }
                current = ""
            }
        }
        let rest = current.trimmingCharacters(in: .whitespaces)
        if !rest.isEmpty { result.append(rest) }
        return result
    }
}

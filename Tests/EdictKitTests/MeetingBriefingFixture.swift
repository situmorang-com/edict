import Foundation
@testable import EdictKit

/// A synthetic forty-eight-minute briefing: a programme manager at Northwind walks a partner,
/// Contoso, through a funding programme. Placeholder names only.
///
/// Built to be the hard case for notes. Four subjects follow one another, two stretches each, the
/// stretches six minutes apart. Nearly everything said is a *rule* of the programme — "no work
/// before approval", "claim within forty-five days" — which a note taker must not list as
/// something to do. Only three things are real tasks for after the meeting, and they are in the
/// last subject: the rate card (Budi), the two nominations (the user) and the question about
/// training (Budi).
enum MeetingBriefingFixture {

    /// The four subjects, in order. Each has two stretches.
    static let subjects = ["what the programme funds", "nomination and consent", "evidence and invoicing", "rates and next steps"]

    /// Eight stretches, six minutes apart; stretches 0–1 are the first subject, 2–3 the second, and
    /// so on.
    static let stretches: [[MeetingLine]] = spec.enumerated().map { index, stretch in
        stretch.enumerated().map { offset, entry in
            let start = TimeInterval(index * 360 + offset * 14 + 5)
            return MeetingLine(speaker: entry.0, start: start, end: start + 12, text: entry.1)
        }
    }

    static var lines: [MeetingLine] { stretches.flatMap { $0 } }
    static let duration: TimeInterval = 8 * 360

    /// What a card "said", for the rules that decide where a topic ends.
    static var texts: [String] { stretches.map { $0.map(\.text).joined(separator: " ") } }

    private static let spec: [[(MeetingSpeaker, String)]] = [
        // 0 — what the programme funds
        [
            (.others, "Thanks for joining. Today I want to walk Contoso through the Northwind partner funding programme for this fiscal year."),
            (.others, "The programme funds three kinds of engagement: an assessment, a pilot, and a full migration."),
            (.me, "Is the funding the same for all three kinds of engagement?"),
            (.others, "No. An assessment is funded up to five thousand dollars, a pilot up to twenty thousand, and a migration up to sixty thousand."),
            (.others, "The funding is not free money for the customer. It pays the partner, so the customer finds it easier to say yes to the full project."),
        ],
        // 1
        [
            (.me, "Can one customer get funding for an assessment and then a pilot?"),
            (.others, "Yes, the engagements can follow each other, but a customer cannot have two funded engagements running at the same time."),
            (.others, "And the funding only covers professional services. Licences and hardware are never funded by the programme."),
            (.me, "So the assessment funding pays for our consultants' time and nothing else."),
            (.others, "Exactly. The programme funds the three engagement types, and only the services inside them."),
        ],
        // 2 — nomination and consent
        [
            (.others, "Next, how a customer gets into the programme. Every customer has to be nominated through the partner portal."),
            (.others, "The nomination form asks for the business case, the expected start date and the customer's contact."),
            (.me, "Who approves a nomination once it is in the portal?"),
            (.others, "My team reviews each nomination within three working days and either approves it or sends it back."),
            (.others, "After approval the customer has to give consent in the portal, and consent must arrive within thirty days of the nomination."),
        ],
        // 3
        [
            (.me, "What happens if the customer's consent comes after the thirty days?"),
            (.others, "Then the nomination lapses and you have to nominate the customer again from the start."),
            (.others, "The most important rule: no work may begin before the nomination is approved and the consent is recorded."),
            (.me, "Understood, nothing starts before approval and consent."),
            (.others, "Right. Work that started before consent cannot be claimed, whatever the nomination says."),
        ],
        // 4 — evidence and invoicing
        [
            (.others, "Now the evidence. To be paid you must upload proof of execution after delivery."),
            (.others, "Proof of execution means the signed completion form, the meeting minutes and screenshots of the delivered environment."),
            (.me, "Do the screenshots have to show the customer's tenant name?"),
            (.others, "Yes, the screenshots must show the tenant name, otherwise the auditors reject the evidence."),
            (.others, "The customer also fills in a short satisfaction survey, and the evidence is not complete without the survey."),
        ],
        // 5
        [
            (.others, "Once the evidence is uploaded, invoicing. You invoice Northwind only after the milestone date has passed and the proof of execution is accepted."),
            (.me, "Can we raise the purchase order earlier than the invoice?"),
            (.others, "A purchase order can be raised earlier, but never an invoice. An early invoice is returned by finance."),
            (.others, "The claim, with its evidence, must be submitted within forty-five days of delivery, and payment follows about sixty days after the invoice."),
            (.me, "Forty-five days for the claim, and payment sixty days after the invoice. Clear."),
        ],
        // 6 — rates and next steps
        [
            (.others, "Last subject, the rates. The budget for an engagement has to be sized with the pre-approved rates, not your own price list."),
            (.others, "There is a rate for a senior consultant, an associate and a project manager, and each country has its own rate card."),
            (.me, "We do not have the rate card for Indonesia yet."),
            (.others, "I will ask Budi Santoso to send you the Indonesia rate card by Friday."),
            (.me, "Thank you. With the rate card we can build the hours table for each engagement."),
        ],
        // 7
        [
            (.me, "On our side, once we have the rate card, I will nominate the two customers we discussed in the portal this week."),
            (.others, "Good. Please size the budget with the pre-approved rates from the rate card in both nominations, or they will be sent back."),
            (.me, "One question is still open: does training for the customer's staff count as a funded service?"),
            (.others, "I am not sure there is a rate for training. Budi will check whether training counts and come back to you next week."),
            (.others, "That is everything from me. Thanks, and we will speak again after the nominations are in."),
        ],
    ]
}

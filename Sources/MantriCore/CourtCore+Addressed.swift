import CourtContract
import Foundation

/// An order the King gives to one member of the court alone, by opening it
/// with an at-sign and the member's name: "@SENAPATI make the tests pass".
///
/// The order still goes to MANTRI, who writes the member's brief and reports
/// back to the King, but MANTRI is told whose order it is, and the court
/// refuses any work MANTRI gives out for it to another member. The name is
/// read from the order's own words each time, so nothing more is kept for it
/// and a reopened court routes the order the same way.
extension CourtCore {
    /// The member an order's words give it to alone, or `nil` for an order to the court as a whole.
    /// The member is named by its id or by its name, in any case, right after the at-sign at the
    /// very start, and ends there: "@senapati, fix it" and "@SENAPATI: fix it" both name SENAPATI.
    func addressee(of text: String) -> PersonaID? {
        guard text.first == "@" else { return nil }
        let rest = text.dropFirst().lowercased()
        var found: (id: PersonaID, length: Int)?
        for agent in court.agents {
            for word in [agent.info.id.rawValue, agent.info.name].map({ $0.lowercased() }) where !word.isEmpty {
                guard rest.hasPrefix(word) else { continue }
                // The whole name, not the start of a longer word.
                let next = rest.dropFirst(word.count).first
                guard next.map({ !$0.isLetter && !$0.isNumber && $0 != "_" && $0 != "-" }) ?? true else { continue }
                if word.count > found?.length ?? 0 { found = (agent.info.id, word.count) }
            }
        }
        return found?.id
    }

    /// What MANTRI hears of an order given to one member alone, before the King's words.
    func addressedNote(for member: PersonaID) -> String {
        "[Court note] The King gave this order to \(name(member)) alone. Give its work to \(name(member)) and to no "
            + "other member of the court; the court refuses work for it given to anyone else."
    }

    /// Why work for `orderID` may not go to `member`, or `nil` when it may.
    func addressedRefusal(for order: Order, to member: PersonaID) -> String? {
        guard let only = addressee(of: order.text), only != member else { return nil }
        return "Refused: the King gave this order to \(name(only)) alone, so its work cannot go to \(name(member)). "
            + "Give it to \(name(only)), or tell the King why it needs someone else."
    }
}

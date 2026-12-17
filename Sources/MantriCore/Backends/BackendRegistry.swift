import CourtContract
import Foundation

/// Every CLI tool the app knows, and which one a persona's sessions run on.
///
/// Which one is the King's choice, kept in `BackendChoice`: one court-wide
/// default and an optional override per persona. Delegation goes through
/// the court's own records, not through a tool, so MANTRI on one tool can
/// give work to SENAPATI on another.
struct BackendRegistry: Sendable {
    /// In the order the settings screen lists them. The first is the
    /// court-wide default until the King chooses another.
    let backends: [any SessionBackend]

    init(_ backends: [any SessionBackend]) {
        precondition(!backends.isEmpty, "a court needs at least one backend")
        self.backends = backends
    }

    var ids: [BackendID] { backends.map(\.id) }

    /// The default when the King has not chosen one.
    var fallback: BackendID { backends[0].id }

    func backend(_ id: BackendID) -> (any SessionBackend)? {
        backends.first { $0.id == id }
    }

    /// The tool `persona`'s sessions run on. A choice naming a tool this
    /// build does not know falls back to the default, then to the first.
    func backend(for persona: PersonaID, choice: BackendChoice) -> any SessionBackend {
        backend(choice.backend(for: persona)) ?? backend(choice.courtDefault) ?? backends[0]
    }
}

/// Picks the account a fresh session runs on, from one tool's accounts.
///
/// Modelled on the account lists Firstmate keeps: each account's room is
/// measured, a healthy one is picked, and the pick is remembered so that a
/// task taken up again returns to the same account rather than hopping.
/// Where a tool cannot say how much room is left, the least recently used
/// account is picked, which spreads the work across them.
enum AccountPicker {
    /// Below this share of its allowance an account is passed over while another has more.
    static let lowRoom = 0.05
    /// How long an account that reported its limit reached, without saying
    /// when it starts over, is passed over.
    static let defaultCooling: TimeInterval = 15 * 60

    struct Candidate: Sendable {
        var account: BackendAccount
        var readiness: BackendReadiness
        var usage: CourtStore.AccountUsage?
    }

    /// The room an account is known to have now: `nil` when it was never
    /// measured, or when its window has started over since.
    static func knownRoom(_ usage: CourtStore.AccountUsage?, now: Date) -> Double? {
        guard let usage, let room = usage.room else { return nil }
        if let resetsAt = usage.resetsAt, resetsAt <= now { return nil }
        return room
    }

    static func isCooling(_ usage: CourtStore.AccountUsage?, now: Date) -> Bool {
        guard let until = usage?.coolingUntil else { return false }
        return until > now
    }

    /// Whether an account can take a session now: signed in, not cooling,
    /// and not known to be nearly used up.
    static func isHealthy(_ candidate: Candidate, now: Date) -> Bool {
        guard candidate.readiness.isReady, !isCooling(candidate.usage, now: now) else { return false }
        return (knownRoom(candidate.usage, now: now) ?? 1) >= lowRoom
    }

    /// The account to start a fresh session on, or `nil` if none is signed in.
    ///
    /// Healthy accounts come first, the one with most room left first; one
    /// that was never measured counts as half full, so a measured account
    /// with plenty of room is preferred to it and a nearly used one is not.
    /// Ties go to the account used least recently. With no healthy account,
    /// the signed-in one that frees up soonest is picked: its session may be
    /// refused, which is what the King would see anyway.
    static func pick(_ candidates: [Candidate], now: Date) -> BackendAccount? {
        let ready = candidates.enumerated().filter { $0.element.readiness.isReady }
        guard !ready.isEmpty else { return nil }
        let healthy = ready.filter { isHealthy($0.element, now: now) }
        if !healthy.isEmpty {
            return healthy.min { a, b in
                let (roomA, roomB) = (knownRoom(a.element.usage, now: now) ?? 0.5, knownRoom(b.element.usage, now: now) ?? 0.5)
                if roomA != roomB { return roomA > roomB }
                let (usedA, usedB) = (a.element.usage?.lastUsedAt ?? .distantPast, b.element.usage?.lastUsedAt ?? .distantPast)
                if usedA != usedB { return usedA < usedB }
                return a.offset < b.offset
            }?.element.account
        }
        return ready.min { a, b in
            let (freeA, freeB) = (a.element.usage?.coolingUntil ?? .distantPast, b.element.usage?.coolingUntil ?? .distantPast)
            if freeA != freeB { return freeA < freeB }
            return a.offset < b.offset
        }?.element.account
    }

    /// What is known of an account once a tool has reported its room.
    static func usage(after room: AccountRoom, was usage: CourtStore.AccountUsage?, at now: Date) -> CourtStore.AccountUsage {
        var updated = usage ?? CourtStore.AccountUsage()
        updated.room = room.remaining
        updated.resetsAt = room.resetsAt
        updated.measuredAt = now
        updated.session = AllowanceWindow.after(room.session, was: usage?.session, at: now)
        updated.week = AllowanceWindow.after(room.week, was: usage?.week, at: now)
        updated.onExtraUsage = room.onExtraUsage
        // A report may carry one window; the room is the tighter of the two known,
        // and it lasts until that window starts over.
        let fullest = [updated.session, updated.week].compactMap { $0 }.max { $0.used < $1.used }
        if !room.limitReached, let fullest {
            let left = min(room.remaining, max(0, 1 - fullest.used))
            if left < room.remaining { updated.resetsAt = fullest.resetsAt ?? room.resetsAt }
            updated.room = room.onExtraUsage ? max(lowRoom, left) : left
        }
        updated.coolingUntil =
            room.limitReached ? max(room.resetsAt ?? now.addingTimeInterval(defaultCooling), now.addingTimeInterval(60)) : nil
        return updated
    }
}

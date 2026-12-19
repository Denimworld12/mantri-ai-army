import CourtContract
import Foundation

/// Heavy work waits until this Mac has room for it.
///
/// A task whose member runs commands (builds, test runs) is measured
/// against the room on this Mac before its session starts: memory free, and
/// how busy the processors are (see `RoomRule`). Short of either, it does
/// not start. It waits with no session, its card says what the Mac is short
/// of, and the room is measured again every `RoomGauge.interval`. Once there
/// is room, the task that has waited longest starts, and the rest look again
/// after the next interval, so that they do not all start together into the
/// room one of them is about to take. A task that comes new does not go
/// ahead of those waiting, nor start within an interval of another: the
/// load it adds takes a while to show. The King may start one at once.
///
/// While it waits the task is between tries, as one waiting to start again
/// after an error is (`taskRetryWaits`): it counts as at work, the King's
/// words for it are held, and stopping it or its order ends the wait.
extension CourtCore {
    /// A task waiting for room on this Mac, and how it is to start.
    struct RoomHold {
        var wait: RoomWait
        var start: TaskStart
        /// Where it came in the queue: of two that began to wait at the same moment, the one that came first goes first.
        var arrival: Int
    }

    /// Whether `delegation` is measured against the room on this Mac before
    /// it starts: only a task whose member runs commands is.
    func isMeasured(_ delegation: Delegation) -> Bool {
        roomGauge != nil && court.persona(delegation.persona)?.abilities.contains(.shell) == true
    }

    /// Why `delegation` may not start now, in plain words, or `nil` when it
    /// may: this Mac is short of room, another task waits for room ahead of
    /// it, or another has just started and what it takes does not show yet.
    func roomShortage(for delegation: Delegation) -> String? {
        guard let roomGauge, isMeasured(delegation) else { return nil }
        if let room = roomGauge.measure(), let short = roomGauge.rule.shortage(room) { return short }
        if roomWaitList().contains(where: { $0.delegationID != delegation.id && isAhead($0, of: delegation.id) }) {
            return Self.waitsBehindWords
        }
        if let last = lastMeasuredStart, now().timeIntervalSince(last) < roomGauge.interval {
            return Self.justStartedWords
        }
        return nil
    }

    static let waitsBehindWords = "another task is waiting for room ahead of it"
    static let justStartedWords = "another task has just started, and what it takes does not show yet"

    /// Whether `wait` goes before the task `id`: it has waited longer, or
    /// `id` is not waiting at all.
    private func isAhead(_ wait: RoomWait, of id: String) -> Bool {
        guard let own = roomHolds[id], taskRetryWaits[id] != nil, let other = roomHolds[wait.delegationID] else { return true }
        return Self.queueOrder(other, own)
    }

    /// Whether `a` goes before `b` in the queue for room: the longer waiting first, then the first to come.
    private static func queueOrder(_ a: RoomHold, _ b: RoomHold) -> Bool {
        (a.wait.since, a.arrival) < (b.wait.since, b.arrival)
    }

    /// Notes that a measured task starts now, so the next one waits an interval.
    func tookRoom(_ delegation: Delegation) {
        if isMeasured(delegation) { lastMeasuredStart = now() }
    }

    /// Holds a task until this Mac has room for it. Returns `nil`: waiting is not failing.
    func holdForRoom(_ delegation: Delegation, short: String, start: TaskStart) -> String? {
        let id = delegation.id
        taskRetryWaits.removeValue(forKey: id)?.cancel()
        let since = roomHolds[id]?.wait.since ?? now()
        let arrival = roomHolds[id]?.arrival ?? roomArrivals
        roomArrivals += 1
        roomHolds[id] = RoomHold(
            wait: RoomWait(orderID: delegation.orderID, delegationID: id, persona: delegation.persona, short: short, since: since),
            start: start, arrival: arrival)
        let interval = roomGauge?.interval ?? RoomGauge.live.interval
        taskRetryWaits[id] = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled, let self else { return }
                if await self.lookForRoom(id) { return }
            }
        }
        note(
            delegation.persona,
            "\(name(delegation.persona)) waits for room on this Mac before it starts: \(short). It starts by itself once there is room.",
            orderID: delegation.orderID, delegationID: id, lane: .waiting)
        refreshCourt()
        return nil
    }

    /// Measures the room again for a waiting task, and starts it if there is
    /// room and it is the one to go next. Returns whether its wait is over.
    private func lookForRoom(_ id: String) -> Bool {
        guard taskRetryWaits[id] != nil, let hold = roomHolds[id] else { return true }
        guard let delegation = delegations[id], delegation.status == .running, endings[delegation.orderID] == nil else {
            leaveRoomWait(id)
            return true
        }
        if let short = roomShortage(for: delegation) {
            if short != hold.wait.short {
                roomHolds[id]?.wait.short = short
                announceRoomWaits()
            }
            return false
        }
        // There is room, it is the longest waiting, and nothing has just started.
        tookRoom(delegation)
        leaveRoomWait(id)
        note(
            delegation.persona, "This Mac has room again, so \(name(delegation.persona)) starts.", orderID: delegation.orderID,
            delegationID: id, lane: .working)
        if let failure = startTaskNow(delegation, hold.start) {
            closeDelegation(delegation, as: .failed, result: failure, tellMantri: true)
        }
        refreshCourt()
        return true
    }

    /// Starts a task that waits for room now, at the King's word.
    func startWithoutRoom(delegationID id: String) {
        guard takesUpWork, let hold = roomHolds[id], let wait = taskRetryWaits[id], let delegation = delegations[id],
            delegation.status == .running, endings[delegation.orderID] == nil
        else {
            emit(.notice("That task is no longer waiting for room, so nothing was started."))
            return
        }
        wait.cancel()
        tookRoom(delegation)
        leaveRoomWait(id)
        note(
            delegation.persona, "The King started \(name(delegation.persona)) without waiting for room on this Mac.",
            orderID: delegation.orderID, delegationID: id, lane: .working)
        if let failure = startTaskNow(delegation, hold.start) {
            closeDelegation(delegation, as: .failed, result: failure, tellMantri: true)
        }
        refreshCourt()
    }

    private func leaveRoomWait(_ id: String) {
        taskRetryWaits[id] = nil
        roomHolds[id] = nil
        announceRoomWaits()
    }

    /// Every task waiting for room, oldest wait first. A hold whose wait was
    /// ended elsewhere (the task stopped, interrupted, or its order ended)
    /// is let go here.
    func roomWaitList() -> [RoomWait] {
        roomHolds.values.filter { taskRetryWaits[$0.wait.delegationID] != nil }.sorted(by: Self.queueOrder).map(\.wait)
    }

    func announceRoomWaits() {
        for id in roomHolds.keys where taskRetryWaits[id] == nil { roomHolds[id] = nil }
        let waits = roomWaitList()
        guard waits != announcedRoomWaits else { return }
        announcedRoomWaits = waits
        emit(.roomWaitsChanged(waits))
    }
}

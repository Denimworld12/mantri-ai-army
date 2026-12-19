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
/// room one of them is about to take. The King may start one at once.
///
/// While it waits the task is between tries, as one waiting to start again
/// after an error is (`taskRetryWaits`): it counts as at work, the King's
/// words for it are held, and stopping it or its order ends the wait.
extension CourtCore {
    /// A task waiting for room on this Mac, and how it is to start.
    struct RoomHold {
        var wait: RoomWait
        var start: TaskStart
    }

    /// What this Mac is short of for `delegation` to start now, in plain
    /// words, or `nil` when it may start. Only a task whose member runs
    /// commands is measured.
    func roomShortage(for delegation: Delegation) -> String? {
        guard let roomGauge, court.persona(delegation.persona)?.abilities.contains(.shell) == true,
            let room = roomGauge.measure()
        else { return nil }
        return roomGauge.rule.shortage(room)
    }

    /// Holds a task until this Mac has room for it. Returns `nil`: waiting is not failing.
    func holdForRoom(_ delegation: Delegation, short: String, start: TaskStart) -> String? {
        let id = delegation.id
        taskRetryWaits.removeValue(forKey: id)?.cancel()
        let since = roomHolds[id]?.wait.since ?? now()
        roomHolds[id] = RoomHold(
            wait: RoomWait(orderID: delegation.orderID, delegationID: id, persona: delegation.persona, short: short, since: since),
            start: start)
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
            "This Mac is short of room: \(short). So \(name(delegation.persona)) waits to start, and starts once there is room again.",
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
        // One at a time, the longest waiting first.
        let interval = roomGauge?.interval ?? RoomGauge.live.interval
        if roomWaitList().first?.delegationID != id { return false }
        if let last = lastLeftRoomWait, now().timeIntervalSince(last) < interval { return false }
        lastLeftRoomWait = now()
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
        roomHolds.values.filter { taskRetryWaits[$0.wait.delegationID] != nil }.map(\.wait)
            .sorted { ($0.since, $0.delegationID) < ($1.since, $1.delegationID) }
    }

    func announceRoomWaits() {
        for id in roomHolds.keys where taskRetryWaits[id] == nil { roomHolds[id] = nil }
        let waits = roomWaitList()
        guard waits != announcedRoomWaits else { return }
        announcedRoomWaits = waits
        emit(.roomWaitsChanged(waits))
    }
}

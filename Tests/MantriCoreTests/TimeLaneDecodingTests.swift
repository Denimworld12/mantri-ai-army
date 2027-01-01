import CourtContract
import Foundation
import Testing

/// A line of activity from a newer sender, marked with a lane this build
/// does not know, still arrives whole.
@Suite struct TimeLaneDecodingTests {
    private let line = Activity(
        id: "a1", orderID: "o1", persona: .senapati, delegationID: "d1", kind: .note, text: "Trying again in 5 seconds.",
        at: Date(timeIntervalSince1970: 100), lane: .queued)

    /// The line as a sender would write it, with its lane set to `lane` (removed when `nil`).
    private func sent(lane: String?) throws -> [String: Any] {
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(line)) as? [String: Any])
        json["lane"] = lane
        return json
    }

    @Test func aLaneThisBuildDoesNotKnowReadsAsNoLaneAndTheLineStillArrives() throws {
        let decoded = try JSONDecoder().decode(Activity.self, from: JSONSerialization.data(withJSONObject: sent(lane: "resting")))
        var expected = line
        expected.lane = nil
        #expect(decoded == expected)

        // Nor does it cost the King the rest of the order's record.
        let order = Order(id: "o1", text: "Build it", workspacePath: "/work", status: .running, createdAt: Date(timeIntervalSince1970: 90))
        var record = try #require(
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(OrderRecord(order: order, delegations: []))) as? [String: Any])
        record["activity"] = [try sent(lane: "resting"), try sent(lane: "queued")]
        let decodedRecord = try JSONDecoder().decode(OrderRecord.self, from: JSONSerialization.data(withJSONObject: record))
        #expect(decodedRecord.activity.map(\.lane) == [nil, .queued])
    }

    @Test func aKnownLaneOrNoneReadsAsSent() throws {
        #expect(try JSONDecoder().decode(Activity.self, from: JSONEncoder().encode(line)) == line)
        let withoutLane = try JSONDecoder().decode(Activity.self, from: JSONSerialization.data(withJSONObject: sent(lane: nil)))
        #expect(withoutLane.lane == nil)
        #expect(withoutLane.text == line.text)
    }
}

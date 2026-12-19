import Darwin
import Foundation

/// How much room this Mac has for one more heavy task, as measured once.
struct MachineRoom: Sendable, Equatable {
    /// Bytes of memory that can be had without pushing anything out: what is
    /// free, and what macOS keeps only as a cache it gives up at once.
    var freeMemory: UInt64
    /// How many processes wanted a processor, on average, over the last minute.
    var load: Double
    var processors: Int

    /// This Mac, as macOS is asked about it. Taken once: each call of
    /// `mach_host_self` adds a reference that is never given back.
    private static let host = mach_host_self()

    /// The room on this Mac now, or `nil` if macOS would not say.
    static func measure() -> MachineRoom? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let host = Self.host
        let read = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        var pageSize: vm_size_t = 0
        guard read == KERN_SUCCESS, host_page_size(host, &pageSize) == KERN_SUCCESS else { return nil }
        var loads = [Double](repeating: 0, count: 3)
        guard getloadavg(&loads, 3) >= 1 else { return nil }
        let pages = UInt64(stats.free_count) + UInt64(stats.inactive_count)
        return MachineRoom(
            freeMemory: pages * UInt64(pageSize), load: loads[0], processors: ProcessInfo.processInfo.activeProcessorCount)
    }
}

/// When this Mac is too short of room for a heavy task to start.
///
/// A heavy task is one whose member runs commands: builds and test runs,
/// which take memory and every processor they can get. Started on a Mac
/// already short of either, it slows everything on it, the King's own work
/// and the other tasks too. Such a task waits instead, and says why.
struct RoomRule: Sendable, Equatable {
    /// Under this much memory free, a heavy task waits.
    var leastFreeMemory: UInt64
    /// Over this load for each processor, a heavy task waits.
    var mostLoadPerProcessor: Double

    static let standard = RoomRule(leastFreeMemory: 2_000_000_000, mostLoadPerProcessor: 1.5)

    /// What the Mac is short of, in plain words, or `nil` when there is room.
    func shortage(_ room: MachineRoom) -> String? {
        var short: [String] = []
        if room.freeMemory < leastFreeMemory {
            short.append("only \(Self.gigabytes(room.freeMemory)) of memory is free, under the \(Self.gigabytes(leastFreeMemory)) it waits for")
        }
        let processors = max(1, room.processors)
        let most = mostLoadPerProcessor * Double(processors)
        if room.load > most {
            short.append(
                "its \(processors) processors are busy, with a load of \(Self.oneDecimal(room.load)), over the "
                    + "\(Self.oneDecimal(most)) it waits for")
        }
        return short.isEmpty ? nil : short.joined(separator: ", and ")
    }

    /// "1.4 GB".
    static func gigabytes(_ bytes: UInt64) -> String {
        "\(oneDecimal(Double(bytes) / 1_000_000_000)) GB"
    }

    /// "1.4", or "2" for a whole number.
    static func oneDecimal(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(format: "%.1f", rounded)
    }
}

/// How the court measures the room on this Mac before a heavy task starts.
struct RoomGauge: Sendable {
    var rule: RoomRule
    /// How long a waiting task waits before the room is measured again.
    var interval: TimeInterval
    var measure: @Sendable () -> MachineRoom?

    /// The app's: the room on this Mac, measured again every 15 seconds.
    static let live = RoomGauge(rule: .standard, interval: 15, measure: MachineRoom.measure)
}

import Foundation

/// What the Mac is running short of, as the window shows it: room on the
/// disks the court writes to, and memory. Each task works in a copy of the
/// King's folder, and copies fill disks; a Mac short of memory slows every
/// session down. Written to the page as JSON (see `machineChanged` in notify.js).
struct MachineStrain: Codable, Equatable, Sendable {
    /// A disk with little room left.
    struct Disk: Codable, Equatable, Sendable {
        /// The disk's name, as Finder shows it.
        var name: String
        /// Bytes free for things that matter, as Finder counts them.
        var free: Int64
        var total: Int64
        /// Under `MachineWatch.outOfRoom`: new tasks may fail for want of room.
        var isNearlyFull: Bool
        /// What the court keeps on it: "tasks" (task copies and records), "folder" (the working folder), or both.
        var holds: [String]
    }

    var disks: [Disk] = []
    /// How hard macOS says memory is pressed, when it is: "warning" or "critical".
    var memory: String?
}

/// How much room one disk has, as `MachineWatch.measure` finds it.
struct DiskRoom: Equatable, Sendable {
    /// Tells disks apart: the path the disk is mounted at.
    var volume: String
    var name: String
    var free: Int64
    var total: Int64
}

/// Watches the room on the disks the court writes to, and memory pressure,
/// and says when either changes. Disks are measured every minute and whenever
/// the working folder changes; memory pressure is said by macOS as it comes.
@MainActor
final class MachineWatch {
    /// Under this much room a disk is short of it.
    static let lowOnRoom: Int64 = 10 * 1_000_000_000
    /// Under this much, a task's copy of the folder may not fit.
    static let outOfRoom: Int64 = 2 * 1_000_000_000
    static let interval: TimeInterval = 60

    /// Where task copies and the records are kept.
    let tasksFolder: URL?
    /// The King's working folder, once the court has said which it is.
    var workingFolder: String? {
        didSet { if workingFolder != oldValue { check() } }
    }
    /// What the last check found.
    private(set) var strain = MachineStrain()
    /// Told whenever `strain` changes.
    var changed: @MainActor (MachineStrain) -> Void = { _ in }

    private let measure: @Sendable (URL) -> DiskRoom?
    private var memory: String?
    private var timer: Timer?
    private var pressure: (any DispatchSourceMemoryPressure)?

    /// `measure` is for tests; by default each disk is asked how much room it has.
    init(tasksFolder: URL?, measure: @escaping @Sendable (URL) -> DiskRoom? = MachineWatch.room(at:)) {
        self.tasksFolder = tasksFolder
        self.measure = measure
    }

    /// Starts measuring by the clock and listening for memory pressure.
    func start() {
        guard timer == nil else { return }
        check()
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        source.setEventHandler { [weak self, weak source] in
            guard let event = source?.data else { return }
            MainActor.assumeIsolated { self?.memoryPressed(event) }
        }
        source.resume()
        pressure = source
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        pressure?.cancel()
        pressure = nil
    }

    func memoryPressed(_ event: DispatchSource.MemoryPressureEvent) {
        memory = event.contains(.critical) ? "critical" : event.contains(.warning) ? "warning" : nil
        check()
    }

    /// Measures the disks again, and says so if what is short has changed.
    func check() {
        var rooms: [(DiskRoom, String)] = []
        if let tasksFolder, let room = measure(tasksFolder) { rooms.append((room, "tasks")) }
        if let workingFolder, let room = measure(URL(fileURLWithPath: workingFolder)) { rooms.append((room, "folder")) }
        let now = Self.strain(of: rooms, memory: memory)
        guard now != strain else { return }
        strain = now
        changed(now)
    }

    /// The disks short of room, each once with all it holds, and the memory pressure.
    static func strain(of rooms: [(DiskRoom, String)], memory: String?) -> MachineStrain {
        var disks: [MachineStrain.Disk] = []
        var volumes: [String] = []
        for (room, holds) in rooms where room.free < lowOnRoom {
            if let i = volumes.firstIndex(of: room.volume) {
                if !disks[i].holds.contains(holds) { disks[i].holds.append(holds) }
                continue
            }
            volumes.append(room.volume)
            disks.append(
                MachineStrain.Disk(name: room.name, free: room.free, total: room.total, isNearlyFull: room.free < outOfRoom, holds: [holds]))
        }
        return MachineStrain(disks: disks, memory: memory)
    }

    /// How much room the disk that holds `folder` has: the nearest folder above it that is there.
    nonisolated static func room(at folder: URL) -> DiskRoom? {
        var url = folder
        while !FileManager.default.fileExists(atPath: url.path), url.pathComponents.count > 1 {
            url = url.deletingLastPathComponent()
        }
        let keys: Set<URLResourceKey> = [
            .volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey, .volumeNameKey, .volumeLocalizedNameKey, .volumeURLKey,
        ]
        guard let values = try? url.resourceValues(forKeys: keys), let free = values.volumeAvailableCapacityForImportantUsage,
            let total = values.volumeTotalCapacity
        else { return nil }
        return DiskRoom(
            volume: values.volume?.path ?? "/", name: values.volumeLocalizedName ?? values.volumeName ?? "this Mac's disk", free: free,
            total: Int64(total))
    }
}

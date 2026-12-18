import AppKit
import Foundation

/// The window's two sounds. Each is made here, note by note, from sine waves:
/// no recording or sound file is used. The page asks for one (motion.js) and
/// the app plays it only while the King's Sounds switch is on.
enum Chime: String, Codable, CaseIterable, Sendable {
    /// Something has come to wait on the King: a question, a plan, work to merge, a report.
    case waiting
    /// Work the King said to merge is in the folder.
    case merged

    static let sampleRate = 44_100

    /// The notes: when each starts, in seconds; its pitch, in hertz; and how
    /// long it takes to fall to about a third.
    private var notes: [(start: Double, pitch: Double, ring: Double)] {
        switch self {
        // Two soft notes, a fifth apart, the second higher: "look here".
        case .waiting: [(0, 783.99, 0.30), (0.16, 1174.66, 0.40)]
        // Four quick notes rising through a chord: "done".
        case .merged: [(0, 523.25, 0.20), (0.075, 659.25, 0.20), (0.15, 783.99, 0.22), (0.225, 1046.50, 0.34)]
        }
    }

    /// How long it lasts, to its last sample.
    var seconds: Double {
        switch self {
        case .waiting: 1.2
        case .merged: 1.1
        }
    }

    /// The samples, from -1 to 1, the loudest at `peak`. It starts and ends in silence, so it never clicks.
    func samples(peak: Double = 0.45) -> [Double] {
        let rate = Double(Self.sampleRate)
        let count = Int(seconds * rate)
        var out = [Double](repeating: 0, count: count)
        for note in notes {
            let from = Int(note.start * rate)
            for i in from..<count {
                let t = Double(i - from) / rate
                let rise = min(1, t / 0.006)
                // A plain tone with two quieter overtones that die away sooner, as a small bell's do.
                let tone =
                    sin(2 * .pi * note.pitch * t)
                    + 0.28 * sin(2 * .pi * note.pitch * 2.01 * t) * exp(-t / (note.ring * 0.5))
                    + 0.10 * sin(2 * .pi * note.pitch * 3.03 * t) * exp(-t / (note.ring * 0.3))
                out[i] += tone * rise * exp(-t / note.ring)
            }
        }
        let tail = Int(0.05 * rate)
        for i in 0..<tail { out[count - 1 - i] *= Double(i) / Double(tail) }
        let loudest = out.map(abs).max() ?? 0
        return loudest > 0 ? out.map { $0 / loudest * peak } : out
    }

    /// The sound as a WAV file: 16-bit samples, one channel.
    var wav: Data {
        let pcm = samples().map { Int16(max(-1, min(1, $0)) * Double(Int16.max)) }
        var data = Data()
        func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = UInt32(pcm.count * 2)
        data.append(contentsOf: Array("RIFF".utf8))
        put(36 + bytes)
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        put(UInt32(16))  // the size of the format part
        put(UInt16(1))  // plain samples
        put(UInt16(1))  // one channel
        put(UInt32(Self.sampleRate))
        put(UInt32(Self.sampleRate * 2))  // bytes a second
        put(UInt16(2))  // bytes a sample
        put(UInt16(16))  // bits a sample
        data.append(contentsOf: Array("data".utf8))
        put(bytes)
        for sample in pcm { put(sample) }
        return data
    }

    /// Sounds still playing, kept until they end.
    @MainActor private static var playing: [NSSound] = []

    /// Plays it through the Mac's speakers, at the volume the Mac is set to.
    @MainActor static func play(_ chime: Chime) {
        guard let sound = NSSound(data: chime.wav) else { return }
        playing.removeAll { !$0.isPlaying }
        playing.append(sound)
        sound.play()
    }
}

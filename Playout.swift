import Foundation

/// One queue per authenticated stream. Only the serial stream worker touches it.
/// Packets carry 10 ms of PCM. BlackHole consumption determines the next deadline.
struct Playout {
    private var packets: [UInt64:Data] = [:]
    private var firstTime: Double?
    private var playing = false
    private var consecutive = 0
    private var smoothedDepth = 11.0
    private var highest: UInt64 = 0
    private(set) var next: UInt64 = 0
    private(set) var lost = 0
    private(set) var late = 0
    private(set) var reordered = 0
    private(set) var restarts = 0
    // Reserve about 80 ms for late UDP packets plus one callback and DSP.
    private(set) var delay = 0.100
    private var previousArrival: Double?
    private(set) var longestInterval = 0.0

    mutating func enqueue(_ seq: UInt64, _ pcm: Data, at time: Double) -> Bool {
        if seq < next { late += 1; return false }
        guard packets[seq] == nil else { return false }
        if let previous = previousArrival {
            longestInterval = max(longestInterval, time-previous)
        }
        previousArrival = time
        if firstTime == nil || seq-next >= 25 {
            // Bound memory and latency across sleep, extended loss or a stalled device.
            if firstTime == nil && restarts>0 { lost += Int(seq-next) }
            if firstTime != nil {
                lost += Int(seq-next)-packets.count
                packets.removeAll(keepingCapacity:true)
                restarts += 1
            }
            firstTime = time
            next = seq
            playing = false
            consecutive = 0
            smoothedDepth = delay*100 + 1
        }
        if seq < highest { reordered += 1 }
        highest = max(highest,seq)
        packets[seq] = pcm
        return true
    }

    mutating func pump(at time: Double) {
        guard let first = firstTime else { return }
        if !playing {
            guard time-first >= delay, packets.count >= 3 else { return }
            playing = true
        }
        // Do not run the DSP in network bursts. Keep a small processed reserve
        // and leave the rest in sequence order until close to render time.
        let target = Int(outputTarget())
        var depth = Int(outputBuffered())
        while depth < target {
            if let frame = packets.removeValue(forKey: next) {
                frame.withUnsafeBytes { feedFrame($0.baseAddress!) }
                consecutive = 0
            } else {
                // Give a reordered packet one more callback if there is headroom.
                if depth > target-480 { break }
                if packets.isEmpty && consecutive >= 6 {
                    firstTime = nil
                    playing = false
                    restarts += 1
                    delay = min(0.130,delay+0.010)
                    break
                }
                if consecutive == 0 && packets.isEmpty {
                    delay = min(0.130,delay+0.010)
                }
                lost += 1
                consecutive += 1
                feedFrame(nil)
            }
            next += 1
            depth += 480
            // Correct slow clock skew without discarding audio or changing
            // playback speed on each individual network burst.
            let queued = next > highest ? 0 : Int(highest-next)+1
            let total = Double(queued)+Double(depth)/480
            smoothedDepth += (total-smoothedDepth)*0.01
            let delta = smoothedDepth - (delay*100+1)
            setDrift(Int32(min(2500,max(-2500,delta*900))))
        }
    }
}

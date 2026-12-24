import Foundation

@main struct PlayoutTest {
    static func main() {
        check(false)
        check(true)
    }
    static func check(_ filters: Bool) {
        var play = Playout()
        setEchoMode(filters,false)
        resetStream(filters)
        setTestReference(filters)
        var arrivals = [(Int,Int)]()
        let drops:Set<Int> = [87,88,204,450,451,452,875,1100]
        for n in 0..<1600 where !drops.contains(n) {
            // Eight consecutive packets can arrive together. Also force
            // non-adjacent reordering and an out-of-order third packet.
            let burst = n<12 ? 0 : max(0, 7-(n%43))*480
            let extra = n%43==8 || n==2 ? 1700 : 0
            arrivals.append((n*480+max(extra,burst),n))
        }
        arrivals.sort { a,b in a.0 == b.0 ? a.1<b.1 : a.0<b.0 }
        var packet=0, weak=0, checked=0, nextRead=0, nextPump=0
        for time in 0..<(1599*480) {
            while packet<arrivals.count && arrivals[packet].0<=time {
                let n=arrivals[packet].1
                let samples = (0..<480).map { i in Int16(6000*sin(Double(n*480+i)*2*Double.pi*187/48000)) }
                let pcm=samples.withUnsafeBytes {Data($0)}
                precondition(play.enqueue(UInt64(n),pcm,at:Double(time)/48000))
                precondition(!play.enqueue(UInt64(n),pcm,at:Double(time)/48000))
                packet+=1
            }
            if time==nextPump {
                play.pump(at:Double(time)/48000)
                nextPump += 96
            }
            if time==nextRead {
                if filters { addTestReference() }
                let level=renderRMS()
                if time>9600 {
                    checked+=1
                    if level < 0.025 { weak+=1 }
                }
                nextRead += 512
            }
        }
        print("Simulated 512-sample callbacks · \(weak)/\(checked) weak · \(play.reordered) reordered · \(play.lost) missing · \(underrunCount()) underruns")
        precondition(play.lost==drops.count && play.reordered>10 && play.restarts==0)
        precondition(weak==0 && underrunCount()==0)
        if filters { return }
        // A long stall must decay to silence, then accept an entirely new run.
        for n in 0..<30 {
            play.pump(at:16+Double(n)*0.01)
            let x=renderRMS()
            if n>17 { precondition(x==0) }
        }
        precondition(play.restarts==1)
        for n in 0..<16 {
            let data=Data(repeating:28,count:960)
            precondition(play.enqueue(UInt64(1640+n),data,at:17+Double(n)*0.01))
            play.pump(at:17+Double(n)*0.01)
            let x=renderRMS()
            if n>14 { precondition(x>0.1) }
        }
        print("Long stall, silence and recovery OK")
    }
}

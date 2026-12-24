import Foundation
import CryptoKit
import Darwin

let port: UInt16 = 45828
let options = Set(CommandLine.arguments.dropFirst())
let strict = options.contains("--strict")
let stats = options.contains("--stats")
if options == ["--check"] {
    setbuf(stdout,nil)
    exit(checkAudio() ? 0 : 1)
}
if !options.isSubset(of: ["--raw","--no-echo","--strict","--stats"]) ||
    (strict && !options.isDisjoint(with: ["--raw","--no-echo"])) {
    print("""
    macmic [--strict | --no-echo | --raw] [--stats]
    --strict     Mac sesi algılanırken mikrofonu susturur. İlk çıkış sesi doğrulanana kadar sessizdir.
    --stats      Her 5 saniyede sinyal düzeylerini ve filtre durumunu gösterir
    --check      Telefon olmadan 5 saniye boyunca ses yolunu denetler
    --no-echo    Yalnız gürültü azaltma
    --raw        Tüm ses filtrelerini kapat
    """)
    exit(options.contains("--help") ? 0 : 1)
}
let clean = !options.contains("--raw")
let echo = clean && !options.contains("--no-echo")
setEchoMode(echo,strict)
let keyFile = URL(fileURLWithPath:CommandLine.arguments[0]).resolvingSymlinksInPath()
    .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("macmic.key")
func fail(_ reason: String) -> Never {
    fputs("MacMic: \(reason)\n", stderr)
    exit(1)
}
guard let encoded = try? String(contentsOf:keyFile, encoding:.utf8),
      let keyData = Data(base64Encoded:encoded.trimmingCharacters(in:.whitespacesAndNewlines)), keyData.count==32
else { fail("Eşleşme anahtarı okunamadı.") }
let master = SymmetricKey(data:keyData)
let worker = DispatchQueue(label:"macmic.stream", qos:.userInteractive)
let referenceQueue = DispatchQueue(label:"macmic.reference")
let sock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
let addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
func address<T>(_ addr: inout sockaddr_in, _ fn:(UnsafeMutablePointer<sockaddr>) -> T) -> T {
    withUnsafeMutablePointer(to:&addr) { $0.withMemoryRebound(to:sockaddr.self,capacity:1,fn) }
}
func auth(_ key:SymmetricKey, _ body:Data) -> Data {
    Data(HMAC<SHA256>.authenticationCode(for:body,using:key))
}
func valid(_ key:SymmetricKey,_ d:Data) -> Bool {
    HMAC<SHA256>.isValidAuthenticationCode(d.suffix(32),authenticating:d.dropLast(32),using:key)
}
func send(_ packet: Data, to endpoint:sockaddr_in) {
    var dst=endpoint
    _ = packet.withUnsafeBytes { p in address(&dst) { sendto(sock,p.baseAddress,packet.count,0,$0,addrLen) } }
}
func now() -> Double { ProcessInfo.processInfo.systemUptime }
struct Connection {
    let peer: sockaddr_in
    let key: SymmetricKey
    let created = now()
    func matches(_ p:sockaddr_in) -> Bool { p.sin_addr.s_addr==peer.sin_addr.s_addr && p.sin_port==peer.sin_port }
}
final class Receiver {
    var pending: Connection?
    var lastHello=Data(), lastAnswer=Data()
    var active: Connection?
    var activity: NSObjectProtocol?
    var last = 0.0, lastCheck = 0.0, lastStats = 0.0
    var playout = Playout()
    var received=0
    func stop() {
        if active != nil {
            print("Bağlantı kapandı · \(received) paket · \(playout.lost) eksik")
            if echo { referenceQueue.async { stopReference() } }
            resetStream(false)
        }
        if let token=activity {
            ProcessInfo.processInfo.endActivity(token)
            activity=nil
        }
        active=nil; pending=nil
        playout=Playout()
        received=0
    }
    func tick() {
        if active != nil { playout.pump(at:now()) }
        if active != nil && now()-last>1.5 { stop() }
        if active != nil && echo && now()-lastCheck>=1 {
            lastCheck=now()
            referenceQueue.async { watchReference() }
        }
        if active != nil && stats && now()-lastStats>=5 {
            lastStats=now()
            reportAudio()
            print("Paket · \(received) alındı · \(playout.lost) eksik · \(playout.late) geç · \(playout.reordered) sıralandı · en uzun ara \(Int(playout.longestInterval*1000)) ms")
            print("Tampon hedefi \(Int((playout.delay*1000).rounded())) ms · yeniden dolum \(playout.restarts)")
        }
        if let p=pending, now()-p.created>4 { pending=nil }
    }
    func handle(_ packet: Data, from peer:sockaddr_in) {
        if packet.count==52 && packet.prefix(4)==Data("HI02".utf8) {
            guard active==nil, valid(master,packet) else { return }
            if pending != nil, lastHello==packet {
                send(lastAnswer,to:peer)
                return
            }
            let salt=SymmetricKey(size:.bits128).withUnsafeBytes { Data($0) }
            let challenge=packet.subdata(in:4..<20)+salt
            let answer=Data("OK02".utf8)+challenge
            let key=SymmetricKey(data:auth(master,Data("KEY2".utf8)+challenge))
            pending=Connection(peer:peer,key:key)
            lastHello=packet; lastAnswer=answer+auth(master,answer)
            send(lastAnswer,to:peer)
            return
        }
        guard (packet.count==988 || packet.count==28), packet.prefix(4)==Data("MIC2".utf8),
              let conn=active ?? pending, active?.matches(peer) != false else { return }
        let seq=packet.withUnsafeBytes { UInt64(bigEndian:$0.loadUnaligned(fromByteOffset:4,as:UInt64.self)) }
        guard seq<UInt64(Int32.max),
              let box=try? AES.GCM.SealedBox(combined:packet),
              let pcm=try? AES.GCM.open(box,using:conn.key) else { return }
        if pcm.isEmpty {
            if seq>=playout.next { stop() }
            return
        }
        guard playout.enqueue(seq,pcm,at:now()) else { return }
        if active==nil {
            active=Connection(peer:peer,key:conn.key); pending=nil
            activity=ProcessInfo.processInfo.beginActivity(
                options:[.latencyCritical,.userInitiatedAllowingIdleSystemSleep],
                reason:"MacMic canlı mikrofon aktarımı")
            resetStream(clean)
            print("Android bağlandı · 48 kHz PCM · \(clean ? "RNNoise açık" : "filtresiz")")
            lastCheck=0
            lastStats=now()
            if strict { print("Katı mod · İlk doğrulama için Mac’te kısa bir ses çalın. Çıkış sesi varken mikrofon kapalı.") }
        }
        last=now()
        if received%20==0 {
            let ack=Data("ACK2".utf8)+packet.subdata(in:4..<12)
            send(ack+auth(conn.key,ack),to:peer)
        }
        received+=1
    }
    func read() {
        var buf=[UInt8](repeating:0,count:1200)
        for _ in 0..<64 {
            var peer=sockaddr_in(), length=addrLen
            let size=address(&peer) { recvfrom(sock,&buf,1200,0,$0,&length) }
            if size<=0 { break }
            handle(Data(buf.prefix(size)),from:peer)
        }
    }
}
setbuf(stdout,nil)
var local=sockaddr_in()
local.sin_len=UInt8(addrLen); local.sin_family=sa_family_t(AF_INET); local.sin_port=port.bigEndian
guard sock>=0, address(&local,{ bind(sock,$0,addrLen) })==0,
      fcntl(sock,F_SETFL,O_NONBLOCK)==0 else { fail("UDP \(port) açılamadı. macmic zaten çalışıyor olabilir.") }
var receiveBuffer:Int32 = 256*1024
_ = setsockopt(sock,SOL_SOCKET,SO_RCVBUF,&receiveBuffer,socklen_t(MemoryLayout<Int32>.size))
guard openOutput() else { fail("BlackHole 2ch açılamadı. Ses MIDI Ayarları’nda biçimi 48.000 Hz yapın.") }
let receiver=Receiver()
let readSource=DispatchSource.makeReadSource(fileDescriptor:sock,queue:worker)
readSource.setEventHandler { receiver.read() }
readSource.resume()
let timer=DispatchSource.makeTimerSource(queue:worker)
timer.schedule(deadline:.now(),repeating:.milliseconds(2),leeway:.milliseconds(1))
timer.setEventHandler { receiver.tick() }
timer.resume()
let service=NetService(domain:"local.",type:"_macmic2._udp.",name:"MacMic",port:Int32(port))
service.publish()
let signals=[SIGTERM,SIGINT,SIGHUP].map { s -> DispatchSourceSignal in
    signal(s,SIG_IGN)
    let src=DispatchSource.makeSignalSource(signal:s,queue:.main)
    src.setEventHandler {
        service.stop()
        worker.sync { timer.cancel(); readSource.cancel(); receiver.stop() }
        referenceQueue.sync { closeOutput() }
        close(sock); exit(0)
    }
    src.resume()
    return src
}
print("Telefon bekleniyor · Android’de Başlat’a dokunun · Çıkış Ctrl+C")
RunLoop.main.run()

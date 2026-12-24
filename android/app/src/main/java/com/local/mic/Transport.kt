package com.local.mic

import android.net.*
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.os.SystemClock
import android.util.Base64
import java.net.*
import java.nio.ByteBuffer
import java.security.MessageDigest
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

internal const val PORT = 45828
private const val TYPE = "_macmic2._udp."
private fun mac(key: ByteArray) = Mac.getInstance("HmacSHA256").apply {
    init(SecretKeySpec(key, "HmacSHA256"))
}

@Suppress("DEPRECATION")
internal class Discovery(private val nsd: NsdManager) : NsdManager.DiscoveryListener, AutoCloseable {
    @Volatile var resolved: InetAddress? = null
    @Volatile private var closed = false
    init { runCatching { nsd.discoverServices(TYPE, NsdManager.PROTOCOL_DNS_SD, this) } }
    override fun onDiscoveryStarted(t: String) {}
    override fun onDiscoveryStopped(t: String) {}
    override fun onStartDiscoveryFailed(t: String, e: Int) {}
    override fun onStopDiscoveryFailed(t: String, e: Int) {}
    override fun onServiceLost(s: NsdServiceInfo) { if (s.serviceName.startsWith("MacMic")) resolved = null }
    override fun onServiceFound(s: NsdServiceInfo) {
        if (closed || !s.serviceName.startsWith("MacMic")) return
        runCatching {
            nsd.resolveService(s, object : NsdManager.ResolveListener {
                override fun onResolveFailed(s: NsdServiceInfo, e: Int) {}
                override fun onServiceResolved(s: NsdServiceInfo) {
                    if (!closed && s.port == PORT) {
                        resolved = if (Build.VERSION.SDK_INT >= 34) s.hostAddresses.firstOrNull { it is Inet4Address }
                            else s.host?.takeIf { it is Inet4Address }
                    }
                }
            })
        }
    }
    override fun close() {
        closed = true
        runCatching { nsd.stopServiceDiscovery(this) }
    }
}

internal class Transport(val socket: DatagramSocket) {
    private val random = SecureRandom()
    private val master = mac(Base64.decode(BuildConfig.PAIR_KEY, Base64.DEFAULT))
    private lateinit var cipherKey: SecretKeySpec
    private lateinit var ackMac: Mac
    private val cipher = Cipher.getInstance("AES/GCM/NoPadding")
    private var seq = 0L
    private val bytes = ByteArray(12 + 960 + 16)
    private val header = ByteBuffer.wrap(bytes).apply { put("MIC2".toByteArray()) }
    private val packet = DatagramPacket(bytes, bytes.size)
    @Volatile var lastReply = 0L
    private var lastAck = -1L

    fun find(link: LinkProperties?, known: InetAddress?, cached: String?): InetAddress? {
        val hosts = linkedSetOf<InetAddress>()
        known?.let { hosts.add(it) }
        if (cached != null) runCatching { hosts.add(InetAddress.getByName(cached)) }
        link?.linkAddresses?.filter { it.address is Inet4Address && it.prefixLength in 1..30 }?.forEach {
            val ip = ByteBuffer.wrap(it.address.address).int
            val mask = -1 shl (32 - it.prefixLength)
            hosts.add(InetAddress.getByAddress(ByteBuffer.allocate(4).putInt(ip or mask.inv()).array()))
        }
        hosts.add(InetAddress.getByName("255.255.255.255"))
        val client = ByteArray(16).also { random.nextBytes(it) }
        val head = "HI02".toByteArray() + client
        val hello = head + master.doFinal(head)
        socket.broadcast = true
        for (host in hosts) runCatching { socket.send(DatagramPacket(hello, hello.size, host, PORT)) }
        val until = SystemClock.elapsedRealtime() + 650
        val reply = ByteArray(100)
        while (SystemClock.elapsedRealtime() < until) {
            socket.soTimeout = (until - SystemClock.elapsedRealtime()).toInt().coerceAtLeast(1)
            val replyPacket = DatagramPacket(reply, reply.size)
            try { socket.receive(replyPacket) } catch (_: SocketTimeoutException) { break }
            if (replyPacket.length != 68 || replyPacket.port != PORT ||
                !reply.copyOfRange(0,4).contentEquals("OK02".toByteArray()) ||
                !reply.copyOfRange(4,20).contentEquals(client) ||
                !MessageDigest.isEqual(reply.copyOfRange(36,68),master.doFinal(reply.copyOf(36)))) continue
            val key = master.doFinal("KEY2".toByteArray() + reply.copyOfRange(4,36))
            cipherKey = SecretKeySpec(key, "AES")
            ackMac = mac(key)
            socket.connect(replyPacket.address, PORT)
            socket.soTimeout = 350
            lastReply = SystemClock.elapsedRealtime()
            return replyPacket.address
        }
        return null
    }

    // Session key changes on every handshake. The 12-byte nonce contains a monotonically increasing counter.
    fun send(pcm: ByteArray) {
        header.putLong(4, seq++)
        cipher.init(Cipher.ENCRYPT_MODE, cipherKey, GCMParameterSpec(128,bytes,0,12))
        packet.length = 12 + cipher.doFinal(pcm,0,pcm.size,bytes,12)
        socket.send(packet)
    }

    fun receiveAck() {
        val data = ByteArray(64)
        val reply = DatagramPacket(data, data.size)
        try { socket.receive(reply) } catch (_: SocketTimeoutException) { return }
        if (reply.length != 44 || !data.copyOf(4).contentEquals("ACK2".toByteArray())) return
        if (!MessageDigest.isEqual(data.copyOfRange(12,44),ackMac.doFinal(data.copyOf(12)))) return
        val id = ByteBuffer.wrap(data).getLong(4)
        if (id <= lastAck) return
        lastAck = id
        lastReply = SystemClock.elapsedRealtime()
    }
}

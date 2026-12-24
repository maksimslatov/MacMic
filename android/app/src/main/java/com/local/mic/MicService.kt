package com.local.mic

import android.annotation.SuppressLint
import android.app.*
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.*
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.nsd.NsdManager
import android.net.wifi.WifiManager
import android.os.*
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import java.net.DatagramSocket
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.concurrent.thread
import kotlin.math.abs

class MicService : Service() {
    companion object {
        const val ACT_STOP = "stop"
        private const val CH = "macmic2"
        private const val NID = 1
        @Volatile var running = false
        @Volatile var level = 0f
        @Volatile var status = "Hazır"
        @Volatile var connected = false
    }

    private val ui = Handler(Looper.getMainLooper())
    private val live = AtomicBoolean(false)
    private var worker: Thread? = null
    private var wake: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null

    override fun onCreate() {
        super.onCreate()
        if (Build.VERSION.SDK_INT >= 26) getSystemService(NotificationManager::class.java)
            .createNotificationChannel(NotificationChannel(CH,"MacMic",NotificationManager.IMPORTANCE_LOW))
    }

    @SuppressLint("WakelockTimeout")
    @Suppress("DEPRECATION")
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACT_STOP) {
            stopSelf()
            return START_NOT_STICKY
        }
        if (!live.compareAndSet(false,true)) return START_NOT_STICKY
        try {
            status = "Mac aranıyor…"
            val type = if (Build.VERSION.SDK_INT >= 30) ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE else 0
            ServiceCompat.startForeground(this,NID,notification(status),type)
            running = true
            wake = getSystemService(PowerManager::class.java).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK,"macmic:audio")
            wake?.acquire()
            val mode = if (Build.VERSION.SDK_INT >= 29) WifiManager.WIFI_MODE_FULL_LOW_LATENCY else WifiManager.WIFI_MODE_FULL_HIGH_PERF
            wifiLock = applicationContext.getSystemService(WifiManager::class.java).createWifiLock(mode,"macmic:wifi")
            runCatching { wifiLock?.acquire() }
            worker = thread(name="MacMic PCM") { loop() }
        } catch (e: Exception) {
            Log.e("MacMic","Start",e)
            status = "Başlatılamadı. Mikrofon iznini kontrol edin."
            stopSelf()
        }
        return START_NOT_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null
    override fun onDestroy() {
        live.set(false)
        worker?.interrupt()
        if (wake?.isHeld == true) wake?.release()
        if (wifiLock?.isHeld == true) wifiLock?.release()
        level = 0f
        connected = false
        if (running) status = "Hazır"
        running = false
        stopForeground(STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }

    private fun notification(text: String): Notification {
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        val open = PendingIntent.getActivity(this,0,Intent(this,MainActivity::class.java),flags)
        val stop = PendingIntent.getService(this,1,Intent(this,MicService::class.java).setAction(ACT_STOP),flags)
        return NotificationCompat.Builder(this,CH).setContentTitle("MacMic").setContentText(text)
            .setSmallIcon(android.R.drawable.ic_btn_speak_now).setOngoing(true).setSilent(true)
            .setContentIntent(open).addAction(android.R.drawable.ic_media_pause,"Durdur",stop).build()
    }

    private fun report(text: String, streaming: Boolean = false) {
        ui.post {
            if (live.get() && (status != text || connected != streaming)) {
                status = text
                connected = streaming
                if (!streaming) level = 0f
                runCatching { getSystemService(NotificationManager::class.java).notify(NID,notification(text)) }
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun loop() {
        val cm = getSystemService(ConnectivityManager::class.java)
        val prefs = getSharedPreferences("pair",MODE_PRIVATE)
        val discovery = Discovery(getSystemService(NsdManager::class.java))
        try {
            while (live.get()) {
                try {
                    val wifi = cm.allNetworks.firstOrNull {
                        cm.getNetworkCapabilities(it)?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true
                    }
                    if (wifi == null) {
                        report("Wi-Fi bağlantısı bekleniyor")
                        Thread.sleep(850)
                        continue
                    }
                    report("Mac aranıyor…")
                    DatagramSocket().use { socket ->
                        wifi.bindSocket(socket)
                        val transport = Transport(socket)
                        val peer = transport.find(cm.getLinkProperties(wifi),discovery.resolved,prefs.getString("host",null))
                        if (peer != null && live.get()) {
                            prefs.edit().putString("host",peer.hostAddress).apply()
                            transmit(transport)
                        }
                    }
                } catch (e: Exception) {
                    if (!live.get() || e is InterruptedException) break
                    Log.w("MacMic","Retry",e)
                    report(if (e is IllegalStateException || e is SecurityException) "Mikrofon açılamadı. İzni kontrol edin." else "Yeniden bağlanıyor…")
                    SystemClock.sleep(1100)
                }
            }
        } finally { discovery.close() }
    }

    @SuppressLint("MissingPermission")
    private fun recorder(): AudioRecord {
        val channel = AudioFormat.CHANNEL_IN_MONO
        val encoding = AudioFormat.ENCODING_PCM_16BIT
        val minimum = AudioRecord.getMinBufferSize(48000,channel,encoding)
        check(minimum > 0)
        for (src in listOf(MediaRecorder.AudioSource.VOICE_RECOGNITION,MediaRecorder.AudioSource.MIC)) {
            val rec = runCatching { AudioRecord(src,48000,channel,encoding,maxOf(minimum*2,3840)) }.getOrNull() ?: continue
            if (rec.state == AudioRecord.STATE_INITIALIZED && runCatching {
                    rec.startRecording()
                    rec.recordingState == AudioRecord.RECORDSTATE_RECORDING
                }.getOrDefault(false)) return rec
            rec.release()
        }
        error("AudioRecord")
    }

    private fun transmit(t: Transport) {
        val r = recorder()
        val active = AtomicBoolean(true)
        val listen = thread(name="MacMic ACK") {
            try {
                while (live.get() && active.get()) t.receiveAck()
            } catch (_: Exception) { active.set(false) }
        }
        try {
            android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_AUDIO)
            val frame = ByteArray(960)
            var offset = 0
            var announced = false
            val first = t.lastReply
            while (live.get() && active.get() && SystemClock.elapsedRealtime() - t.lastReply < 1600) {
                val read = r.read(frame,offset,frame.size-offset,AudioRecord.READ_BLOCKING)
                check(read > 0)
                offset += read
                if (offset < frame.size) continue
                offset = 0
                if (!live.get()) break
                t.send(frame)
                if (!announced && t.lastReply > first) {
                    report("Mikrofon açık",true)
                    announced = true
                }
                var peak = 0
                for (i in 0 until frame.size step 2) {
                    val value = (frame[i+1].toInt() shl 8) or (frame[i].toInt() and 255)
                    peak = maxOf(peak,abs(value))
                }
                level = maxOf(peak / 32768f, level*.93f)
            }
        } finally {
            active.set(false)
            runCatching { t.send(ByteArray(0)) }
            runCatching { r.stop() }
            r.release()
            t.socket.close()
            listen.interrupt()
            android.os.Process.setThreadPriority(android.os.Process.THREAD_PRIORITY_DEFAULT)
            report("Mac aranıyor…")
        }
    }
}

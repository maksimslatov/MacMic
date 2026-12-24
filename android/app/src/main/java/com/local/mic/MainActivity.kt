package com.local.mic

import android.Manifest
import android.content.*
import android.content.pm.PackageManager
import android.content.res.ColorStateList
import android.graphics.*
import android.os.*
import android.view.*
import android.widget.*
import androidx.activity.result.contract.ActivityResultContracts
import androidx.appcompat.app.AppCompatActivity
import androidx.core.content.ContextCompat
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import com.google.android.material.button.MaterialButton
import kotlin.math.*

private val mint = Color.rgb(104,237,208)
private val dim = Color.rgb(161,186,187)
private val white = Color.rgb(241,249,248)

class MainActivity : AppCompatActivity() {
    private lateinit var status: TextView
    private lateinit var hint: TextView
    private lateinit var button: MaterialButton
    private lateinit var meter: Meter
    private val handler = Handler(Looper.getMainLooper())
    private var denial = false
    private val request = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        if (hasMic()) startMic() else denial = true
    }
    private fun hasMic() = ContextCompat.checkSelfPermission(this,Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
    private fun dp(n:Int) = (n*resources.displayMetrics.density).roundToInt()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val scroll = ScrollView(this).apply { isFillViewport = true }
        val layout = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setPadding(dp(28),dp(30),dp(28),dp(30))
        }
        fun add(v:View, margin:Int, height:Int=-2) {
            layout.addView(v,LinearLayout.LayoutParams(-1,if (height<0) height else dp(height)).apply { topMargin=dp(margin) })
        }
        fun label(value:String,size:Int,color:Int,margin:Int,bold:Boolean=false) = TextView(this).apply {
            text = value
            textSize = size.toFloat()
            setTextColor(color)
            gravity = Gravity.CENTER
            if (bold) typeface = Typeface.DEFAULT_BOLD
            add(this,margin)
        }
        label("MacMic",33,white,0,true)
        label("WI-FI   /   48 kHz   /   MONO",12,mint,8).letterSpacing=.10f
        add(ImageView(this).apply { setImageResource(R.drawable.ic_mic) },46,106)
        meter = Meter(this)
        add(meter,16,76)
        status = label("Hazır",24,white,14,true)
        hint = label("",16,dim,12).apply { minLines=3; setLineSpacing(dp(3).toFloat(),1f) }
        button = MaterialButton(this).apply {
            textSize = 19f
            isAllCaps = false
            cornerRadius = dp(19)
            insetTop = 0; insetBottom = 0
            setTextColor(Color.rgb(9,29,32))
            setOnClickListener { toggleMicrophone() }
        }
        add(button,30,62)
        label("Şifreli yerel bağlantı",13,dim,18)
        scroll.addView(layout)
        ViewCompat.setOnApplyWindowInsetsListener(scroll) { v,ins ->
            val safe = ins.getInsets(WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout())
            v.setPadding(safe.left,safe.top,safe.right,safe.bottom)
            ins
        }
        setContentView(scroll)
    }

    private fun toggleMicrophone() {
        if (MicService.running) { stopService(Intent(this,MicService::class.java)); return }
        denial = false
        val need = mutableListOf<String>()
        if (!hasMic()) need.add(Manifest.permission.RECORD_AUDIO)
        if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED)
            need.add(Manifest.permission.POST_NOTIFICATIONS)
        if (need.isEmpty()) startMic() else request.launch(need.toTypedArray())
    }
    private fun startMic() {
        ContextCompat.startForegroundService(this,Intent(this,MicService::class.java))
    }
    private val refresh = object:Runnable {
        override fun run() {
            val live = MicService.running
            val message = if (denial && !hasMic()) "Mikrofon izni gerekli" else MicService.status
            if (status.text != message || button.text.isEmpty() || (button.text == "Durdur") != live) {
                status.text = message
                status.setTextColor(if (MicService.connected) mint else white)
                hint.text = when {
                    denial && !hasMic() -> "Ayarlar’dan MacMic için mikrofon iznini açın."
                    MicService.connected -> "Sesiniz Mac’e iletiliyor.\nMac’te giriş olarak BlackHole 2ch seçin."
                    live -> "Aynı Wi-Fi ağına bağlanın.\nMac’te Terminal’e macmic yazın."
                    else -> "Mac’te Terminal’e macmic yazın.\nAynı Wi-Fi ağında Başlat’a dokunun."
                }
                button.text = if (live) "Durdur" else "Başlat"
                button.backgroundTintList = ColorStateList.valueOf(if (live) Color.rgb(255,163,145) else mint)
            }
            meter.update()
            handler.postDelayed(this,if (MicService.connected) 45L else 180L)
        }
    }
    override fun onResume() { super.onResume(); refresh.run() }
    override fun onPause() { handler.removeCallbacks(refresh); super.onPause() }
}

private class Meter(context: Context): View(context) {
    private val bars = FloatArray(39)
    private val pen = Paint(Paint.ANTI_ALIAS_FLAG).apply { strokeCap=Paint.Cap.ROUND }
    fun update() {
        bars.copyInto(bars,0,1,bars.size)
        bars[bars.lastIndex] = if (MicService.connected) sqrt(MicService.level).coerceAtMost(1f) else 0f
        invalidate()
    }
    override fun onDraw(c:Canvas) {
        val d = width / bars.size.toFloat()
        val y = height/2f
        pen.strokeWidth = d*.48f
        pen.color = if (MicService.connected) mint else Color.rgb(56,103,101)
        bars.forEachIndexed { i,v ->
            val x = (i+.5f)*d
            val h = y*.93f*v
            c.drawLine(x,y-h,x,y+h+.5f,pen)
        }
    }
}

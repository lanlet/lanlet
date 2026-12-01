package dev.lanlet.app

import android.app.*
import android.content.Intent
import android.os.*

class HostService : Service() {
    private var wake: PowerManager.WakeLock? = null
    override fun onCreate() {
        super.onCreate()
        val chinese = java.util.Locale.getDefault().language == "zh"
        val manager = getSystemService(NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 26) manager.createNotificationChannel(NotificationChannel("host", "Lanlet 局域网服务", NotificationManager.IMPORTANCE_LOW))
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, "host") else Notification.Builder(this)
        startForeground(19430, builder.setSmallIcon(android.R.drawable.ic_menu_share).setContentTitle(if (chinese) "Lanlet 正在共享应用" else "Lanlet is sharing apps")
            .setContentText(if (chinese) "点按返回 Lanlet" else "Tap to return to Lanlet").setContentIntent(open).setOngoing(true).build())
        wake = (getSystemService(POWER_SERVICE) as PowerManager).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Lanlet:host").apply { acquire() }
    }
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int) = START_NOT_STICKY
    override fun onBind(intent: Intent?) = null
    override fun onDestroy() { wake?.let { if(it.isHeld) it.release() }; super.onDestroy() }
}

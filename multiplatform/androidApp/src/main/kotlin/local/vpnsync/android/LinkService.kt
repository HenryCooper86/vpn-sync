package local.vpnsync.android

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.util.Log

/** The phone started, or this app was updated. */
class StartReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == Intent.ACTION_BOOT_COMPLETED || intent.action == Intent.ACTION_MY_PACKAGE_REPLACED) Phone.resume(context)
    }
}

/**
 * In the foreground while the phone is to be connected, whether the app is open or not: Android doesn't end it for memory or
 * when it's swiped away, and when it had to, it starts it again, which connects again.
 */
class LinkService : Service() {
    override fun onBind(intent: Intent?) = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val d = Phone.device(this)
        getSystemService(NotificationManager::class.java)
            .createNotificationChannel(NotificationChannel(CHANNEL, "VPN Sync", NotificationManager.IMPORTANCE_LOW))
        show()
        coming = false; running = this
        // (intent null: Android ended the app and starts it again)
        if (intent == null) Phone.resume(this)
        if (!d.on) { running = null; stopSelf(); return START_NOT_STICKY }
        return START_STICKY
    }

    override fun onDestroy() {
        super.onDestroy()
        if (running === this) running = null
    }

    private fun show() {
        val n = Notification.Builder(this, CHANNEL).setSmallIcon(R.drawable.ic_connection).setContentTitle("VPN Sync")
            .setContentIntent(PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE))
            .setOngoing(true).build()
        try {
            if (Build.VERSION.SDK_INT >= 34) startForeground(1, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SYSTEM_EXEMPTED) else startForeground(1, n)
        } catch (e: Exception) { Log.w(MainActivity.TAG, "not in the foreground: ${e.javaClass.simpleName}") }
    }

    companion object {
        private const val CHANNEL = "connection"

        /** The service, once it is in the foreground. */
        private var running: LinkService? = null
        /** It was asked for and isn't there yet. Stopped before it's in the foreground, Android would end the app: it sees for itself then whether it's still wanted. */
        private var coming = false

        fun keep(app: Context, yes: Boolean) {
            if (!yes) { if (!coming) { running?.stopSelf(); running = null }; return }
            if (running != null || coming) return
            coming = true
            try { app.startForegroundService(Intent(app, LinkService::class.java)) }
            catch (e: Exception) { coming = false; Log.w(MainActivity.TAG, "the service: ${e.javaClass.simpleName}") }       // (the connection itself doesn't need it)
        }
    }
}

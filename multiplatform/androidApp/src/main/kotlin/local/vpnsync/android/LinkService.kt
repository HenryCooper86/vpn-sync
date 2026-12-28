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
import android.graphics.drawable.Icon
import android.os.Build
import android.util.Log
import androidx.compose.runtime.snapshotFlow
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import local.vpnsync.link.LinkNotice
import local.vpnsync.link.phoneNotice
import local.vpnsync.tr

/** The phone started, or this app was updated. */
class StartReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == Intent.ACTION_BOOT_COMPLETED || intent.action == Intent.ACTION_MY_PACKAGE_REPLACED) Phone.resume(context)
    }
}

/**
 * In the foreground while the phone is to be connected, whether the app is open or not: Android doesn't end it for memory or
 * when it's swiped away, and when it had to, it starts it again, which connects again. Its notification says how the
 * connection is and has Disconnect.
 */
class LinkService : Service() {
    private var saying: Job? = null

    override fun onBind(intent: Intent?) = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val d = Phone.device(this)
        if (intent?.action == DISCONNECT) d.disconnect()
        getSystemService(NotificationManager::class.java)
            .createNotificationChannel(NotificationChannel(CHANNEL, tr("Connection"), NotificationManager.IMPORTANCE_LOW).apply { setShowBadge(false) })
        show(d.phoneNotice())
        coming = false; running = this
        // (intent null: Android ended the app and starts it again)
        if (intent == null) Phone.resume(this)
        if (!d.on) { running = null; stopSelf(); return START_NOT_STICKY }
        if (saying == null) saying = Phone.scope.launch {
            Phone.words(this@LinkService)
            snapshotFlow { d.phoneNotice() to d.keptOn }.collect { (says, _) -> if (says != null) show(says) }
        }
        return START_STICKY
    }

    override fun onDestroy() {
        super.onDestroy()
        saying?.cancel()
        if (running === this) running = null
    }

    private fun show(says: LinkNotice?) {
        val n = Notification.Builder(this, CHANNEL).setSmallIcon(R.drawable.ic_connection)
            .setContentTitle(says?.title ?: "VPN Sync").setContentText(says?.text)
            .setStyle(says?.text?.let { Notification.BigTextStyle().bigText(it) })
            .setContentIntent(PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE))
            .setCategory(Notification.CATEGORY_SERVICE).setOngoing(true).setOnlyAlertOnce(true).setShowWhen(false)
            .apply { if (Build.VERSION.SDK_INT >= 31) setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE) }
            // (not with Always-on VPN: Android would only bring it back)
            .apply { if (!Phone.device(this@LinkService).keptOn) addAction(disconnectAction()) }
            .build()
        try {
            if (Build.VERSION.SDK_INT >= 34) startForeground(1, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SYSTEM_EXEMPTED) else startForeground(1, n)
        } catch (e: Exception) { Log.w(MainActivity.TAG, "not in the foreground: ${e.javaClass.simpleName}") }
    }

    private fun disconnectAction(): Notification.Action = Notification.Action.Builder(Icon.createWithResource(this, R.drawable.ic_connection), tr("Disconnect"),
        PendingIntent.getService(this, 0, Intent(this, LinkService::class.java).setAction(DISCONNECT), PendingIntent.FLAG_IMMUTABLE))
        // (on a locked phone Android asks for its lock first, as for the tile)
        .apply { if (Build.VERSION.SDK_INT >= 31) setAuthenticationRequired(true) }.build()

    companion object {
        private const val CHANNEL = "connection"
        private const val DISCONNECT = "local.vpnsync.android.DISCONNECT"

        /** The service, once it is in the foreground. */
        private var running: LinkService? = null
        /** It was asked for and isn't there yet. Stopped before it's in the foreground, Android would end the app: it sees for itself then whether it's still wanted. */
        private var coming = false

        /** The notification once more, now that Android may show it. */
        fun sayAgain() { running?.let { it.show(Phone.device(it).phoneNotice()) } }

        fun keep(app: Context, yes: Boolean) {
            if (!yes) { if (!coming) { running?.stopSelf(); running = null }; return }
            if (running != null || coming) return
            coming = true
            try { app.startForegroundService(Intent(app, LinkService::class.java)) }
            catch (e: Exception) { coming = false; Log.w(MainActivity.TAG, "the service: ${e.javaClass.simpleName}") }       // (the connection itself doesn't need it)
        }
    }
}

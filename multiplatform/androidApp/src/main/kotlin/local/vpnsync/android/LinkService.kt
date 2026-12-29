package local.vpnsync.android

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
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
        val front = show(d.phoneNotice() ?: Phone.away(this).notice())
        coming = false; running = this
        // (refused: only when Android started it again by itself; [start] doesn't ask where it would be)
        if (!front) { running = null; stopSelf(); return START_NOT_STICKY }
        // (intent null: Android ended the app and starts it again)
        if (intent == null) Phone.resume(this)
        val away = Phone.away(this)
        if (!d.on && !away.enabled) { running = null; stopSelf(); return START_NOT_STICKY }
        Phone.lookAgain(this)
        if (saying == null) saying = Phone.scope.launch {
            Phone.words(this@LinkService)
            // (and whether Disconnect belongs under it)
            snapshotFlow { Triple(d.phoneNotice() ?: Phone.away(this@LinkService).notice(), d.on, d.keptOn) }.collect { (says, _, _) ->
                // (refused from now on, the notification can't be changed any more: it goes, with the service, and doesn't
                // stay saying what was. What brings the permission back starts the service anew)
                if (says != null && !show(says)) { running = null; saying = null; stopSelf() }
            }
        }
        return START_STICKY
    }

    override fun onDestroy() {
        super.onDestroy()
        saying?.cancel()
        if (running === this) running = null
    }

    /** Says it, and says whether the service is in the foreground with it. */
    private fun show(says: LinkNotice?): Boolean {
        val n = Notification.Builder(this, CHANNEL).setSmallIcon(R.drawable.ic_connection)
            .setContentTitle(says?.title ?: "VPN Sync").setContentText(says?.text)
            .setStyle(says?.text?.let { Notification.BigTextStyle().bigText(it) })
            .setContentIntent(PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE))
            .setCategory(Notification.CATEGORY_SERVICE).setOngoing(true).setOnlyAlertOnce(true).setShowWhen(false)
            .apply { if (Build.VERSION.SDK_INT >= 31) setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE) }
            // (not with Always-on VPN: Android would only bring it back)
            .apply { Phone.device(this@LinkService).let { if (it.on && !it.keptOn) addAction(disconnectAction()) } }
            .build()
        val exempted = if (Build.VERSION.SDK_INT >= 34) ServiceInfo.FOREGROUND_SERVICE_TYPE_SYSTEM_EXEMPTED else 0
        // "location" as well while the Wi-Fi's name is wanted: Android gives it to a service of that type begun from the
        // open app. Begun otherwise (after the phone's start) it's refused, and the service goes on without.
        if (Build.VERSION.SDK_INT >= 29 && Phone.away(this).enabled && checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED) {
            try { startForeground(1, n, exempted or ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION); return true }
            catch (e: Exception) { Log.w(MainActivity.TAG, "without the location: ${e.javaClass.simpleName}") }
        }
        try {
            if (Build.VERSION.SDK_INT >= 29) startForeground(1, n, exempted) else startForeground(1, n)
            return true
        } catch (e: Exception) { Log.w(MainActivity.TAG, "not in the foreground: ${e.javaClass.simpleName}"); return false }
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

        /**
         * Started once more while the app is in front, whether it runs or not: what Android allows a service goes by where
         * it was last started from.
         */
        fun again(app: Context) = start(app)

        /** The notification once more, now that Android may show it. */
        fun sayAgain() { running?.let { it.show(Phone.device(it).phoneNotice()) } }

        fun keep(app: Context, yes: Boolean) {
            if (!yes) { if (!coming) { running?.stopSelf(); running = null }; return }
            if (running == null && !coming) start(app)
        }

        private fun start(app: Context) {
            // (a service that can't come to the foreground ends the app: see [Phone.mayBeVpn]. Connected, it's allowed)
            if (!Phone.mayBeVpn(app)) return
            coming = true
            try { app.startForegroundService(Intent(app, LinkService::class.java)) }
            catch (e: Exception) { coming = false; Log.w(MainActivity.TAG, "the service: ${e.javaClass.simpleName}") }       // (the connection itself doesn't need it)
        }
    }
}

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
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.graphics.drawable.Icon
import android.os.Build
import android.os.PowerManager
import android.text.format.DateFormat
import android.util.Log
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import java.text.SimpleDateFormat
import java.util.Date
import kotlin.coroutines.coroutineContext
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.job
import kotlinx.coroutines.launch
import local.vpnsync.link.LinkNotice
import local.vpnsync.link.LinkState
import local.vpnsync.link.ThisDevice
import local.vpnsync.link.phoneNotice
import local.vpnsync.model.formatLocale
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
 * connection is and has Disconnect; connected, also for how long, and how much has gone each way.
 */
class LinkService : Service() {
    private var saying: Job? = null
    /** Whether the screen is on: nobody sees the figures while it's off. */
    private var lit by mutableStateOf(true)
    private val screen = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) { lit = intent.action == Intent.ACTION_SCREEN_ON }
    }

    override fun onBind(intent: Intent?) = null

    override fun onCreate() {
        super.onCreate()
        lit = getSystemService(PowerManager::class.java).isInteractive
        // (only the system sends these, so there's no saying who else may)
        registerReceiver(screen, IntentFilter(Intent.ACTION_SCREEN_ON).apply { addAction(Intent.ACTION_SCREEN_OFF) })
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val d = Phone.device(this)
        if (intent?.action == DISCONNECT) d.disconnect()
        getSystemService(NotificationManager::class.java)
            .createNotificationChannel(NotificationChannel(CHANNEL, tr("Connection"), NotificationManager.IMPORTANCE_LOW).apply { setShowBadge(false) })
        val front = show(says(d))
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
            val all = coroutineContext.job
            var said: Any? = null
            // (and whether Disconnect belongs under it. The figures aren't news: they are seen to below)
            snapshotFlow { Triple(d.phoneNotice(figures = false) ?: Phone.away(this@LinkService).notice(), d.on, d.keptOn) to lit }.collectLatest { (news, on) ->
                if (news != said) {
                    said = news
                    val says = says(d)
                    // (refused from now on, the notification can't be changed any more: it goes, with the service, and doesn't
                    // stay saying what was. What brings the permission back starts the service anew)
                    if (says != null && !show(says)) { running = null; saying = null; stopSelf(); all.cancel(); return@collectLatest }
                }
                // (the screen going off is no news; coming on, the figures are fetched up at once)
                else if (on) figures(d)
                while (on && d.link == LinkState.Connected) { delay(FIGURES_MS); figures(d) }
            }
        }
        return START_STICKY
    }

    override fun onDestroy() {
        super.onDestroy()
        unregisterReceiver(screen)
        saying?.cancel()
        if (running === this) running = null
    }

    private fun says(d: ThisDevice): LinkNotice? = d.phoneNotice(clock = ::clock) ?: Phone.away(this).notice()

    /** A time of day in the app's language, with the phone's own choice of 12 or 24 hours. */
    private fun clock(at: Long): String =
        SimpleDateFormat(DateFormat.getBestDateTimePattern(formatLocale, if (DateFormat.is24HourFormat(this)) "Hm" else "hm"), formatLocale).format(Date(at))

    /**
     * New figures for the notification that is up. Not through [show]: that asks for the service's types anew, and behind the
     * app Android could refuse "location" and so end the Wi-Fi's name. One that was swiped away stays away until there's news.
     */
    private fun figures(d: ThisDevice) {
        val notifications = getSystemService(NotificationManager::class.java)
        if (notifications.activeNotifications.none { it.id == ID }) return
        says(d)?.let { notifications.notify(ID, notification(it)) }
    }

    private fun notification(says: LinkNotice?): Notification = Notification.Builder(this, CHANNEL).setSmallIcon(R.drawable.ic_connection)
        .setContentTitle(says?.title ?: "VPN Sync").setContentText(says?.text)
        .setStyle((says?.more ?: says?.text)?.let { Notification.BigTextStyle().bigText(it) })
        .setContentIntent(PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE))
        .setCategory(Notification.CATEGORY_SERVICE).setOngoing(true).setOnlyAlertOnce(true)
        // (the time connected, which Android counts up by itself)
        .apply { val since = says?.since; if (since != null) setWhen(since).setUsesChronometer(true).setShowWhen(true) else setShowWhen(false) }
        .apply { if (Build.VERSION.SDK_INT >= 31) setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE) }
        // (not with Always-on VPN: Android would only bring it back)
        .apply { Phone.device(this@LinkService).let { if (it.on && !it.keptOn) addAction(disconnectAction()) } }
        .build()

    /** Says it, and says whether the service is in the foreground with it. */
    private fun show(says: LinkNotice?): Boolean {
        val n = notification(says)
        val exempted = if (Build.VERSION.SDK_INT >= 34) ServiceInfo.FOREGROUND_SERVICE_TYPE_SYSTEM_EXEMPTED else 0
        // "location" as well while the Wi-Fi's name is wanted: Android gives it to a service of that type begun from the
        // open app. Begun otherwise (after the phone's start) it's refused, and the service goes on without.
        if (Build.VERSION.SDK_INT >= 29 && Phone.away(this).enabled && checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED) {
            try { startForeground(ID, n, exempted or ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION); return true }
            catch (e: Exception) { Log.w(MainActivity.TAG, "without the location: ${e.javaClass.simpleName}") }
        }
        try {
            if (Build.VERSION.SDK_INT >= 29) startForeground(ID, n, exempted) else startForeground(ID, n)
            return true
        } catch (e: Exception) { Log.w(MainActivity.TAG, "not in the foreground: ${e.javaClass.simpleName}"); return false }
    }

    private fun disconnectAction(): Notification.Action = Notification.Action.Builder(Icon.createWithResource(this, R.drawable.ic_connection), tr("Disconnect"),
        PendingIntent.getService(this, 0, Intent(this, LinkService::class.java).setAction(DISCONNECT), PendingIntent.FLAG_IMMUTABLE))
        // (on a locked phone Android asks for its lock first, as for the tile)
        .apply { if (Build.VERSION.SDK_INT >= 31) setAuthenticationRequired(true) }.build()

    companion object {
        private const val CHANNEL = "connection"
        private const val ID = 1
        /** How often new figures are put into the notification, while the screen is on. */
        private const val FIGURES_MS = 2_000L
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
        fun sayAgain() { running?.let { it.show(Phone.device(it).phoneNotice(clock = it::clock)) } }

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

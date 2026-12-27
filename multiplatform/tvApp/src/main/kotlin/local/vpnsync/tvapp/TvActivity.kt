package local.vpnsync.tvapp

import local.vpnsync.platform.MemoryPrefs
import android.view.WindowManager.LayoutParams
import androidx.compose.runtime.LaunchedEffect
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.os.Bundle
import android.os.Process
import android.provider.Settings
import android.util.Log
import androidx.activity.compose.setContent
import androidx.compose.runtime.mutableStateOf
import androidx.fragment.app.FragmentActivity
import androidx.lifecycle.lifecycleScope
import java.net.InetAddress
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import local.vpnsync.Strings
import local.vpnsync.platform.AndroidPlatform
import local.vpnsync.platform.MemorySecrets
import local.vpnsync.platform.Platforms
import local.vpnsync.store.Store
import local.vpnsync.tv.TvAddress
import local.vpnsync.tv.TvModel
import local.vpnsync.tv.TvPin
import local.vpnsync.tv.TvServers
import local.vpnsync.tv.TvUpdate
import local.vpnsync.ui.tv.TvApp

/** The app's one model: the activity comes and goes, the connection stays. Made on the main thread, by whatever is first. */
object Tv {
    private var made: TvModel? = null
    lateinit var platform: AndroidPlatform private set
    lateinit var update: TvUpdate private set
    lateinit var servers: TvServers private set
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    /** The made-up servers, for pictures and tests: debug builds, `--ez demo true`. Their PIN is 042042. */
    var demo = false
        // (Android's word that the TV has started comes before the activity, and has made one with the real ones)
        set(on) { if (on != field && made != null) { servers.store.end(); made = null }; field = on }

    fun model(context: Context): TvModel = made ?: run {
        val app = context.applicationContext
        platform = AndroidPlatform(app, kind = "android-tv").also { Platforms.current = it }
        update = TvUpdate(platform.prefs, platform.selfUpdate, platform.cacheDir, appVersion(app), scope)
        Strings.systemIsChinese = platform.systemIsChinese
        // (without a version it doesn't look for new ones: that is [update]'s)
        val store = Store(demo = demo, platform = platform, appVersion = { "" })
        store.vpnOn = { made?.on == true }
        servers = TvServers(store, if (demo) TvPin(MemorySecrets()).apply { set("042042") } else TvPin(platform.secrets), { made?.takeIf { it.on }?.chosen })
        TvModel(if (demo) MemoryPrefs() else platform.prefs, if (demo) MemorySecrets() else platform.secrets, WireGuardTunnel(app, platform.bridge), scope, { homeAddress(app) },
            otherVpn = { otherVpn(app) }, takeServers = { servers.take(it) },
            keepAlive = { ConnectionService.keep(app, it) }).also { made = it }
    }

    /**
     * Connects again if it was connected. Whether the TV itself has started since then is what Android's count of its starts
     * says: BOOT_COMPLETED also comes when nothing has started (an app that was stopped and is opened again), and the app may
     * be opened before it comes.
     */
    fun resume(context: Context) {
        val m = model(context)
        val count = Settings.Global.getInt(context.contentResolver, Settings.Global.BOOT_COUNT, -1).toString()
        val before = platform.prefs.string(BOOT)
        if (before != count) platform.prefs.setString(BOOT, count)
        // (null: this version's first run, right after the update from one that didn't keep it)
        val started = before != null && before != count
        m.resume(tvStarted = started)
    }
    private const val BOOT = "tv.boot"

    private fun appVersion(app: Context): String =
        try { app.packageManager.getPackageInfo(app.packageName, 0).versionName.orEmpty() } catch (_: PackageManager.NameNotFoundException) { "" }

    /** This TV's address on the home network, also while the VPN is up. */
    private fun homeAddress(app: Context): InetAddress? {
        val cm = app.getSystemService(ConnectivityManager::class.java) ?: return null
        @Suppress("DEPRECATION")
        return cm.allNetworks.filter { n -> cm.getNetworkCapabilities(n)?.let { !it.hasTransport(NetworkCapabilities.TRANSPORT_VPN) && !it.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) } == true }
            .firstNotNullOfOrNull { n -> cm.getLinkProperties(n)?.linkAddresses?.map { it.address }?.firstOrNull { TvAddress.isHome(it) } }
    }

    /** (Android says whose VPN it is only to that app itself; before Android 11 to none, so ours counts there while it's wanted) */
    private fun otherVpn(app: Context): Boolean {
        val cm = app.getSystemService(ConnectivityManager::class.java) ?: return false
        @Suppress("DEPRECATION")
        return cm.allNetworks.mapNotNull { cm.getNetworkCapabilities(it) }.any {
            it.hasTransport(NetworkCapabilities.TRANSPORT_VPN) && if (Build.VERSION.SDK_INT >= 30) it.ownerUid != Process.myUid() else made?.on != true
        }
    }

    private var stringsLoaded = false
    suspend fun words() { if (!stringsLoaded) { Strings.load(); stringsLoaded = true } }
}

class TvActivity : FragmentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0 && intent.getBooleanExtra("demo", false)) Tv.demo = true
        val m = Tv.model(this)
        Tv.platform.bridge.attach(this)
        // (Android makes this anew when the TV's language changes, while the connection keeps the app)
        Strings.systemIsChinese = resources.configuration.locales[0].language == "zh"
        val ready = mutableStateOf(false)
        lifecycleScope.launch { Tv.words(); ready.value = true }
        setContent {
            // while everything is open a private key may be on the screen, as a code: in no screenshot, recording or list of recent apps
            val secret = Tv.servers.unlocked && !Tv.demo
            LaunchedEffect(secret) { if (secret) window.addFlags(LayoutParams.FLAG_SECURE) else window.clearFlags(LayoutParams.FLAG_SECURE) }
            if (ready.value) TvApp(m, Tv.update, Tv.servers)
        }
        Tv.resume(this)
    }

    override fun onStart() {
        super.onStart()
        Tv.servers.shown(true)
        Tv.update.check()
    }

    override fun onStop() {
        super.onStop()
        // (the code is good only while it's on the screen)
        if (!isChangingConfigurations) { Tv.model(this).stopAdding(); Tv.servers.shown(false) }
    }
}

/** The TV started, or this app was updated. */
class StartReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == Intent.ACTION_BOOT_COMPLETED || intent.action == Intent.ACTION_MY_PACKAGE_REPLACED) Tv.resume(context)
    }
}

/**
 * In the foreground while the TV is to be connected: Android doesn't end the app for memory, and when it had to, it starts
 * it again, which connects again.
 */
class ConnectionService : Service() {
    override fun onBind(intent: Intent?) = null
    override fun onCreate() { super.onCreate(); running = this }
    override fun onDestroy() { super.onDestroy(); if (running === this) running = null }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val nm = getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(CHANNEL, "VPN Sync", NotificationManager.IMPORTANCE_LOW))
        val open = PendingIntent.getActivity(this, 0, Intent(this, TvActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        val n = Notification.Builder(this, CHANNEL).setSmallIcon(R.drawable.ic_connection).setContentTitle("VPN Sync")
            .setContentIntent(open).setOngoing(true).build()
        try {
            if (Build.VERSION.SDK_INT >= 34) startForeground(1, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SYSTEM_EXEMPTED) else startForeground(1, n)
        } catch (e: Exception) { Log.w(TAG, "not in the foreground: ${e.javaClass.simpleName}") }
        // (intent null: Android ended the app and starts it again)
        val m = Tv.model(this)
        if (intent == null) Tv.resume(this)
        if (!m.on) { stopSelf(); return START_NOT_STICKY }
        return START_STICKY
    }

    companion object {
        private const val CHANNEL = "connection"
        const val TAG = "VPNSyncTV"

        private var running: ConnectionService? = null

        fun keep(app: Context, yes: Boolean) {
            // (one that was asked for and isn't there yet must come to the foreground first, else Android ends the app:
            // it sees for itself then that it isn't wanted any more)
            if (!yes) { running?.stopSelf(); return }
            try { app.startForegroundService(Intent(app, ConnectionService::class.java)) }
            catch (e: Exception) { Log.w(TAG, "the service: ${e.javaClass.simpleName}") }       // (the connection itself doesn't need it)
        }
    }
}

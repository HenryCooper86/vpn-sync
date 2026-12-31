package local.vpnsync.android

import android.app.AppOpsManager
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Process
import android.provider.Settings
import androidx.compose.runtime.snapshots.Snapshot
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.launch
import local.vpnsync.link.AndroidAwayAccess
import local.vpnsync.link.AndroidNets
import local.vpnsync.link.AndroidTunnel
import local.vpnsync.link.Away
import local.vpnsync.ui.link.AwayRow
import kotlinx.coroutines.flow.drop
import androidx.compose.runtime.snapshotFlow
import local.vpnsync.Strings
import local.vpnsync.link.AndroidApps
import local.vpnsync.link.AppChoice
import local.vpnsync.link.ThisDevice
import local.vpnsync.link.startedSince
import local.vpnsync.model.rateUnit
import local.vpnsync.platform.AndroidPlatform
import local.vpnsync.platform.Platforms
import local.vpnsync.ui.link.AppsRow
import local.vpnsync.ui.link.BlockRow
import local.vpnsync.ui.link.thisDeviceRows

/**
 * What the process has one of, made on the main thread by whatever is first: the activity, the phone's start, the service
 * or the tile. The activity comes and goes and the app lock covers it; the phone's own connection stays, and comes back,
 * without either. The buttons on the card are under the lock like the rest of the app; the notification and the tile are
 * the phone's, under its own lock ([LinkService], [LinkTile]).
 */
object Phone {
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private var made: ThisDevice? = null
    private var awayMade: Away? = null
    private var nets: AndroidNets? = null

    fun platform(context: Context): AndroidPlatform =
        (if (Platforms.isSet) Platforms.current as? AndroidPlatform else null)
            ?: AndroidPlatform(context.applicationContext).also { Platforms.current = it }

    /** This phone as a device of the person's servers, and its connection. */
    fun device(context: Context): ThisDevice = made ?: run {
        val app = context.applicationContext
        val p = platform(app)
        val choice = AppChoice(p.prefs)
        val apps = AndroidApps(app)
        val settings = { runCatching { app.startActivity(Intent(Settings.ACTION_VPN_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }; Unit }
        val tunnel = AndroidTunnel(app, p.bridge)
        // (watching for the Wi-Fi it keeps the app alive as a connection does)
        val d = ThisDevice(p.prefs, p.secrets, tunnel, scope, keepAlive = { LinkService.keep(app, it || awayMade?.enabled == true) }, options = choice::options, io = Dispatchers.IO)
        lateinit var watch: AndroidNets
        val away = Away(p.prefs, { d }, allowed = { mayBeVpn(app) }, anotherVpn = { watch.vpnUp() })
        watch = AndroidNets(app) { away.seen(it) }
        made = d; awayMade = away; nets = watch
        val access = AndroidAwayAccess(app, p.bridge, tunnel)
        thisDeviceRows = listOf(
            { _, _ -> AwayRow(away, access) },
            { t, _ -> AppsRow(t, choice, apps) },
            { t, _ -> BlockRow(t, choice, apps, settings) },
        )
        d.whenStopped = { away.enable(false) }
        d.warning = away::warning
        // (switched on or off: watch or not; and when the connection is there or gone, look again)
        scope.launch { snapshotFlow { away.enabled }.drop(1).collect { watching(app, it) } }
        scope.launch { snapshotFlow { d.link }.collect { away.look() } }
        d
    }

    /**
     * Whether Android still lets this app be a VPN: not after the person had it forgotten in Android's VPN settings. Asked
     * of the app-op: [android.net.VpnService.prepare] would take the VPN from another app. Without it Android 14 and later
     * refuse the service its place in the foreground, and end the app for that.
     */
    fun mayBeVpn(context: Context): Boolean = try {
        val ops = context.getSystemService(AppOpsManager::class.java)
        @Suppress("DEPRECATION")
        val mode = if (Build.VERSION.SDK_INT >= 29) ops.unsafeCheckOpNoThrow(ACTIVATE_VPN, Process.myUid(), context.packageName)
            else ops.checkOpNoThrow(ACTIVATE_VPN, Process.myUid(), context.packageName)
        mode == AppOpsManager.MODE_ALLOWED
    } catch (_: Exception) { true }
    private const val ACTIVATE_VPN = "android:activate_vpn"

    fun away(context: Context): Away { device(context); return awayMade!! }

    /** The switch Connect away from Wi-Fi you trust: the service stays while it's on, and the networks are watched. */
    private fun watching(app: Context, yes: Boolean) {
        val d = device(app)
        if (yes) { LinkService.again(app); nets?.start() }
        else { nets?.stop(); LinkService.keep(app, d.on) }
    }

    /**
     * Asks Android anew which Wi-Fi this is, when that is wanted: it gives the name according to what the app is just then
     * (in front, or with a service of the type "location").
     */
    fun lookAgain(context: Context) { if (away(context).enabled) nets?.start() }

    /** Connects again if it was connected, and says whether the phone itself has started since then. */
    fun resume(context: Context) {
        again(context)
        if (away(context).enabled) { LinkService.keep(context.applicationContext, true); lookAgain(context) }
    }
    private const val BOOT = "this.boot"

    private fun again(context: Context) =
        device(context).connectAgain(started = startedSince(platform(context).prefs, BOOT, Settings.Global.getInt(context.contentResolver, Settings.Global.BOOT_COUNT, -1)))

    /** Android's Always-on VPN wants it up. First as what it was, if it was up: with the phone started anew, and not to connect then, this is a first connection. */
    fun systemAsks(context: Context) { again(context); device(context).systemAsks() }

    /** The words are there. Nothing is drawn or said before (a few milliseconds, once for the process). */
    var worded = false; private set

    /** Loads the words, in the language chosen in the app's settings: a [local.vpnsync.store.Store] sets that, and without a screen there's none. */
    suspend fun words(context: Context) {
        if (worded) return
        val p = platform(context)
        Strings.systemIsChinese = p.systemIsChinese
        Strings.language = Strings.Language.entries.firstOrNull { it.name == p.prefs.string("language") } ?: Strings.language
        Strings.load()
        // (and MB/s or Mbit/s, for the notification's speeds)
        rateUnit = p.prefs.string("rateUnit") ?: rateUnit
        worded = true
    }

    /**
     * The model's state is Compose's, and what changes in it is only told to those who watch it (snapshotFlow) when somebody
     * sends it out. A screen does that; after the phone's start there's none.
     */
    init {
        val changed = Channel<Unit>(Channel.CONFLATED)
        scope.launch { for (x in changed) Snapshot.sendApplyNotifications() }
        Snapshot.registerGlobalWriteObserver { changed.trySend(Unit) }
    }
}

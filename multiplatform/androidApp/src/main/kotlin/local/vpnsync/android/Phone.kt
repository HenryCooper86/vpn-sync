package local.vpnsync.android

import android.content.Context
import android.provider.Settings
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import local.vpnsync.Strings
import local.vpnsync.link.ThisDevice
import local.vpnsync.link.WireGuardTunnel
import local.vpnsync.link.startedSince
import local.vpnsync.platform.AndroidPlatform
import local.vpnsync.platform.Platforms

/**
 * What the process has one of, made on the main thread by whatever is first: the activity, the phone's start or the
 * service. The activity comes and goes and the app lock covers it; the phone's own connection stays, and comes back,
 * without either. The buttons on the card are under the lock like the rest of the app.
 */
object Phone {
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private var made: ThisDevice? = null

    fun platform(context: Context): AndroidPlatform =
        (if (Platforms.isSet) Platforms.current as? AndroidPlatform else null)
            ?: AndroidPlatform(context.applicationContext).also { Platforms.current = it }

    /** This phone as a device of the person's servers, and its connection. */
    fun device(context: Context): ThisDevice = made ?: run {
        val app = context.applicationContext
        val p = platform(app)
        ThisDevice(p.prefs, p.secrets, WireGuardTunnel(app, p.bridge), scope, keepAlive = { LinkService.keep(app, it) }, io = Dispatchers.IO).also { made = it }
    }

    /** Connects again if it was connected, and says whether the phone itself has started since then. */
    fun resume(context: Context) {
        val d = device(context)
        d.connectAgain(started = startedSince(platform(context).prefs, BOOT, Settings.Global.getInt(context.contentResolver, Settings.Global.BOOT_COUNT, -1)))
    }
    private const val BOOT = "this.boot"

    /** The words are there. Nothing is drawn or said before (a few milliseconds, once for the process). */
    var worded = false; private set

    /** Loads the words, in the language chosen in the app's settings: a [local.vpnsync.store.Store] sets that, and without a screen there's none. */
    suspend fun words(context: Context) {
        if (worded) return
        val p = platform(context)
        Strings.systemIsChinese = p.systemIsChinese
        Strings.language = Strings.Language.entries.firstOrNull { it.name == p.prefs.string("language") } ?: Strings.language
        Strings.load()
        worded = true
    }
}

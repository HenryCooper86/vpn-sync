package local.vpnsync.android

import android.Manifest
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.util.Log
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.mutableStateOf
import androidx.core.content.IntentCompat
import androidx.fragment.app.FragmentActivity
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import local.vpnsync.Strings
import local.vpnsync.platform.Platforms
import local.vpnsync.store.Store
import local.vpnsync.ui.App
import local.vpnsync.ui.AppStore
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities

/** The app's one activity. A FragmentActivity for the unlock prompt (BiometricPrompt). */
class MainActivity : FragmentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val platform = Phone.platform(this)
        Strings.systemIsChinese = platform.systemIsChinese
        local.vpnsync.platform.AppInfo.version = runCatching { packageManager.getPackageInfo(packageName, 0).versionName }.getOrNull().orEmpty()
        platform.bridge.attach(this)

        // nothing is drawn until the words are there (a few milliseconds, once for the process)
        val ready = mutableStateOf(Phone.worded)
        if (!ready.value) lifecycleScope.launch { Phone.words(this@MainActivity); ready.value = true }
        // the made-up demo servers, for pictures and tests: debug builds, `--ez demo true`
        AppStore.vpnOn = { vpnOn() }
        val device = Phone.device(this)
        AppStore.thisDevice = device
        val store = AppStore.get(demo = debuggable && intent.getBooleanExtra("demo", false))
        // (and its language, for the pictures: `--es language Chinese`; the demo's settings are its own)
        if (store.demo) intent.getStringExtra("language")?.let { l -> Strings.Language.entries.firstOrNull { it.name == l }?.let { store.language = it } }
        setContent {
            if (ready.value) App(AppStore.get())       // (read here: a swap to the sample's store redraws)
            // (once it's to be connected, which is after Android's own question about the VPN; not in front of the lock)
            val first = device.on && !AppStore.get().locked
            LaunchedEffect(first) { if (first) askForNotifications() }
        }
        watchNetwork()
        if (!store.demo) Phone.resume(this)

        if (savedInstanceState == null) {
            receive(intent)
            if (debuggable && intent.getBooleanExtra("selfTest", false)) {
                // (in a scope of the process's, as the app's own work is: it outlives this activity being made again)
                SelfTest.scope.launch { SelfTest.run(applicationContext, platform, intent.getStringExtra("ask")) }
            }
        }
    }

    override fun onResume() {
        super.onResume()
        AppStore.get().becameActive()
        // (with the app in front Android lets it see which Wi-Fi this is, and its service from now on too)
        if (!AppStore.get().demo && Phone.away(this).enabled) { LinkService.again(applicationContext); Phone.lookAgain(this) }
        hideFromRecents()
        Phone.platform(this).clearExpiredClip()
    }

    override fun onPause() {
        super.onPause()
        hideFromRecents()
    }

    /**
     * With the app lock on, the recents screen doesn't get a picture of the app (a QR code, a passphrase): Android
     * takes it as the app leaves, before the lock is up. (The iPhone covers its window the same way.) Android 13 and
     * later have a switch for just that; before, FLAG_SECURE, which also stops screenshots, so only while locking.
     */
    private fun hideFromRecents() {
        val s = AppStore.get()
        val hide = s.lockEnabled && s.servers.isNotEmpty() && !s.demo && Phone.platform(this).canLock
        if (android.os.Build.VERSION.SDK_INT >= 33) setRecentsScreenshotEnabled(!hide)
        else if (hide) window.addFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE)
        else window.clearFlags(android.view.WindowManager.LayoutParams.FLAG_SECURE)
    }

    override fun onStop() {
        super.onStop()
        if (isChangingConfigurations) return                // (it turns or changes theme)
        if (!Phone.platform(this).bridge.waiting) { AppStore.get().wentToBackground(); return }
        // The app's own picker, save screen or unlock prompt is in front: the connections close now (or with the end of a
        // change that runs, as in the background: Store.changing), and if the person hasn't come back in a minute (they
        // went Home from the picker), it's in the background as any time.
        AppStore.get().behindSystemScreen()
        handler.postDelayed(leftFromSystemScreen, SYSTEM_SCREEN_MS)
    }

    override fun onStart() {
        super.onStart()
        handler.removeCallbacks(leftFromSystemScreen)
    }

    private val handler = android.os.Handler(android.os.Looper.getMainLooper())
    private val leftFromSystemScreen = Runnable { AppStore.get().wentToBackground() }

    override fun onDestroy() {
        super.onDestroy()
        handler.removeCallbacks(leftFromSystemScreen)
        network?.let { runCatching { getSystemService(ConnectivityManager::class.java)?.unregisterNetworkCallback(it) } }
        network = null
    }

    private var network: ConnectivityManager.NetworkCallback? = null

    /** Another network (Wi-Fi, cellular, a VPN on or off): the store dials again and checks the ports again. */
    private fun watchNetwork() {
        val cm = getSystemService(ConnectivityManager::class.java) ?: return
        val cb = object : ConnectivityManager.NetworkCallback() {
            private var last: Network? = null
            override fun onAvailable(n: Network) { if (n != last) { last = n; changed() } }
            override fun onLost(n: Network) { if (n == last) { last = null; changed() } }
            private fun changed() = runOnUiThread { AppStore.get().networkChanged() }
        }
        runCatching { cm.registerDefaultNetworkCallback(cb); network = cb }
    }

    private fun vpnOn(): Boolean {
        val cm = getSystemService(ConnectivityManager::class.java) ?: return false
        return cm.getNetworkCapabilities(cm.activeNetwork)?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        receive(intent)
    }

    /** A `.vpnsync` opened from Files or shared to the app: its bytes go to the app (Platforms.incoming). */
    private fun receive(intent: Intent) {
        val uri: Uri = when (intent.action) {
            Intent.ACTION_VIEW -> intent.data
            Intent.ACTION_SEND -> IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java)
            else -> null
        } ?: return
        // (the QR code of VPN Sync on a TV)
        if (uri.scheme.equals("vpnsync", ignoreCase = true)) { if (intent.action == Intent.ACTION_VIEW) Platforms.incomingLink.value = uri.toString(); return }
        val platform = Phone.platform(this)
        lifecycleScope.launch(Dispatchers.IO) {
            try {
                Platforms.incoming.value = platform.read(uri)
            } catch (e: Exception) {
                Log.w(TAG, "couldn't read the file handed over: ${e.javaClass.simpleName}")
            }
        }
    }

    private val debuggable: Boolean get() = applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0

    /** Asked once, at the first connection. Without it Android shows no notification while connected; everything else is the same. */
    private suspend fun askForNotifications() {
        if (Build.VERSION.SDK_INT < 33 || checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) return
        val platform = Phone.platform(this)
        if (platform.prefs.bool(ASKED) == true) return
        platform.prefs.setBool(ASKED, true)
        platform.bridge.result(ActivityResultContracts.RequestPermission().createIntent(this, Manifest.permission.POST_NOTIFICATIONS))
        LinkService.sayAgain()      // (what it said before, Android kept from the person)
    }

    companion object {
        const val TAG = "VPNSync"
        private const val ASKED = "this.askedNotifications"
    }
}

/** How long the app waits behind a picker or the unlock prompt before it counts as in the background. */
private const val SYSTEM_SCREEN_MS = 60_000L

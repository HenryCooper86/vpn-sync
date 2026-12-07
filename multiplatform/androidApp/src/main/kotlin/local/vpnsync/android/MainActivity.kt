package local.vpnsync.android

import android.content.Intent
import android.content.pm.ApplicationInfo
import android.net.Uri
import android.os.Bundle
import android.util.Log
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.runtime.mutableStateOf
import androidx.core.content.IntentCompat
import androidx.fragment.app.FragmentActivity
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import local.vpnsync.Strings
import local.vpnsync.platform.AndroidPlatform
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
        val platform = platform()
        Strings.systemIsChinese = platform.systemIsChinese
        local.vpnsync.platform.AppInfo.version = runCatching { packageManager.getPackageInfo(packageName, 0).versionName }.getOrNull().orEmpty()
        platform.bridge.attach(this)

        // nothing is drawn until the words are there (a few milliseconds, once for the process)
        val ready = mutableStateOf(stringsLoaded)
        if (!stringsLoaded) lifecycleScope.launch {
            Strings.load()
            stringsLoaded = true
            ready.value = true
        }
        // the made-up demo servers, for pictures and tests: debug builds, `--ez demo true`
        val store = AppStore.get(demo = debuggable && intent.getBooleanExtra("demo", false))
        store.vpnOn = { vpnOn() }
        setContent { if (ready.value) App(store) }
        watchNetwork(store)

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
    }

    override fun onStop() {
        super.onStop()
        // (not for the app's own picker, save screen or unlock prompt in front, nor while it turns or changes theme)
        if (!platform().bridge.waiting && !isChangingConfigurations) AppStore.get().wentToBackground()
    }

    override fun onDestroy() {
        super.onDestroy()
        network?.let { runCatching { getSystemService(ConnectivityManager::class.java)?.unregisterNetworkCallback(it) } }
        network = null
    }

    private var network: ConnectivityManager.NetworkCallback? = null

    /** Another network (Wi-Fi, cellular, a VPN on or off): the store dials again and checks the ports again. */
    private fun watchNetwork(store: Store) {
        val cm = getSystemService(ConnectivityManager::class.java) ?: return
        val cb = object : ConnectivityManager.NetworkCallback() {
            private var last: Network? = null
            override fun onAvailable(n: Network) { if (n != last) { last = n; changed() } }
            override fun onLost(n: Network) { if (n == last) { last = null; changed() } }
            private fun changed() = runOnUiThread { store.networkChanged() }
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
        val platform = platform()
        lifecycleScope.launch(Dispatchers.IO) {
            try {
                Platforms.incoming.value = platform.read(uri)
            } catch (e: Exception) {
                Log.w(TAG, "couldn't read the file handed over: ${e.javaClass.simpleName}")
            }
        }
    }

    private val debuggable: Boolean get() = applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0

    /** One platform for the process, made by the first activity. */
    private fun platform(): AndroidPlatform =
        (if (Platforms.isSet) Platforms.current as? AndroidPlatform else null)
            ?: AndroidPlatform(applicationContext).also { Platforms.current = it }

    companion object {
        const val TAG = "VPNSync"
        private var stringsLoaded = false
    }
}

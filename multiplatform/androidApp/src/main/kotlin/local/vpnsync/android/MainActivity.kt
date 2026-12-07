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
import local.vpnsync.App
import local.vpnsync.Strings
import local.vpnsync.platform.AndroidPlatform
import local.vpnsync.platform.Platforms

/** The app's one activity. A FragmentActivity for the unlock prompt (BiometricPrompt). */
class MainActivity : FragmentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val platform = platform()
        Strings.systemIsChinese = platform.systemIsChinese
        platform.bridge.attach(this)

        // nothing is drawn until the words are there (a few milliseconds, once for the process)
        val ready = mutableStateOf(stringsLoaded)
        if (!stringsLoaded) lifecycleScope.launch {
            Strings.load()
            stringsLoaded = true
            ready.value = true
        }
        setContent { if (ready.value) App() }

        if (savedInstanceState == null) {
            receive(intent)
            if (debuggable && intent.getBooleanExtra("selfTest", false)) {
                // (in a scope of the process's, as the app's own work is: it outlives this activity being made again)
                SelfTest.scope.launch { SelfTest.run(applicationContext, platform, intent.getStringExtra("ask")) }
            }
        }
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

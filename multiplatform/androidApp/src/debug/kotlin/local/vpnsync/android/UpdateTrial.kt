package local.vpnsync.android

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import java.io.File
import java.io.OutputStream
import local.vpnsync.cloud.Downloads
import local.vpnsync.ui.AppStore

/**
 * Debug builds only: gets the open app ready to try its Update button on an emulator, with a throwaway key and the
 * release's files from the app's own folder instead of GitHub. Then the button is pressed on the screen, as anyone
 * would, and Android's installer does the rest.
 *
 *     adb push SHA256SUMS SHA256SUMS.sig VPN-Sync-1.99.0.apk /data/local/tmp/
 *     adb shell run-as local.vpnsync.android sh -c 'mkdir -p files/update-trial && cp /data/local/tmp/SHA256SUMS* /data/local/tmp/VPN-Sync-*.apk files/update-trial/'
 *     adb shell am broadcast -n local.vpnsync.android/.UpdateTrial --es key <public key> --es version 1.99.0
 *
 * The release builds have none of this (src/debug); the app they ship takes no other key and no other address.
 */
class UpdateTrial : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val key = intent.getStringExtra("key") ?: return
        val version = intent.getStringExtra("version") ?: return
        val folder = File(context.filesDir, "update-trial")
        UpdateTrialHooks.prepare(AppStore.get(), key, version, FromFolder(folder))
        Log.i(MainActivity.TAG, "update trial: $version with a throwaway key, files from ${folder.path}")
    }

    /** The release's files by their names, from [folder]; 404 for the rest. */
    private class FromFolder(private val folder: File) : Downloads {
        override suspend fun get(url: String, out: OutputStream, max: Long, progress: (Long, Long?) -> Unit): Int {
            val f = File(folder, url.substringAfterLast('/'))
            Log.i(MainActivity.TAG, "update trial: GET $url")
            if (!f.isFile) return 404
            var done = 0L
            f.inputStream().use { input ->
                val buf = ByteArray(256 * 1024)
                while (true) {
                    val n = input.read(buf)
                    if (n < 0) break
                    out.write(buf, 0, n)
                    done += n
                    progress(done, f.length())
                    kotlinx.coroutines.delay(20)        // (slow enough to see the bar)
                }
            }
            return 200
        }
    }
}

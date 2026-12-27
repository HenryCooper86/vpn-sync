package local.vpnsync.tvapp

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import java.io.File
import java.io.OutputStream
import local.vpnsync.cloud.Downloads

/**
 * Debug builds only: gets the open TV app ready to try its Update button on an emulator, with a throwaway key and the
 * release's files from the app's own folder, as the phone app's UpdateTrial does (how to: there).
 *
 *     adb shell am broadcast -n local.vpnsync.tv/local.vpnsync.tvapp.UpdateTrial --es key <public key> --es version 1.99.0
 */
class UpdateTrial : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val key = intent.getStringExtra("key") ?: return
        val version = intent.getStringExtra("version") ?: return
        Tv.model(context)
        UpdateTrialHooks.prepare(Tv.update, key, version, FromFolder(File(context.filesDir, "update-trial")))
    }

    private class FromFolder(private val folder: File) : Downloads {
        override suspend fun get(url: String, out: OutputStream, max: Long, progress: (Long, Long?) -> Unit): Int {
            val f = File(folder, url.substringAfterLast('/'))
            if (!f.isFile) return 404
            var done = 0L
            f.inputStream().use { input ->
                val buf = ByteArray(256 * 1024)
                while (true) {
                    val n = input.read(buf)
                    if (n < 0) break
                    out.write(buf, 0, n); done += n; progress(done, f.length())
                    kotlinx.coroutines.delay(20)        // (slow enough to see the progress)
                }
            }
            return 200
        }
    }
}

package local.vpnsync.android

import android.content.Context
import android.util.Log
import androidx.core.content.FileProvider
import java.io.File
import java.util.UUID
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withTimeoutOrNull
import local.vpnsync.platform.AndroidPlatform
import local.vpnsync.platform.KeystoreSecrets
import local.vpnsync.platform.Platforms

/**
 * Debug builds only: checks the platform on a real device or emulator and logs what it found (tag VPNSync), never a
 * value it stored.
 *
 *     adb shell am start -n local.vpnsync.android/.MainActivity --ez selfTest true
 *     adb logcat -s VPNSync
 *
 * It leaves `share/selftest.vpnsync` in the cache, so opening a file can be tried too:
 *
 *     adb shell am start -a android.intent.action.VIEW -t application/octet-stream \
 *         -d content://local.vpnsync.android.files/share/selftest.vpnsync -n local.vpnsync.android/.MainActivity
 */
object SelfTest {
    private var passed = 0
    private var failed = 0

    private fun check(what: String, ok: Boolean, detail: String = "") {
        if (ok) passed++ else failed++
        Log.i(MainActivity.TAG, "self test: $what: ${if (ok) "ok" else "FAILED"}${if (detail.isEmpty()) "" else " ($detail)"}")
    }

    private fun attempt(what: String, block: () -> Boolean) {
        try { check(what, block()) } catch (e: Throwable) { check(what, false, e.javaClass.simpleName) }
    }

    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    suspend fun run(context: Context, platform: AndroidPlatform, ask: String? = null) {
        passed = 0
        failed = 0
        Log.i(MainActivity.TAG, "self test: start (Android ${android.os.Build.VERSION.RELEASE}, API ${android.os.Build.VERSION.SDK_INT})")

        // a store of its own (another file, another Keystore key), so the app's secrets are never touched
        val file = File(context.cacheDir, "selftest-secrets.json")
        val alias = "vpnsync.selftest"
        file.delete()
        runCatching { KeystoreSecrets.deleteKey(alias) }
        val value = "selftest-" + UUID.randomUUID()          // (not a real secret, and never logged)
        attempt("Keystore secrets: save and read back") {
            val s = KeystoreSecrets(file, alias)
            s.set("key.selftest", value)
            s.set("cloud.hetzner", "token")
            s.get("key.selftest") == value && s.get("cloud.hetzner") == "token" && !s.lost
        }
        attempt("Keystore secrets: read back after a restart") {
            val s = KeystoreSecrets(file, alias)
            s.get("key.selftest") == value && !s.lost
        }
        attempt("Keystore secrets: nothing in the clear, a fresh IV each time") {
            val text = file.readText()
            val before = Regex("\"key.selftest\":\"([^\"]+)\"").find(text)?.groupValues?.get(1)
            KeystoreSecrets(file, alias).set("key.selftest", value)
            val after = Regex("\"key.selftest\":\"([^\"]+)\"").find(file.readText())?.groupValues?.get(1)
            value !in text && "selftest-" !in text && before != null && after != null && before != after
        }
        attempt("Keystore secrets: remove") {
            val s = KeystoreSecrets(file, alias)
            s.remove("cloud.hetzner")
            KeystoreSecrets(file, alias).get("cloud.hetzner") == null
        }
        attempt("Keystore secrets: a key that's gone reads as missing and says so") {
            KeystoreSecrets.deleteKey(alias)
            val s = KeystoreSecrets(file, alias)
            val missing = s.get("key.selftest") == null && s.lost
            s.set("key.selftest", "again")
            missing && KeystoreSecrets(file, alias).get("key.selftest") == "again"
        }
        attempt("Keystore secrets: a damaged file reads as missing and says so") {
            file.writeText("{\"version\":1,\"secrets\":{")
            val s = KeystoreSecrets(file, alias)
            s.get("key.selftest") == null && s.lost
        }
        runCatching { KeystoreSecrets.deleteKey(alias) }
        file.delete()
        File(context.cacheDir, file.name + ".damaged").delete()

        attempt("the app's own store (${platform.secrets.where})") {
            val s = platform.secrets
            s.set("selftest", value)
            val ok = s.get("selftest") == value
            s.remove("selftest")
            ok && s.get("selftest") == null
        }
        Log.i(MainActivity.TAG, "self test: the app's secrets lost: ${platform.secrets.lost}")

        attempt("prefs: save and read back after a restart") {
            platform.prefs.setString("selftest.s", "text")
            platform.prefs.setInt("selftest.i", 42)
            platform.prefs.setBool("selftest.b", true)
            val again = local.vpnsync.platform.JsonFilePrefs(File(context.filesDir, "prefs.json"))
            val ok = again.string("selftest.s") == "text" && again.int("selftest.i") == 42 && again.bool("selftest.b") == true
            listOf("selftest.s", "selftest.i", "selftest.b").forEach { platform.prefs.remove(it) }
            ok && platform.prefs.keys().none { it.startsWith("selftest.") }
        }

        // (Android lets only the app in front, with its window focused, read the clipboard: a moment after start)
        kotlinx.coroutines.delay(1500)
        try {
            platform.copy("selftest", sensitive = true)
            val cm = context.getSystemService(android.content.ClipboardManager::class.java)
            val clip = cm.primaryClip
            val text = clip?.getItemAt(0)?.text == "selftest"
            val marked = clip?.description?.extras?.getBoolean("android.content.extra.IS_SENSITIVE") == true
            check("copy, marked sensitive", text && marked, "clip read: ${clip != null}, text: $text, marked: $marked")
            cm.clearPrimaryClip()
        } catch (e: Exception) {
            check("copy, marked sensitive", false, e.javaClass.simpleName)
        }

        val network = platform.networkName()
        check("network name", true, "\"$network\"")
        check("system is Chinese", true, "${platform.systemIsChinese}")
        check("app lock available", true, "${platform.canLock}")
        check("folders", platform.dataDir.isDirectory && platform.cacheDir.isDirectory, "${platform.dataDir}, ${platform.cacheDir}")

        attempt("a file handed over through the app's FileProvider is read") {
            val dir = File(context.cacheDir, AndroidPlatform.SHARE_DIR).apply { mkdirs() }
            val f = File(dir, "selftest.vpnsync").apply { writeText("{\"format\":\"vpnsync-servers\",\"version\":1}") }
            val uri = FileProvider.getUriForFile(context, context.packageName + ".files", f)
            val got = platform.read(uri)
            got.name == "selftest.vpnsync" && got.bytes.contentEquals(f.readBytes())
        }

        Log.i(MainActivity.TAG, "self test: done, $passed passed, $failed failed")

        // what needs someone at the screen, when asked for: --es ask unlock|pick|save
        when (ask) {
            "unlock" -> Log.i(MainActivity.TAG, "self test: unlock: ${platform.unlock("Self test")}")
            "pick" -> Log.i(MainActivity.TAG, "self test: picked: ${platform.pickFile(listOf("vpnsync"))?.let { "${it.name}, ${it.bytes.size} bytes" }}")
            "save" -> Log.i(MainActivity.TAG, "self test: saved: ${platform.saveAs("selftest.vpnsync", "{}".encodeToByteArray())}")
            "share" -> {
                val f = File(context.cacheDir, "selftest.conf").apply { writeText("[Interface]\n") }
                platform.share(listOf(f), "self test")
                Log.i(MainActivity.TAG, "self test: share sheet shown")
            }
        }

        // then whatever is opened next is logged, for trying the intent filters by hand
        withTimeoutOrNull(120_000) {
            val f = Platforms.incoming.filterNotNull().first()
            Log.i(MainActivity.TAG, "self test: incoming file: ${f.name}, ${f.bytes.size} bytes")
        }
    }
}

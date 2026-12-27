package local.vpnsync.platform

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageInstaller
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.ContextCompat
import androidx.core.content.IntentCompat
import java.io.File
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.withContext
import local.vpnsync.model.SignedRelease
import local.vpnsync.tr

/**
 * The Update button on Android ([kind] "android-tv": the TV app, whose file is another): the checked APK goes to Android's own package installer (a PackageInstaller session),
 * which wants the same signing key as the installed app and a higher version, and asks the person to confirm. Android
 * ends the app while it replaces it and doesn't open the new one (an install the app asked for itself has no Open
 * button, tried on an API 37 emulator): the person opens it again from the launcher.
 *
 * The first time, Android asks to let VPN Sync install apps: [note] says so before Update is pressed, [ready] opens
 * that switch in Settings, and the person presses Update again.
 */
class AndroidSelfUpdate(context: Context, private val bridge: ActivityBridge, private val kind: String = "android") : SelfUpdate {
    private val app: Context = context.applicationContext

    override fun fileName(version: String): String? = SignedRelease.fileFor(version, kind, null)

    override fun note(version: String): String? =
        if (app.packageManager.canRequestPackageInstalls()) null
        else tr("Allow VPN Sync to install apps, then press Update again.")

    override suspend fun ready(): String? {
        if (app.packageManager.canRequestPackageInstalls()) return null
        val settings = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:" + app.packageName))
        withContext(Dispatchers.Main) { start(settings) }
        return tr("Allow VPN Sync to install apps, then press Update again.")
    }

    override suspend fun install(file: File, version: String, sha256: String): Boolean {
        val installer = app.packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
            setAppPackageName(app.packageName)
            setSize(file.length())
            // (always the system's question, also once VPN Sync is the installer of record and Android would let it skip it)
            if (Build.VERSION.SDK_INT >= 31) setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_REQUIRED)
        }
        val id = withContext(Dispatchers.IO) { installer.createSession(params) }
        val action = "${app.packageName}.UPDATE_STATUS.$id"
        val answers = Channel<Intent>(Channel.UNLIMITED)
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(c: Context, i: Intent) { answers.trySend(i) }
        }
        ContextCompat.registerReceiver(app, receiver, IntentFilter(action), ContextCompat.RECEIVER_NOT_EXPORTED)
        var committed = false
        try {
            withContext(Dispatchers.IO) {
                installer.openSession(id).use { s ->
                    s.openWrite("VPN-Sync.apk", 0, file.length()).use { out ->
                        file.inputStream().use { it.copyTo(out, 64 * 1024) }
                        s.fsync(out)
                    }
                    // (the session has its own copy; Android ends the app while it installs, before the store's clean-up)
                    file.delete()
                    // (mutable: the installer adds its answer to the intent; to this app only)
                    val flags = PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
                    val sent = PendingIntent.getBroadcast(app, id, Intent(action).setPackage(app.packageName), flags)
                    s.commit(sent.intentSender)
                    committed = true
                }
            }
            while (true) {
                val answer = answers.receive()
                when (answer.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
                    PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                        val ask = IntentCompat.getParcelableExtra(answer, Intent.EXTRA_INTENT, Intent::class.java)
                            ?: throw UpdateFailed(tr("The update couldn't be installed. VPN Sync is as it was."))
                        withContext(Dispatchers.Main) { start(ask) }
                    }
                    PackageInstaller.STATUS_SUCCESS -> return true
                    PackageInstaller.STATUS_FAILURE_ABORTED -> return false
                    else -> throw UpdateFailed(tr("The update couldn't be installed. VPN Sync is as it was."))
                }
            }
        } catch (e: CancellationException) {
            // (also one Android still asks about; one it's already installing it goes on with)
            runCatching { installer.abandonSession(id) }
            throw e
        } catch (e: java.io.IOException) {
            if (!committed) runCatching { installer.abandonSession(id) }
            throw UpdateFailed(tr("The update couldn't be installed. VPN Sync is as it was."))
        } finally {
            runCatching { app.unregisterReceiver(receiver) }
        }
    }

    private fun start(intent: Intent) {
        val a = bridge.current
        try {
            if (a != null) a.startActivity(intent) else app.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        } catch (_: Exception) {}
    }
}

package local.vpnsync.link

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import androidx.compose.ui.graphics.asImageBitmap
import androidx.core.graphics.drawable.toBitmap
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** The apps with an icon on the home screen (the app's manifest names that intent in <queries>: it may see no others). */
class AndroidApps(private val app: Context) : PhoneApps {
    override suspend fun list(): List<PhoneApp> = withContext(Dispatchers.IO) {
        val pm = app.packageManager
        pm.queryIntentActivities(Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER), 0)
            .distinctBy { it.activityInfo.packageName }
            .filter { it.activityInfo.packageName != app.packageName }
            .map { r -> PhoneApp(r.activityInfo.packageName, r.loadLabel(pm).toString(), runCatching { r.loadIcon(pm).toBitmap(96, 96).asImageBitmap() }.getOrNull()) }
    }

    override fun installed(id: String): Boolean = try { app.packageManager.getApplicationInfo(id, 0); true } catch (_: PackageManager.NameNotFoundException) { false }
}

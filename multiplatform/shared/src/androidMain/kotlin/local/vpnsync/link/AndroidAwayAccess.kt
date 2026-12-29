package local.vpnsync.link

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.location.LocationManager
import android.os.Build
import androidx.activity.result.contract.ActivityResultContracts
import local.vpnsync.platform.ActivityBridge
import local.vpnsync.ui.link.AwayAccess

/** To be the VPN (it connects by itself then) and to see the Wi-Fi's name, asked when the switch is turned on. */
class AndroidAwayAccess(private val app: Context, private val bridge: ActivityBridge, private val engine: LinkEngine) : AwayAccess {
    override suspend fun ask(): Boolean {
        if (!engine.allowed() && !engine.ask()) return false
        if (granted()) return true
        // (both together, as Android wants it: it lets the person choose between precise and approximate)
        bridge.result(ActivityResultContracts.RequestMultiplePermissions().createIntent(app, arrayOf(Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION)))
        return granted()
    }

    override fun granted(): Boolean = app.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED

    override fun locationOn(): Boolean = Build.VERSION.SDK_INT < 28 || app.getSystemService(LocationManager::class.java)?.isLocationEnabled != false
}

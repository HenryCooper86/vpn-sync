package local.vpnsync.android

import android.annotation.SuppressLint
import android.app.PendingIntent
import android.content.Intent
import android.net.VpnService
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import androidx.compose.runtime.snapshotFlow
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import local.vpnsync.link.TilePress
import local.vpnsync.link.tileLine
import local.vpnsync.link.tilePress

/** VPN Sync among the quick settings: connects and disconnects without opening the app. */
class LinkTile : TileService() {
    private var watching: Job? = null

    /** The quick settings are open. */
    override fun onStartListening() {
        super.onStartListening()
        val d = Phone.device(this)
        watching?.cancel()
        watching = Phone.scope.launch {
            Phone.words(this@LinkTile)
            snapshotFlow { d.on to d.tileLine() }.collect { (on, line) ->
                val tile = qsTile ?: return@collect
                tile.state = if (on) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
                tile.label = "VPN Sync"
                if (Build.VERSION.SDK_INT >= 29) tile.subtitle = line else tile.contentDescription = "VPN Sync, $line"
                tile.updateTile()
            }
        }
    }

    override fun onStopListening() { super.onStopListening(); watching?.cancel(); watching = null }

    override fun onClick() {
        super.onClick()
        val d = Phone.device(this)
        when (d.tilePress { try { VpnService.prepare(this) == null } catch (_: Exception) { false } }) {
            TilePress.Connect -> d.connect()
            // (who finds a locked phone doesn't take it off the VPN)
            TilePress.Disconnect -> if (isSecure && isLocked) unlockAndRun { d.disconnect() } else d.disconnect()
            TilePress.Open -> open()
        }
    }

    @SuppressLint("StartActivityAndCollapseDeprecated")
    private fun open() {
        val app = Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        @Suppress("DEPRECATION")
        if (Build.VERSION.SDK_INT >= 34) startActivityAndCollapse(PendingIntent.getActivity(this, 1, app, PendingIntent.FLAG_IMMUTABLE)) else startActivityAndCollapse(app)
    }
}

package local.vpnsync.android

import android.app.Application
import local.vpnsync.link.AndroidTunnel

/** The process. Android's Always-on VPN can start it with nothing of the app but the VPN service, which only says so here. */
class VpnSyncApp : Application() {
    override fun onCreate() {
        super.onCreate()
        AndroidTunnel.onAlwaysOn { Phone.device(this).systemAsks() }
    }
}

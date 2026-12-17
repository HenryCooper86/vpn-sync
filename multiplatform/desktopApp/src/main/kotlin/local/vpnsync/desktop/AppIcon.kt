package local.vpnsync.desktop

import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.toComposeImageBitmap
import javax.imageio.ImageIO

/**
 * The window's icon: VPN Sync's picture on a rounded tile, as the installers have it (app/make-icon.swift --tile, into
 * resources/vpn-sync-icon.png; the installers' own are in desktopApp/icons).
 */
object AppIcon {
    val image: ImageBitmap by lazy {
        AppIcon::class.java.getResourceAsStream("/vpn-sync-icon.png")!!.use { ImageIO.read(it) }.toComposeImageBitmap()
    }
}

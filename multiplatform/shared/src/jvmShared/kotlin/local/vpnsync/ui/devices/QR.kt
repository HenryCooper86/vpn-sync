// A QR code of a profile, a link or an address: large and crisp, black on white with its quiet zone whatever the theme
// (scanners read dark on light only), made with zxing. The screen's brightness is not raised, as the iPhone does.
package local.vpnsync.ui.devices

import local.vpnsync.ui.LocalRemote
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Canvas
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.Paint
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.google.zxing.BarcodeFormat
import com.google.zxing.EncodeHintType
import com.google.zxing.qrcode.QRCodeWriter
import com.google.zxing.qrcode.decoder.ErrorCorrectionLevel
import local.vpnsync.model.ServerDisguise
import local.vpnsync.model.SetupLink
import local.vpnsync.tr
import local.vpnsync.ui.Sheets

/** The size of a quiet zone, in modules (the standard asks for 4). */
private const val QUIET = 4

/**
 * The code for [text] as a bitmap: [scale] pixels a module, a quiet zone round it, black on white. null when the text
 * doesn't fit in a code.
 */
internal fun qrBitmap(text: String, scale: Int = 10): ImageBitmap? {
    val m = try {
        QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, 0, 0, mapOf(EncodeHintType.ERROR_CORRECTION to ErrorCorrectionLevel.M, EncodeHintType.MARGIN to 0))
    } catch (_: Exception) { return null }
    val side = (m.width + 2 * QUIET) * scale
    val bmp = ImageBitmap(side, side)
    val c = Canvas(bmp)
    c.drawRect(0f, 0f, side.toFloat(), side.toFloat(), Paint().apply { color = Color.White })
    val dark = Paint().apply { color = Color.Black; isAntiAlias = false }
    for (y in 0 until m.height) for (x in 0 until m.width) if (m[x, y]) {
        val l = ((x + QUIET) * scale).toFloat()
        val t = ((y + QUIET) * scale).toFloat()
        c.drawRect(l, t, l + scale, t + scale, dark)
    }
    return bmp
}

/** The code, large, on a white card (also in the dark theme). */
@Composable
internal fun QRImage(text: String, modifier: Modifier = Modifier, maxWidth: Dp = 360.dp) {
    val bmp = remember(text) { qrBitmap(text) }
    if (bmp != null) {
        Box(modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
            Box(Modifier.widthIn(max = maxWidth).fillMaxWidth().aspectRatio(1f).clip(RoundedCornerShape(20.dp)).background(Color.White)) {
                Image(bmp, tr("QR code"), Modifier.fillMaxWidth().aspectRatio(1f), filterQuality = FilterQuality.None)
            }
        }
    }
}

/** AmneziaWG's files are WireGuard's with the junk-packet settings added. */
private fun isAmnezia(text: String) = Regex("""(?m)^Jc\s*=""").containsMatchIn(text)

/** What to scan it with. */
internal fun qrHeadline(text: String): String = when {
    text.startsWith("[Interface]") -> when {
        ServerDisguise.isStronger(text) -> tr("Scan with %@ or later", ServerDisguise.app)
        isAmnezia(text) -> tr("Scan with the AmneziaWG app")
        else -> tr("Scan with the WireGuard app")
    }
    SetupLink.address(text) != null -> tr("Scan with the device's camera")
    text.startsWith("https://") -> tr("Scan to add the subscription")
    else -> tr("Scan with Shadowrocket, Streisand or V2Box")
}

internal fun qrWarning(text: String): String = when {
    SetupLink.address(text) != null -> tr("Whoever opens this first gets the device's profiles. Show it only to whoever uses the device.")
    text.startsWith("https://") -> tr("Anyone with this code can use the VPN as this device. Don't share it.")
    else -> tr("This code holds the device's private key. Don't share it.")
}

/** A full page with the code of a profile, a link or an address, for scanning. */
fun openQR(sheets: Sheets, name: String, text: String, headline: String = qrHeadline(text), warning: String = qrWarning(text)) {
    sheets.show(headline) {
        Column(Modifier.fillMaxWidth().padding(top = 8.dp, bottom = 16.dp), verticalArrangement = Arrangement.spacedBy(if (LocalRemote.current) 10.dp else 20.dp), horizontalAlignment = Alignment.CenterHorizontally) {
            // (on a TV all of it is on the screen at once: the code is what's looked at)
            val tv = LocalRemote.current
            Text(name, fontSize = if (tv) 18.sp else 30.sp, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center)
            QRImage(text, maxWidth = if (tv) 270.dp else 420.dp)
            Text(warning, fontSize = 13.sp, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
        }
    }
}

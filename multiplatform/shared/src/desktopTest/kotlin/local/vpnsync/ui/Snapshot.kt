package local.vpnsync.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.ImageComposeScene
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.Density
import java.io.File
import kotlinx.coroutines.runBlocking
import local.vpnsync.Strings
import org.jetbrains.skia.EncodedImageFormat

/**
 * Draws [content] in the app's theme to a PNG (build/snapshots/<name>.png), at [width]x[height] dp and 2x, so a
 * screen can be looked at without running the app. `chinese` draws it in Chinese; `fontScale` is the system's text size.
 */
fun snapshot(name: String, width: Int = 400, height: Int = 860, dark: Boolean = false, chinese: Boolean = false, fontScale: Float = 1f, content: @Composable () -> Unit): File {
    runBlocking { Strings.load() }
    val was = Strings.language
    Strings.language = if (chinese) Strings.Language.Chinese else Strings.Language.English
    try {
        val scene = ImageComposeScene(width * 2, height * 2, density = Density(2f, fontScale)) {
            VPNSyncTheme(darkTheme = dark) {
                // (the app's backdrop behind it, as App puts behind every page)
                androidx.compose.material3.Surface(
                    Modifier.fillMaxSize().backdrop(), color = androidx.compose.ui.graphics.Color.Transparent,
                    contentColor = MaterialTheme.colorScheme.onBackground,
                ) { content() }
            }
        }
        // a few frames, so resources that load asynchronously (icons) are in
        repeat(4) { scene.render(it * 50_000_000L) }
        val img = scene.render(250_000_000L)
        scene.close()
        val out = File("build/snapshots/$name.png").apply { parentFile.mkdirs() }
        out.writeBytes(img.encodeToData(EncodedImageFormat.PNG)!!.bytes)
        return out
    } finally {
        Strings.language = was
    }
}

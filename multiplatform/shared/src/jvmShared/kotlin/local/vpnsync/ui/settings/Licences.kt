package local.vpnsync.ui.settings

// Settings → Licences, on Android: the open-source code inside the apps' VPN libraries (androidtunnel/ and androidopenvpn/),
// with each licence. The desktop apps don't ship those.

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import local.vpnsync.resources.Res
import local.vpnsync.tr
import local.vpnsync.ui.LocalRemote
import local.vpnsync.ui.Selectable
import local.vpnsync.ui.Sheets

/** The licences' text, as the build put it together from the two LICENSES.txt. */
internal suspend fun licencesText(): String = Res.readBytes("files/licences.txt").decodeToString()

/** The text's paragraphs, each drawn by itself: it is long. */
internal fun licenceParagraphs(text: String): List<String> =
    text.replace("\r\n", "\n").trim('\n').split(Regex("\n{2,}")).map { if (heading(it) != null) it else unwrap(it) }

/**
 * The text is wrapped by hand at 80 letters, which a phone's screen wraps again, leaving every other line short. A line
 * that was long and goes on in the next one is joined to it: the words stay as they are. A list's lines start with
 * spaces or a mark of their own, and stay apart.
 */
private fun unwrap(paragraph: String): String {
    fun indent(line: String) = line.length - line.trimStart().length
    val out = StringBuilder()
    var last: String? = null
    for (line in paragraph.lines()) {
        val before = last
        val on = before != null && before.length >= 60 && !MARK.containsMatchIn(line) &&
            (indent(line) == 0 || (indent(line) >= 4 && indent(line) == indent(before)))
        if (before != null) out.append(if (on) " " else "\n")
        out.append(if (on) line.trim() else line)
        last = line
    }
    return out.toString()
}

/** A list's mark at a line's start: "*", "-", "(a)", "1.". */
private val MARK = Regex("""^\s*([*•-]|\([a-z0-9]{1,3}\)|\d{1,2}\.)\s""")

/** The name in a heading of the text (a line of dashes above it and below it), or null when [paragraph] is none. */
private fun heading(paragraph: String): String? {
    val lines = paragraph.lines()
    fun rule(line: String) = line.length > 3 && line.all { it == '-' }
    return if (lines.size == 3 && rule(lines[0]) && rule(lines[2])) lines[1] else null
}

fun openLicences(sheets: Sheets) {
    sheets.show(tr("Licences"), scrolls = true, id = "licences") { LicencesContent() }
}

/** The page: what this is, then the text. With a remote what it's in scrolls it (RemoteScroll); else it scrolls itself. */
@Composable
internal fun LicencesContent() {
    var paragraphs by remember { mutableStateOf(emptyList<String>()) }
    LaunchedEffect(Unit) { paragraphs = licenceParagraphs(licencesText()) }
    Selectable(Modifier.fillMaxWidth()) {
        val space = Arrangement.spacedBy(12.dp)
        if (LocalRemote.current) Column(Modifier.fillMaxWidth(), verticalArrangement = space) {
            About()
            for (p in paragraphs) Paragraph(p)
        }
        else LazyColumn(Modifier.fillMaxWidth(), verticalArrangement = space) {
            item { About() }
            items(paragraphs) { Paragraph(it) }
        }
    }
}

@Composable
private fun About() = Text(
    tr("These are the open-source parts inside the app's VPN connection, each with its licence. VPN Sync itself is under the MIT licence, and its source is on GitHub: %@", "github.com/HenryCooper86/vpn-sync"),
    Modifier.padding(horizontal = 6.dp, vertical = 6.dp), style = MaterialTheme.typography.bodyMedium,
)

/** A paragraph of the text, in English as it is. */
@Composable
private fun Paragraph(text: String) {
    val name = heading(text)
    if (name == null) Text(text, Modifier.padding(horizontal = 6.dp), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
    else Column(Modifier.fillMaxWidth().padding(start = 6.dp, end = 6.dp, top = 8.dp)) {
        HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
        Text(name, Modifier.padding(top = 12.dp), style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
    }
}

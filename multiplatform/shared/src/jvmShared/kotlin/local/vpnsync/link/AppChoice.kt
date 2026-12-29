// Which of the phone's apps use the VPN: what was chosen, kept in the settings. LinkProfile puts it in the tunnel.
package local.vpnsync.link

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.ImageBitmap
import local.vpnsync.platform.Prefs

/** An app with an icon on the phone's home screen. */
data class PhoneApp(val id: String, val name: String, val icon: ImageBitmap? = null)

/** The phone's apps, as far as this one may see them. */
interface PhoneApps {
    /** Those with an icon on the home screen, VPN Sync itself not among them. */
    suspend fun list(): List<PhoneApp>
    fun installed(id: String): Boolean
}

enum class AppMode { All, Only, Except }

/** `this.apps*` in the settings. The two lists are kept apart, so changing the mode and back loses neither. */
class AppChoice(private val prefs: Prefs) {
    var mode: AppMode by mutableStateOf(AppMode.entries.firstOrNull { it.name == prefs.string(MODE) } ?: AppMode.All); private set
    var only: Set<String> by mutableStateOf(read(ONLY)); private set
    var except: Set<String> by mutableStateOf(read(EXCEPT)); private set

    fun choose(mode: AppMode) { this.mode = mode; prefs.setString(MODE, mode.name) }

    /** The list the mode goes by. */
    val chosen: Set<String> get() = when (mode) { AppMode.All -> emptySet(); AppMode.Only -> only; AppMode.Except -> except }

    fun toggle(id: String) {
        when (mode) {
            AppMode.All -> {}
            AppMode.Only -> { only = if (id in only) only - id else only + id; write(ONLY, only) }
            AppMode.Except -> { except = if (id in except) except - id else except + id; write(EXCEPT, except) }
        }
    }

    /** What the tunnel is to be told. */
    fun options(): LinkOptions = LinkOptions(only = if (mode == AppMode.Only) only else emptySet(), except = if (mode == AppMode.Except) except else emptySet())

    private fun read(key: String): Set<String> = prefs.string(key)?.split(' ')?.filter { it.isNotEmpty() }?.toSet() ?: emptySet()
    private fun write(key: String, ids: Set<String>) = prefs.setString(key, ids.sorted().joinToString(" "))

    private companion object {
        const val MODE = "this.apps"
        const val ONLY = "this.apps.only"
        const val EXCEPT = "this.apps.except"
    }
}

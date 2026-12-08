package local.vpnsync.platform

import java.io.File
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonPrimitive

/**
 * Settings in one JSON file (prefs.json in the app's folder), written whole on each change through a
 * temporary file moved over the old one in one step (on Windows too), so a crash never leaves half a file or none.
 * Only this user can read it. Both platforms use it.
 */
class JsonFilePrefs(private val file: File) : Prefs {
    private val lock = Any()
    private val values: MutableMap<String, String> = load()

    private fun load(): MutableMap<String, String> = try {
        (Json.parseToJsonElement(file.readText()) as JsonObject).mapValues { it.value.jsonPrimitive.content }.toMutableMap()
    } catch (_: Exception) {
        mutableMapOf()
    }

    override fun string(key: String): String? = synchronized(lock) { values[key] }

    override fun setString(key: String, value: String?) = synchronized(lock) {
        if (values[key] == value) return
        if (value == null) values.remove(key) else values[key] = value
        val text = JsonObject(values.toSortedMap().mapValues { JsonPrimitive(it.value) }).toString()
        try { SealedSecretsFile.writePrivately(file, text.toByteArray(Charsets.UTF_8)) } catch (_: java.io.IOException) {}
    }

    override fun keys(): Set<String> = synchronized(lock) { values.keys.toSet() }
}

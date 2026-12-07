package local.vpnsync.platform

/** Settings kept only in memory: the demo's (and the tests'). */
class MemoryPrefs : Prefs {
    val values = mutableMapOf<String, String>()
    override fun string(key: String) = values[key]
    override fun setString(key: String, value: String?) { if (value == null) values.remove(key) else values[key] = value }
    override fun keys() = values.keys.toSet()
}

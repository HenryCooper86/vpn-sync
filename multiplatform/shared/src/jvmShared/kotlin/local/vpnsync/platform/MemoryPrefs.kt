package local.vpnsync.platform

/** Settings kept only in memory: the sample's and the demo's (and the tests'). */
class MemoryPrefs : Prefs {
    val values = mutableMapOf<String, String>()
    override fun string(key: String) = values[key]
    override fun setString(key: String, value: String?) { if (value == null) values.remove(key) else values[key] = value }
    override fun keys() = values.keys.toSet()
}

/** Keys and tokens kept only in memory: the sample's own, so the made-up servers never touch the real keyring. */
class MemorySecrets : Secrets {
    val values = mutableMapOf<String, String>()
    override fun get(account: String) = values[account]
    override fun set(account: String, value: String) { values[account] = value }
    override fun remove(account: String) { values.remove(account) }
    override fun accounts(): Set<String> = values.keys.toSet()
    override val where = "memory"
}

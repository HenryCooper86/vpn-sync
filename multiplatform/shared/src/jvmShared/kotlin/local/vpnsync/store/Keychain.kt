package local.vpnsync.store

// The iPhone's Keychain (ios/VPNSyncPhone/Model/Keychain.swift) on the platform's secret store: each server's private
// key, the Lightsail key and the API tokens of Hetzner, DigitalOcean and Vultr (and the key pairs of Tencent, Alibaba and Huawei). Accounts as Platform.kt names them:
// key.<server>, aws, cloud.<provider>. Never logged, never shown.

import kotlinx.serialization.json.Json
import local.vpnsync.cloud.AWSKey
import local.vpnsync.cloud.CloudProvider
import local.vpnsync.model.StoreError
import local.vpnsync.platform.Secrets
import local.vpnsync.platform.SecretsUnavailable
import local.vpnsync.tr

class Keychain(private val secrets: Secrets) {
    private val json = Json { ignoreUnknownKeys = true }

    /**
     * What was read or saved, by account (null: there is none). The screens ask often (can this server be started?),
     * and a desktop keyring answers over D-Bus, or not at all until it's unlocked: it's asked once per account. Only
     * this app writes these accounts, through here. A read that failed (a locked keyring) isn't remembered.
     */
    private val known = java.util.concurrent.ConcurrentHashMap<String, java.util.Optional<String>>()

    /** What the store refused with, without the secret: its message, else its kind. */
    private fun why(e: Exception): String = e.message?.takeIf { it.isNotBlank() } ?: e.javaClass.simpleName

    fun setKey(pem: String, server: String) {
        try { save("key.$server", pem) }
        catch (e: Exception) { throw StoreError.Failed(tr("Couldn't save the key for %@: %@", server, why(e))) }
    }

    /** A key that can't be read because the keyring doesn't answer says so ([SecretsUnavailable]); it isn't missing. */
    fun key(server: String): String? = read("key.$server", passOn = true)

    fun deleteKey(server: String) = remove("key.$server")

    /** Removes the keys of servers that aren't there: what a removal left that couldn't be written (a full disk). */
    fun keepOnlyKeysOf(servers: Collection<String>) {
        for (a in secrets.accounts()) if (a.startsWith("key.") && a.removePrefix("key.") !in servers) remove(a)
    }

    fun setAWS(k: AWSKey) {
        try { save("aws", json.encodeToString(AWSKey.serializer(), k)) }
        catch (e: Exception) { throw StoreError.Failed(tr("Couldn't save the Lightsail key: %@", why(e))) }
    }

    fun aws(): AWSKey? = read("aws")?.let { runCatching { json.decodeFromString(AWSKey.serializer(), it) }.getOrNull() }

    fun deleteAWS() = remove("aws")

    fun setToken(token: String, p: CloudProvider) {
        try { save("cloud.${p.name}", token) }
        catch (e: Exception) { throw StoreError.Failed(if (p.isKeyed) tr("Couldn't save the %@ key: %@", p.label, why(e)) else tr("Couldn't save the %@ token: %@", p.label, why(e))) }
    }

    fun token(p: CloudProvider): String? = read("cloud.${p.name}")

    fun deleteToken(p: CloudProvider) = remove("cloud.${p.name}")

    /** A locked keyring reads as nothing, as a Keychain item does before the first unlock. */
    private fun read(account: String, passOn: Boolean = false): String? {
        known[account]?.let { return it.orElse(null) }
        return try { secrets.get(account).also { known[account] = java.util.Optional.ofNullable(it) } }
        catch (e: SecretsUnavailable) { if (passOn) throw e else null }
        catch (_: Exception) { null }
    }
    private fun remove(account: String) { known.remove(account); try { secrets.remove(account) } catch (_: Exception) {} }
    private fun save(account: String, value: String) { known.remove(account); secrets.set(account, value); known[account] = java.util.Optional.of(value) }
}

package local.vpnsync.store

// The iPhone's Keychain (ios/VPNSyncPhone/Model/Keychain.swift) on the platform's secret store: each server's private
// key, the Lightsail key and the API tokens of Hetzner, DigitalOcean and Vultr. Accounts as Platform.kt names them:
// key.<server>, aws, cloud.<provider>. Never logged, never shown.

import kotlinx.serialization.json.Json
import local.vpnsync.cloud.AWSKey
import local.vpnsync.cloud.CloudProvider
import local.vpnsync.model.StoreError
import local.vpnsync.platform.Secrets
import local.vpnsync.tr

class Keychain(private val secrets: Secrets) {
    private val json = Json { ignoreUnknownKeys = true }

    /** What the store refused with, without the secret: its message, else its kind. */
    private fun why(e: Exception): String = e.message?.takeIf { it.isNotBlank() } ?: e.javaClass.simpleName

    fun setKey(pem: String, server: String) {
        try { secrets.set("key.$server", pem) }
        catch (e: Exception) { throw StoreError.Failed(tr("Couldn't save the key for %@: %@", server, why(e))) }
    }

    fun key(server: String): String? = read("key.$server")

    fun deleteKey(server: String) = remove("key.$server")

    fun setAWS(k: AWSKey) {
        try { secrets.set("aws", json.encodeToString(AWSKey.serializer(), k)) }
        catch (e: Exception) { throw StoreError.Failed(tr("Couldn't save the Lightsail key: %@", why(e))) }
    }

    fun aws(): AWSKey? = read("aws")?.let { runCatching { json.decodeFromString(AWSKey.serializer(), it) }.getOrNull() }

    fun deleteAWS() = remove("aws")

    fun setToken(token: String, p: CloudProvider) {
        try { secrets.set("cloud.${p.name}", token) }
        catch (e: Exception) { throw StoreError.Failed(tr("Couldn't save the %@ token: %@", p.label, why(e))) }
    }

    fun token(p: CloudProvider): String? = read("cloud.${p.name}")

    fun deleteToken(p: CloudProvider) = remove("cloud.${p.name}")

    /** A locked keyring reads as nothing, as a Keychain item does before the first unlock. */
    private fun read(account: String): String? = try { secrets.get(account) } catch (_: Exception) { null }
    private fun remove(account: String) { try { secrets.remove(account) } catch (_: Exception) {} }
}

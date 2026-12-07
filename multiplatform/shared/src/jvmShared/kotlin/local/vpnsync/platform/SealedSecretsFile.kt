package local.vpnsync.platform

import java.io.File
import java.io.FileOutputStream
import java.nio.file.FileSystems
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.nio.file.attribute.PosixFilePermissions
import java.util.Base64
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

/**
 * Secrets in one JSON file, each sealed on its own with AES-256-GCM under a key that is kept elsewhere (the Android
 * Keystore, or a key file next to it on a desktop without a keyring):
 *
 *     {"version":1,"secrets":{"key.tokyo":"base64(iv ‖ ciphertext ‖ tag)", …}}
 *
 * Every value gets a fresh IV (the cipher makes it), and the account's name is the associated data, so a sealed
 * value moved to another account doesn't open. The file is written whole through a temporary file and moved into
 * place, so a crash never leaves half of it.
 *
 * When the key is gone ([KeySource.existing] gives null) or a value doesn't open with it, the values can never be
 * read again: they are dropped, and [lost] says so. Any other failure (a Keystore that doesn't answer this time)
 * drops nothing.
 */
open class SealedSecretsFile(private val file: File, private val keys: KeySource) {
    interface KeySource {
        /** The key, or null when there is none (never made, or gone); throws when it can't be got now. */
        fun existing(): SecretKey?
        /** Makes the key (there is none). */
        fun create(): SecretKey
    }

    private val lock = Any()
    private val sealed: MutableMap<String, String>
    @Volatile var lost: Boolean = false
        private set

    init {
        val (map, damaged) = read()
        sealed = map
        if (damaged) {
            lost = true
            // kept aside for a look, not read again
            file.renameTo(File(file.parentFile, file.name + ".damaged"))
        }
        if (sealed.isNotEmpty()) {
            val gone = try { keys.existing() == null } catch (_: Exception) { false }
            if (gone) {
                lost = true
                sealed.clear()
                try { write() } catch (_: Exception) {}
            }
        }
    }

    /** The accounts that have a value (whether or not it can still be opened). */
    fun accounts(): Set<String> = synchronized(lock) { sealed.keys.toSet() }

    fun get(account: String): String? = synchronized(lock) {
        val box = sealed[account]?.let { decode(it) } ?: return null
        val key = try {
            keys.existing()
        } catch (_: Exception) {
            lost = true
            return null
        }
        if (key == null) {
            drop(account)
            return null
        }
        if (box.size < IV + TAG) {
            drop(account)
            return null
        }
        val plain = try {
            Cipher.getInstance(CIPHER).run {
                init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(TAG * 8, box, 0, IV))
                updateAAD(account.encodeToByteArray())
                doFinal(box, IV, box.size - IV)
            }
        } catch (_: AEADBadTagException) {
            drop(account)
            return null
        } catch (_: Exception) {
            lost = true
            return null
        } finally {
            box.fill(0)
        }
        try {
            return plain.decodeToString()
        } finally {
            plain.fill(0)
        }
    }

    /** Throws when the key can't be made or used, or the file can't be written. */
    fun set(account: String, value: String) = synchronized(lock) {
        val key = keys.existing() ?: keys.create()
        val plain = value.encodeToByteArray()
        val box = try {
            Cipher.getInstance(CIPHER).run {
                init(Cipher.ENCRYPT_MODE, key)              // the cipher picks a fresh random IV
                updateAAD(account.encodeToByteArray())
                val out = doFinal(plain)
                val iv = iv
                check(iv != null && iv.size == IV) { "unexpected IV" }
                iv + out
            }
        } finally {
            plain.fill(0)
        }
        sealed[account] = Base64.getEncoder().encodeToString(box)
        box.fill(0)
        write()
    }

    fun remove(account: String) = synchronized(lock) {
        if (sealed.remove(account) != null) write()
    }

    private fun drop(account: String) {
        lost = true
        sealed.remove(account)
        try { write() } catch (_: Exception) {}
    }

    /** The values, and whether the file was there but couldn't be read. */
    private fun read(): Pair<MutableMap<String, String>, Boolean> {
        if (!file.exists()) return mutableMapOf<String, String>() to false
        return try {
            val obj = Json.parseToJsonElement(file.readText()).jsonObject
            require(obj["version"]?.jsonPrimitive?.int == 1)
            val map = obj["secrets"]!!.jsonObject.mapValues { it.value.jsonPrimitive.content }.toMutableMap()
            map to false
        } catch (_: Exception) {
            mutableMapOf<String, String>() to true
        }
    }

    private fun write() {
        val text = JsonObject(mapOf(
            "version" to JsonPrimitive(1),
            "secrets" to JsonObject(sealed.toSortedMap().mapValues { JsonPrimitive(it.value) }),
        )).toString()
        writePrivately(file, text.encodeToByteArray())
    }

    private fun decode(s: String): ByteArray? = try { Base64.getDecoder().decode(s) } catch (_: IllegalArgumentException) { null }

    companion object {
        private const val CIPHER = "AES/GCM/NoPadding"
        private const val IV = 12
        private const val TAG = 16

        private val posix = "posix" in FileSystems.getDefault().supportedFileAttributeViews()

        /**
         * Writes [bytes] to [file] through a temporary file in the same folder that only this user can read
         * (0600 where the system has POSIX permissions), synced to disk, then moved over the old one.
         */
        fun writePrivately(file: File, bytes: ByteArray) {
            val dir = file.absoluteFile.parentFile ?: throw java.io.IOException("no folder for ${file.name}")
            dir.mkdirs()
            val tmp = File(dir, ".${file.name}.${System.nanoTime()}.tmp").toPath()
            try {
                createPrivate(tmp)
                FileOutputStream(tmp.toFile()).use { out ->
                    out.write(bytes)
                    out.fd.sync()
                }
                try {
                    Files.move(tmp, file.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
                } catch (_: java.nio.file.AtomicMoveNotSupportedException) {
                    Files.move(tmp, file.toPath(), StandardCopyOption.REPLACE_EXISTING)
                }
            } finally {
                Files.deleteIfExists(tmp)
            }
        }

        /** A new empty file only this user can read and write (0600 where there are POSIX permissions). */
        fun createPrivate(path: java.nio.file.Path) {
            if (posix) {
                try {
                    Files.createFile(path, PosixFilePermissions.asFileAttribute(PosixFilePermissions.fromString("rw-------")))
                    return
                } catch (_: UnsupportedOperationException) {}
            }
            Files.createFile(path)
        }
    }
}

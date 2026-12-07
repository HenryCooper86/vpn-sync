package local.vpnsync.platform

import java.io.File
import java.nio.file.FileSystems
import java.nio.file.Files
import java.nio.file.attribute.PosixFilePermissions
import java.util.Base64
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

class FileSecretsTest {
    private val dir: File = Files.createTempDirectory("vpnsync-secrets").toFile()
    private val posix = "posix" in FileSystems.getDefault().supportedFileAttributeViews()
    private val pem = "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQ…\n-----END OPENSSH PRIVATE KEY-----\n"

    private fun sealed(): Map<String, String> =
        Json.parseToJsonElement(File(dir, "secrets.json").readText()).jsonObject["secrets"]!!.jsonObject.mapValues { it.value.jsonPrimitive.content }

    @Test fun roundTrip() {
        val s = FileSecrets(dir)
        assertNull(s.get("key.tokyo"))
        s.set("key.tokyo", pem)
        s.set("cloud.hetzner", "token-1")
        s.set("aws", """{"id":"AKIA…","secret":"…"}""")
        assertEquals(pem, s.get("key.tokyo"))
        assertTrue(s.weaker)
        assertFalse(s.lost)

        // a new start reads them back
        val again = FileSecrets(dir)
        assertEquals(pem, again.get("key.tokyo"))
        assertEquals("token-1", again.get("cloud.hetzner"))
        again.set("cloud.hetzner", "token-2")
        again.remove("aws")
        assertEquals("token-2", FileSecrets(dir).get("cloud.hetzner"))
        assertNull(FileSecrets(dir).get("aws"))
        assertFalse(FileSecrets(dir).lost)
    }

    @Test fun nothingInTheClear() {
        val s = FileSecrets(dir)
        s.set("key.tokyo", pem)
        s.set("key.osaka", pem)
        val text = File(dir, "secrets.json").readText()
        assertFalse("OPENSSH" in text)
        assertFalse(Base64.getEncoder().encodeToString(pem.encodeToByteArray()).take(20) in text)
        // a fresh IV for each: the same value seals differently
        val boxes = sealed()
        assertNotEquals(boxes["key.tokyo"], boxes["key.osaka"])
        s.set("key.tokyo", pem)
        assertNotEquals(boxes["key.tokyo"], sealed()["key.tokyo"])
        assertEquals(32, File(dir, "secrets.key").length())
    }

    @Test fun onlyThisUserCanRead() {
        if (!posix) return
        val s = FileSecrets(dir)
        s.set("key.tokyo", pem)
        for (name in listOf("secrets.json", "secrets.key")) {
            assertEquals("rw-------", PosixFilePermissions.toString(Files.getPosixFilePermissions(File(dir, name).toPath())), name)
        }
        // still so after it's rewritten
        s.set("cloud.vultr", "t")
        assertEquals("rw-------", PosixFilePermissions.toString(Files.getPosixFilePermissions(File(dir, "secrets.json").toPath())))
        assertTrue(dir.listFiles()!!.none { it.name.endsWith(".tmp") })
    }

    @Test fun aValueMovedToAnotherAccountDoesNotOpen() {
        FileSecrets(dir).apply { set("key.tokyo", pem); set("key.osaka", "other") }
        val boxes = sealed().toMutableMap()
        boxes["key.osaka"] = boxes["key.tokyo"]!!
        File(dir, "secrets.json").writeText(JsonObject(mapOf("version" to JsonPrimitive(1),
            "secrets" to JsonObject(boxes.mapValues { JsonPrimitive(it.value) }))).toString())
        val s = FileSecrets(dir)
        assertEquals(pem, s.get("key.tokyo"))
        assertNull(s.get("key.osaka"))
        assertTrue(s.lost)
    }

    @Test fun aDamagedFileIsMissingNotACrash() {
        FileSecrets(dir).set("key.tokyo", pem)
        File(dir, "secrets.json").writeText("{\"version\":1,\"secrets\":{\"key.tokyo\":")
        val s = FileSecrets(dir)
        assertNull(s.get("key.tokyo"))
        assertTrue(s.lost)
        assertTrue(File(dir, "secrets.json.damaged").exists())
        // saving works again
        s.set("key.tokyo", pem)
        assertEquals(pem, FileSecrets(dir).get("key.tokyo"))
        assertFalse(FileSecrets(dir).lost)
    }

    @Test fun aDamagedValueIsMissing() {
        FileSecrets(dir).apply { set("key.tokyo", pem); set("key.osaka", pem) }
        val boxes = sealed().toMutableMap()
        val bytes = Base64.getDecoder().decode(boxes["key.tokyo"]!!)
        bytes[bytes.size - 1] = (bytes[bytes.size - 1].toInt() xor 1).toByte()
        boxes["key.tokyo"] = Base64.getEncoder().encodeToString(bytes)
        boxes["key.short"] = "AAAA"
        boxes["key.notbase64"] = "%%%"
        File(dir, "secrets.json").writeText(JsonObject(mapOf("version" to JsonPrimitive(1),
            "secrets" to JsonObject(boxes.mapValues { JsonPrimitive(it.value) }))).toString())
        val s = FileSecrets(dir)
        assertNull(s.get("key.tokyo"))
        assertNull(s.get("key.short"))
        assertNull(s.get("key.notbase64"))
        assertEquals(pem, s.get("key.osaka"))
        assertTrue(s.lost)
    }

    @Test fun aLostKeyFileLosesTheSecrets() {
        FileSecrets(dir).set("key.tokyo", pem)
        File(dir, "secrets.key").delete()
        val s = FileSecrets(dir)
        assertTrue(s.lost)
        assertNull(s.get("key.tokyo"))
        // a new key, and the new secret opens
        s.set("key.tokyo", "new")
        assertEquals("new", FileSecrets(dir).get("key.tokyo"))
    }

    @Test fun aDamagedKeyFile() {
        FileSecrets(dir).set("key.tokyo", pem)
        File(dir, "secrets.key").writeBytes(ByteArray(7))
        val s = FileSecrets(dir)
        assertNull(s.get("key.tokyo"))
        assertTrue(s.lost)
    }

    @Test fun aNewerFileIsNotRead() {
        File(dir, "secrets.json").writeText("""{"version":2,"secrets":{}}""")
        assertTrue(FileSecrets(dir).lost)
    }

    @Test fun saveFailsLoudly() {
        val s = FileSecrets(dir)
        // the folder is a file: nothing can be written
        val blocked = File(dir, "blocked").apply { writeText("") }
        val t = FileSecrets(blocked)
        assertFailsWith<Exception> { t.set("key.tokyo", pem) }
        s.set("key.tokyo", pem)
    }
}

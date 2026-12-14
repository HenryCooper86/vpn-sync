package local.vpnsync.platform

import java.io.File
import java.nio.file.Files
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** A keyring in memory; [answers] false is one that's there and doesn't work (locked, no session bus). */
class FakeKeyring(var answers: Boolean = true) : KeyringAccess {
    val items = mutableMapOf<Pair<String, String>, String>()
    override fun get(service: String, account: String): String? = if (answers) items[service to account] else null
    override fun set(service: String, account: String, value: String) {
        if (!answers) throw IllegalStateException("locked")
        items[service to account] = value
    }
    override fun delete(service: String, account: String) { items.remove(service to account) }
    override val where = "fake keyring"
}

class DesktopSecretsTest {
    private val dir: File = Files.createTempDirectory("vpnsync-choose").toFile()
    private val record get() = File(dir, DesktopSecrets.RECORD)

    @Test fun theKeyringWhenItWorks() {
        val k = FakeKeyring()
        val s = DesktopSecrets.choose(dir, "linux") { k }
        assertIs<KeyringSecrets>(s)
        assertFalse(s.weaker)
        assertTrue(k.items.isEmpty(), "the probe leaves nothing")
        assertFalse(record.exists(), "nothing is recorded before a secret is saved")
        s.set("key.tokyo", "pem")
        assertEquals("pem", k.items["VPN Sync" to "key.tokyo"])
        assertEquals("keyring", record.readText().trim())
    }

    @Test fun theFileWithoutAKeyring() {
        val s = DesktopSecrets.choose(dir, "linux") { null }
        assertIs<FileSecrets>(s)
        assertTrue(s.weaker)
    }

    @Test fun theFileWhenTheKeyringDoesNotAnswer() {
        assertIs<FileSecrets>(DesktopSecrets.choose(dir, "linux") { FakeKeyring(answers = false) })
    }

    @Test fun secretsInTheFileStayThere() {
        DesktopSecrets.choose(dir, "linux") { null }.set("key.tokyo", "pem")
        // a keyring turns up later: the secrets are still read from the file
        val s = DesktopSecrets.choose(dir, "linux") { FakeKeyring() }
        assertIs<FileSecrets>(s)
        assertEquals("pem", s.get("key.tokyo"))
    }

    @Test fun aRecordedKeyringIsNeverQuietlyTheFile() {
        val k = FakeKeyring()
        DesktopSecrets.choose(dir, "linux") { k }.set("key.tokyo", "pem")
        k.answers = false
        val s = DesktopSecrets.choose(dir, "linux") { k }
        assertIs<KeyringSecrets>(s)
        assertNull(s.get("key.tokyo"))
        assertFailsWith<Exception> { s.set("key.osaka", "pem") }
        val gone = DesktopSecrets.choose(dir, "linux") { null }
        assertIs<KeyringSecrets>(gone)
        assertFailsWith<Exception> { gone.set("key.osaka", "pem") }
        assertFalse(File(dir, FileSecrets.FILE).exists())
    }

    /** A keyring that isn't there at start isn't "no keys": reading says it isn't answering, and it's tried again later. */
    @Test fun aKeyringThatDoesntAnswerSaysSoAndIsTriedAgain() {
        var now = 0L
        var keyring: KeyringAccess? = null
        var opened = 0
        val s = KeyringSecrets(DesktopSecrets.Reopening({ opened++; keyring }, pause = 5_000, clock = { now }))
        val e = assertFailsWith<SecretsUnavailable> { s.get("key.tokyo") }
        assertEquals("The system's keyring isn't answering.", e.message)
        assertFailsWith<SecretsUnavailable> { s.get("key.tokyo") }
        assertEquals(1, opened, "not asked again at once")
        keyring = FakeKeyring().also { it.items[KeyringSecrets.SERVICE to "key.tokyo"] = "pem" }
        now = 4_999
        assertFailsWith<SecretsUnavailable> { s.get("key.tokyo") }
        now = 5_000
        assertEquals("pem", s.get("key.tokyo"), "the keyring is there now")
        assertEquals(2, opened)
        assertEquals("fake keyring", s.where)
    }

    @Test fun windowsKeepsLongValuesInParts() {
        val k = FakeKeyring()
        val s = KeyringSecrets(k, partSize = KeyringSecrets.WINDOWS_PART)
        val rsa = "-----BEGIN OPENSSH PRIVATE KEY-----\n" + "A".repeat(3300) + "\n-----END OPENSSH PRIVATE KEY-----\n"
        s.set("key.tokyo", rsa)
        assertTrue(k.items.values.all { it.length <= KeyringSecrets.WINDOWS_PART })
        assertEquals(4, k.items.size)                  // the header and three parts
        assertEquals(rsa, s.get("key.tokyo"))
        // shorter again: the parts go
        s.set("key.tokyo", "short")
        assertEquals("short", s.get("key.tokyo"))
        assertEquals(1, k.items.size)
        s.set("key.tokyo", rsa)
        s.remove("key.tokyo")
        assertTrue(k.items.isEmpty())
        assertNull(s.get("key.tokyo"))
    }

    /** A server whose name looks like a part's ("Tokyo#1") is a server of its own, and leaves Tokyo's parts alone. */
    @Test fun aNameLikeAPartIsntOne() {
        val k = FakeKeyring()
        val s = KeyringSecrets(k, partSize = 10)
        val long = "0123456789abcdefghij-"
        s.set("key.Tokyo", long)
        s.set("key.Tokyo#1", "other")
        assertEquals(long, s.get("key.Tokyo"))
        s.remove("key.Tokyo#1")
        assertEquals(long, s.get("key.Tokyo"))
        assertNull(s.get("key.Tokyo#1"))
    }

    @Test fun aMissingPartIsAMissingValue() {
        val k = FakeKeyring()
        val s = KeyringSecrets(k, partSize = 10)
        s.set("aws", "0123456789abcdefghij-")
        k.items.remove(KeyringSecrets.PART_SERVICE to "aws#2")
        assertNull(s.get("aws"))
    }
}

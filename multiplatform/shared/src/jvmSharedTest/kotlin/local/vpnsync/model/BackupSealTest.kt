package local.vpnsync.model

import java.io.File
import java.util.Base64
import kotlin.test.Test
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

/** The backup file: one made by the command opens here, one sealed here opens with the command's own BACKUP_PY. */
class BackupSealTest : ModelTest() {
    /** A backup made by `vpn-sync backup` itself (its BACKUP_PY, with the passphrase below) from the tar.gz of the next line (tests/test_ios.swift has the same). */
    private val command = Base64.getDecoder().decode("VlBOU1lOQy1CQUNLVVAgMQqy1P1t/CgZ3LLPnNCinwpHU2FsdGVkX18bMuOXrkftEhyXN2lrtyLspnpOOl0m9dzCbhOWLj7Kxm2c+1jtlV28GziE55VH6fRNQmAH49RvMtjiuM4bipX6PeOIcmnqPTzQrYVDvntWnDkIT9HoSl35v0F3oan+QmlDnvevYCayWpRanrNAMfhYHLUGBN8IVYXVzOYFmD2N+aLPLEkwsucvgkblp3eUb1JKYWDckUWOrrgmYvMB/VRolq1MVoQHlClrXT4AMVOmUYhts43FKKIGntjB8yNgKNKZaSBXI4Nnmg312+hrwAiN+Q5DQj3mlaMl6Dpe")
    private val plain = Base64.getDecoder().decode("H4sICKANImsC/3BsYWluLnRnegDt00EOgjAQQNGuOUUvAJnW0upxCNRAgoUAen4J7nQtRv1vM8nMcvIvVerOcV7UG8nKO7fN1fNcj14ZV1oXgrhtH0qxSovawXVeqklr9afqKVZLbLQV63Njc+OzmJpx6NKizelYlKYwIkXImnjr6qjHdkgxU/gRj7fO6qP9y0v/ByP0v4c29v1AzwAAAAAAAAAAAAAAAF/rDuUHlhsAKAAA")
    private val pass = "correct horse battery"

    @Test fun theCommandsOwnBackupIsWhole() = check("whole", BackupSeal.isWholeBackup(plain), true)

    @Test fun opensWhatTheCommandSealed() = check("opens", BackupSeal.open(command, pass).contentEquals(plain), true)

    @Test fun refusesWhatItShould() {
        assertFailsWith<BackupSeal.Failure.WrongPassphrase> { BackupSeal.open(command, "correct horse batterY") }
        val bent = command.copyOf().also { it[40] = (it[40].toInt() xor 1).toByte() }
        assertFailsWith<BackupSeal.Failure.WrongPassphrase> { BackupSeal.open(bent, pass) }
        assertFailsWith<BackupSeal.Failure.WrongPassphrase> { BackupSeal.open(command.copyOf(command.size - 1), pass) }
        assertFailsWith<BackupSeal.Failure.NotABackup> { BackupSeal.open("hello".toByteArray(), "x") }
        assertFailsWith<BackupSeal.Failure.NotABackup> { BackupSeal.open(command.copyOf(30), pass) }
        // what isn't a backup isn't sealed
        assertFailsWith<BackupSeal.Failure.NotWhole> { BackupSeal.seal(plain.copyOf(60), "long enough pass") }
        assertFailsWith<BackupSeal.Failure.NotWhole> { BackupSeal.seal("hello, not a backup, but long enough".toByteArray(), "long enough pass") }
        val badTrailer = plain.copyOf().also { it[it.size - 9] = (it[it.size - 9].toInt() xor 1).toByte() }
        assertTrue(!BackupSeal.isWholeBackup(badTrailer))
    }

    @Test fun sealsAndOpensAgain() {
        val word = "pässword with spaces 口令"
        val sealed = BackupSeal.seal(plain, word)
        assertTrue(sealed.copyOf(BackupFile.magic.size).contentEquals(BackupFile.magic) && sealed.size > BackupFile.magic.size + 48)
        assertTrue(BackupSeal.open(sealed, word).contentEquals(plain))
        assertTrue(!BackupSeal.seal(plain, word).contentEquals(sealed), "a salt each")
        assertTrue(String(sealed, Charsets.ISO_8859_1).indexOf("198.51.100.7") < 0)
    }

    /** What was sealed here opens with the command's own BACKUP_PY, and what it sealed opens here (needs bash, python3 and openssl). */
    @Test fun theCommandOpensWhatWasSealedHere() {
        val script = File(repoRoot, "vpn-sync").readText()
        val py = script.substringAfter("BACKUP_PY='").substringBefore("'\n")
        val tools = listOf("bash", "python3", "openssl").all { t -> System.getenv("PATH").split(File.pathSeparator).any { File(it, t).canExecute() } }
        if (!tools) return
        val word = "pässword with spaces 口令"
        val sealed = BackupSeal.seal(plain, word)
        fun runPy(op: String, input: ByteArray): ByteArray {
            val p = ProcessBuilder("bash", "-c", "python3 -I -c \"\$PY\" $op 3< <(printf '%s\\n' \"\$PASS\")")
                .also { it.environment()["PY"] = py; it.environment()["PASS"] = word }.redirectError(ProcessBuilder.Redirect.INHERIT).start()
            Thread { p.outputStream.use { it.write(input) } }.start()
            val out = p.inputStream.readBytes()
            check(" exits 0", p.waitFor(), 0)
            return out
        }
        assertTrue(runPy("open", sealed).contentEquals(plain), "the command opens it")
        val theirs = runPy("seal", plain)
        assertTrue(BackupSeal.open(theirs, word).contentEquals(plain), "and we open theirs")
    }
}

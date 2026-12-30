package local.vpnsync.store

import kotlin.test.Test
import kotlin.test.assertTrue
import kotlinx.coroutines.async
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runCurrent
import local.vpnsync.model.AlertsSetup
import local.vpnsync.model.BackupSeal
import local.vpnsync.model.DemoAnswers
import local.vpnsync.model.DynamicDNS
import local.vpnsync.model.SSHError
import local.vpnsync.model.ServerGuard
import local.vpnsync.model.ServerPrivacy
import local.vpnsync.model.StoreError
import local.vpnsync.model.check
import local.vpnsync.model.toolsTooOld

/** The server care flows on a fake server: what is sent (secrets only over stdin), failures, a lost answer, old tools. */
@OptIn(kotlinx.coroutines.ExperimentalCoroutinesApi::class)
class ServerCareTest : StoreTest() {
    private fun asked() = connector.opened.flatMap { it.runs }
    private fun inputs() = connector.opened.flatMap { it.inputs.entries }.associate { it.key to it.value.decodeToString() }
    private val audit = "AUDIT\twarn\tssh_password\tSSH password login is enabled\nAUDIT\tok\tfail2ban\tfail2ban active (3 SSH IPs banned total)\n"

    private suspend fun kotlinx.coroutines.test.TestScope.tokyo(): Store = store().also { it.importExported(listOf(exported("Tokyo"))) }

    // MARK: the privacy switches

    private fun privacyLines(logs: String = "off", provider: String = "quad9") =
        "PRIVACY\tapart\ton\tsame\t-\nPRIVACY\tdns\ton\t$provider\t-\nPRIVACY\tlogs\t$logs\t1\t-\nPRIVACY\tinternals\ton\t-\t-\n"

    @Test fun theSwitchesAreReadAndChanged() = storeTest {
        val s = tokyo(); val care = ServerCare()
        connector.answers["vpn-privacy status"] = ok(privacyLines())
        care.loadPrivacy("Tokyo", s)
        check("read", care.privacy?.onCount, 3)
        check("the command", asked().last { "vpn-privacy" in it }, "sudo -n /usr/local/sbin/vpn-privacy status")
        connector.answers["vpn-privacy logs"] = ok(privacyLines("on"))
        connector.takes = { if ("vpn-privacy logs" in it) 5_000L else 0L }
        val job = async { care.setPrivacy(ServerPrivacy.Key.logs, true, "Tokyo", s) }
        runCurrent()
        check("moved at once", care.privacy?.get(ServerPrivacy.Key.logs)?.on to care.privacyChanging, true to ServerPrivacy.Key.logs)
        care.setPrivacy(ServerPrivacy.Key.apart, false, "Tokyo", s)
        care.loadPrivacy("Tokyo", s)
        check("the others wait", asked().filter { "vpn-privacy apart" in it || "vpn-privacy status" in it }.size, 1)
        advanceTimeBy(6_000); runCurrent()
        job.await()
        check("done", care.privacyChanging to care.privacyFailed, null to null)
        check("with the days it had", asked().last(), "sudo -n /usr/local/sbin/vpn-privacy logs 1")
        connector.answers["vpn-privacy apart"] = ok(privacyLines("on"))
        care.setPrivacy(ServerPrivacy.Key.apart, true, "Tokyo", s, samePerson = false)
        check("one person's", asked().last(), "sudo -n /usr/local/sbin/vpn-privacy apart on --same-person off")
    }

    @Test fun aRefusedSwitchGoesBack() = storeTest {
        val s = tokyo(); val care = ServerCare()
        connector.answers["vpn-privacy status"] = ok(privacyLines())
        care.loadPrivacy("Tokyo", s)
        connector.answers["vpn-privacy dns"] = ok("", 1, "vpn-privacy: Mullvad doesn't answer this server over TLS (port 853)\n  everything is as it was\n  (really)")
        care.setPrivacy(ServerPrivacy.Key.dns, true, "Tokyo", s, choice = "mullvad")
        check("as it was", care.privacy?.provider, "quad9")
        check("why", care.privacyFailed, PrivacyFailure(ServerPrivacy.Key.dns, "Mullvad doesn't answer this server, so nothing was changed. Try another provider."))
        care.loadPrivacy("Tokyo", s)
        check("forgotten on the next reading", care.privacyFailed, null)
    }

    @Test fun aSwitchWhoseAnswerWasLostIsReadBack() = storeTest {
        val s = tokyo(); val care = ServerCare()
        connector.answers["vpn-privacy status"] = ok(privacyLines())
        care.loadPrivacy("Tokyo", s)
        connector.before = { if ("vpn-privacy logs" in it) { connector.answers["vpn-privacy status"] = ok(privacyLines("on")); throw SSHError.Closed } }
        care.setPrivacy(ServerPrivacy.Key.logs, true, "Tokyo", s)
        check("done all the same", care.privacy?.get(ServerPrivacy.Key.logs)?.on to care.privacyFailed, true to null)
        connector.before = { if ("vpn-privacy internals" in it) throw SSHError.Timeout }
        care.setPrivacy(ServerPrivacy.Key.internals, false, "Tokyo", s)
        check("not done: back, and said", care.privacy?.get(ServerPrivacy.Key.internals)?.on to care.privacyFailed?.why, true to SSHError.Timeout.message)
        connector.before = { if ("vpn-privacy" in it) throw SSHError.Closed }
        care.setPrivacy(ServerPrivacy.Key.internals, false, "Tokyo", s)
        check("can't be read either: as it was", care.privacy?.get(ServerPrivacy.Key.internals)?.on to care.privacyChanging, true to null)
    }

    @Test fun privacyOnOldToolsAndBadAnswers() = storeTest {
        val s = tokyo(); val care = ServerCare()
        connector.answers["vpn-privacy"] = ok("", 127, "bash: vpn-privacy: command not found")
        care.loadPrivacy("Tokyo", s)
        check("too old", Triple(care.privacy, care.privacyNeedsTools, care.privacyNote), Triple(null, true, toolsTooOld("Tokyo")))
        connector.answers["vpn-privacy"] = ok("garbage")
        care.loadPrivacy("Tokyo", s)
        check("unreadable", care.privacyNeedsTools to care.privacyNote, false to "The server's answer couldn't be read.")
    }

    @Test fun theSampleServersSwitchesAreKept() = storeTest {
        DemoAnswers.reset()
        val s = store(demo = true); val care = ServerCare()
        try {
            care.loadPrivacy("Tokyo", s)
            check("three on", care.privacy?.onCount, 3)
            care.setPrivacy(ServerPrivacy.Key.logs, true, "Tokyo", s, choice = "7")
            care.setPrivacy(ServerPrivacy.Key.dns, true, "Tokyo", s, choice = "mullvad")
            care.setPrivacy(ServerPrivacy.Key.apart, true, "Tokyo", s, samePerson = false)
            val again = ServerCare()
            again.loadPrivacy("Tokyo", s)
            check("remembered", again.privacy?.let { "${it.onCount} ${it.days} ${it.provider} ${it.samePerson}" }, "4 7 mullvad false")
            again.loadPrivacy("Frankfurt", s)
            check("each server's own", again.privacy?.onCount, 3)
            again.loadPrivacy(DemoAnswers.oldTools, s)
            check("the old one", again.privacyNeedsTools, true)
        } finally { DemoAnswers.reset() }
    }

    @Test fun theAuditAndTheHardeningOfIt() = storeTest {
        val s = tokyo(); val care = ServerCare()
        connector.answers["vpn-audit"] = ok(audit)
        check("no error", care.audit("Tokyo", s), null)
        check("the command", asked().last { "vpn-audit" in it }.trim(), "sudo -n /usr/local/sbin/vpn-audit")
        check("found", care.findings?.size, 2)
        connector.answers["vpn-audit"] = ok(audit.replace("warn", "ok"))
        check("hardened", care.audit("Tokyo", s, harden = true), null)
        check("the command's flag", asked().last { "vpn-audit" in it }, "sudo -n /usr/local/sbin/vpn-audit --harden")
        check("fewer to look at", local.vpnsync.model.SecurityAudit.problems(care.findings!!), 0)
    }

    @Test fun anAuditThatCantBeReadOrFails() = storeTest {
        val s = tokyo(); val care = ServerCare()
        connector.answers["vpn-audit"] = ok("garbage")
        check("said", care.audit("Tokyo", s), "The server's answer couldn't be read.")
        check("also in the card", care.auditNote, "The server's answer couldn't be read.")
        connector.answers["vpn-audit"] = ok("", 1, "vpn-audit: no")
        check("a failure", care.audit("Tokyo", s), "no")
        connector.answers["vpn-audit"] = ok("", 127, "bash: vpn-audit: command not found")
        check("old tools", care.audit("Tokyo", s), toolsTooOld("Tokyo"))
    }

    @Test fun alertsGoOverStdinAndOnlyThere() = storeTest {
        val s = tokyo(); val care = ServerCare()
        connector.answers["vpn-notify status"] = ok("NOTIFY\ton\ttelegram\tTokyo\t0\t-\n")
        val r = care.setUpAlerts(AlertsSetup.Kind.telegram, "", "123456:SECRET-TOKEN", "42", "en", "Tokyo", s)
        check("went well", r.ok, true)
        check("what was sent", inputs().entries.first { "vpn-notify set" in it.key }.value.contains("SECRET-TOKEN"), true)
        check("no command line has it", asked().none { "SECRET" in it }, true)
        check("a test was sent", asked().any { it.endsWith("vpn-notify test") }, true)
        check("on", care.alerts?.kind, "telegram")
        check("not enough", care.setUpAlerts(AlertsSetup.Kind.ntfy, "http://x", "", "", "en", "Tokyo", s).ok, false)
    }

    @Test fun anAlertsTestThatFailsIsSaid() = storeTest {
        val s = tokyo(); val care = ServerCare()
        connector.answers["vpn-notify status"] = ok("NOTIFY\ton\tntfy\tTokyo\t0\tnope\n")
        connector.answers["vpn-notify test"] = ok("", 1, "vpn-notify: the service answered 404")
        val r = care.testAlerts("Tokyo", s)
        check("said", r, CareResult("the service answered 404", false))
        check("and read again", care.alerts?.error, "nope")
        connector.answers["vpn-notify heartbeat set"] = ok("")
        check("a heartbeat that isn't https", care.setHeartbeat("http://x/y", "Tokyo", s), "The heartbeat is fetched over https: an https:// address is needed.")
        check("a heartbeat", care.setHeartbeat("https://hc-ping.com/secret-uuid", "Tokyo", s), null)
        check("over stdin", inputs().entries.first { "heartbeat set" in it.key }.value, """{"url":"https://hc-ping.com/secret-uuid"}""")
        check("not in a command line", asked().none { "secret-uuid" in it }, true)
        check("stopped", care.setHeartbeat(null, "Tokyo", s), null)
        check("the command", asked().any { it.endsWith("vpn-notify heartbeat off") }, true)
        check("off", care.turnOffAlerts("Tokyo", s), null)
    }

    @Test fun dynamicDNSSetUpWithTheTokenOnStdin() = storeTest {
        val s = tokyo(); val care = ServerCare()
        connector.answers["vpn-ddns status"] = ok("DDNS\toff\n")
        care.loadDDNS("Tokyo", s)
        check("off", care.ddnsKnown && care.ddnsNow == null, true)
        connector.answers["vpn-ddns set"] = ok("")
        connector.answers["vpn-ddns status"] = ok("DDNS\ton\tduckdns\tmytokyo\t1.2.3.4\t1.2.3.4\t0\t-\n")
        var checked = 0
        check("done", care.setDDNS(DynamicDNS.Provider.duckdns, "mytokyo", " tok en\n", "Tokyo", s) { checked++ }, null)
        check("the command", asked().first { "vpn-ddns set" in it }, "sudo -n /usr/local/sbin/vpn-ddns set duckdns 'mytokyo'")
        check("the token went over stdin", inputs().entries.first { "vpn-ddns set" in it.key }.value, "token\n")
        check("not in a command line", asked().none { "token" in it }, true)
        check("its profiles are checked again", checked, 1)
        check("on", care.ddnsNow?.name, "mytokyo")
        check("an invalid name isn't sent", care.setDDNS(DynamicDNS.Provider.duckdns, "a;b", "t", "Tokyo", s), "That name or token can't be used.")
    }

    @Test fun dynamicDNSWithANameOfYourOwnSendsNoToken() = storeTest {
        val s = tokyo(); val care = ServerCare()
        connector.answers["vpn-ddns status"] = ok("DDNS\toff\n")
        care.loadDDNS("Tokyo", s)
        connector.answers["vpn-ddns set"] = ok("")
        connector.answers["vpn-ddns status"] = ok("DDNS\ton\town\tvpn.example.com\t1.2.3.4\t1.2.3.4\t0\t-\n")
        // (a token typed for another provider before this one was chosen stays on the device)
        check("done", care.setDDNS(DynamicDNS.Provider.own, "vpn.example.com", "leftover", "Tokyo", s), null)
        check("the command", asked().first { "vpn-ddns set" in it }, "sudo -n /usr/local/sbin/vpn-ddns set own 'vpn.example.com'")
        check("nothing on stdin", inputs().keys.none { "vpn-ddns set" in it }, true)
        check("on", care.ddnsNow?.let { it.name to it.allGood }, "vpn.example.com" to true)
        check("an invalid name isn't sent", care.setDDNS(DynamicDNS.Provider.own, "vpn", "", "Tokyo", s), "That name or token can't be used.")
    }

    @Test fun aLostAnswerIsReadBack() = storeTest {
        val s = tokyo(); val care = ServerCare()
        connector.answers["vpn-ddns status"] = ok("DDNS\toff\n")
        care.loadDDNS("Tokyo", s)
        connector.before = { if ("vpn-ddns set" in it) { connector.answers["vpn-ddns status"] = ok("DDNS\ton\tduckdns\tmytokyo\t1.2.3.4\t1.2.3.4\t0\t-\n"); throw SSHError.Closed } }
        check("it was done all the same", care.setDDNS(DynamicDNS.Provider.duckdns, "mytokyo", "tok", "Tokyo", s), null)
        check("on", care.ddnsNow?.name, "mytokyo")
        // and when it wasn't
        connector.before = { if ("vpn-ddns off" in it) throw SSHError.Timeout }
        connector.answers["vpn-ddns status"] = ok("DDNS\ton\tduckdns\tmytokyo\t1.2.3.4\t1.2.3.4\t0\t-\n")
        check("not done: said", care.setDDNS(null, "", "", "Tokyo", s), SSHError.Timeout.message)
    }

    @Test fun aFailureIsSaidAndOldToolsToo() = storeTest {
        val s = tokyo(); val care = ServerCare()
        connector.answers["vpn-ddns status"] = ok("DDNS\toff\n")
        connector.answers["vpn-ddns set"] = ok("", 1, "vpn-ddns: token refused")
        care.loadDDNS("Tokyo", s)
        check("said", care.setDDNS(DynamicDNS.Provider.cloudflare, "vpn.example.com", "t", "Tokyo", s), "token refused")
        connector.answers["vpn-notify status"] = ok("", 64, "usage: vpn-notify x")
        care.loadAlerts("Tokyo", s)
        check("old tools", care.alertsNote, toolsTooOld("Tokyo"))
    }

    @Test fun theBackupIsSealedAndOpensAgain() = storeTest {
        val s = tokyo(); val care = ServerCare()
        val plain = java.util.Base64.getDecoder().decode(DemoAnswers.run("Tokyo", "/usr/local/sbin/vpn-backup create").stdout.let { String(java.util.Base64.getEncoder().encode(it)) })
        connector.answers["vpn-backup create"] = local.vpnsync.model.CommandResult(0, plain, "")
        val file = care.backup("Tokyo", "a passphrase here", s)
        check("the command", asked().last { "vpn-backup" in it }, "sudo -n /usr/local/sbin/vpn-backup create")
        check("opens", BackupSeal.open(file, "a passphrase here").contentEquals(plain), true)
        assertTrue(runCatching { BackupSeal.open(file, "another passphrase") }.isFailure)
        connector.answers["vpn-backup create"] = ok("not a backup, but long enough to look at")
        check("a bad answer isn't sealed", runCatching { care.backup("Tokyo", "a passphrase here", s) }.exceptionOrNull() is BackupSeal.Failure.NotWhole, true)
        connector.answers["vpn-backup create"] = ok("", 127, "bash: vpn-backup: command not found")
        check("old tools", runCatching { care.backup("Tokyo", "a passphrase here", s) }.exceptionOrNull()?.message, toolsTooOld("Tokyo"))
        connector.answers["vpn-backup create"] = ok("", 1, "vpn-backup: disk full")
        check("a failure", runCatching { care.backup("Tokyo", "a passphrase here", s) }.exceptionOrNull()?.message, "disk full")
    }

    // MARK: the guard

    private val onLine = "GUARD\ton\t2000\tboth\t100\t2026-12\t0\t0\tpixel-8\n"

    @Test fun theGuardFollowsTheAllowanceWhileItIsOn() = storeTest {
        val s = tokyo()
        val a = local.vpnsync.model.DataAllowance(2.0, 1_000_000_000, 500_000_000, 1000, start.plusSeconds(86400 * 10), start)
        connector.answers["vpn-usage guard"] = ok("GUARD\toff\n")
        s.followGuard("Tokyo", a)
        check("read, off", s.guards["Tokyo"]?.on, false)
        check("nothing passed on", asked().count { "vpn-usage guard" in it }, 1)
    }

    @Test fun turnedOnWithTheAllowanceAndTheKept() = storeTest {
        val s = tokyo()
        check("not without a reading", s.setGuard("Tokyo", listOf("pixel-8")), "The data allowance hasn't been read yet.")
        val a = local.vpnsync.model.DataAllowance(2.0, 1_000_000_000, 500_000_000, 1000, start.plusSeconds(86400 * 10), start)
        s.allowances["Tokyo"] = a
        connector.answers["vpn-usage guard"] = ok(onLine)
        check("done", s.setGuard("Tokyo", listOf("pixel-8", "bad name")), null)
        check("the arguments", asked().last { "vpn-usage guard" in it },
            "sudo -n /usr/local/sbin/vpn-usage guard " + ServerGuard.onArguments(a.allowanceBytes.toLong(), false, 1_500_000_000, listOf("pixel-8")))
        check("on", s.guards["Tokyo"]?.on, true)
        // now each reading is passed on
        s.followGuard("Tokyo", a)
        check("the provider's number", asked().last { "vpn-usage guard" in it }, "sudo -n /usr/local/sbin/vpn-usage guard used 1500000000 2026-12")
        connector.answers["vpn-usage guard"] = ok("GUARD\toff\n")
        check("off", s.setGuard("Tokyo", null), null)
        check("off now", s.guards["Tokyo"]?.on, false)
        check("not changing", s.guardChanging.isEmpty(), true)
    }

    @Test fun aGuardThatFailsOrIsTooOld() = storeTest {
        val s = tokyo()
        s.allowances["Tokyo"] = local.vpnsync.model.DataAllowance(2.0, 1, 1, 1, start.plusSeconds(86400), start)
        connector.answers["vpn-usage guard"] = ok("", 64, "usage: vpn-usage report | pause | resume")
        s.readGuard("Tokyo")
        check("old tools: said where it is", s.guardNotes["Tokyo"], toolsTooOld("Tokyo"))
        check("no switch", s.guards["Tokyo"], null)
        connector.answers["vpn-usage guard"] = ok("", 1, "vpn-usage: refused")
        check("a failure is said", s.setGuard("Tokyo", emptyList()), "refused")
        check("and nothing is left changing", s.guardChanging.isEmpty(), true)
    }

    /** A guard that changes and doesn't say so ([fail]: its answer is lost; else it can't be read), and what became of it. */
    private suspend fun kotlinx.coroutines.test.TestScope.guarded(done: Boolean, fail: Throwable?, readable: Boolean = true): Pair<Store, () -> Int> {
        val s = tokyo()
        s.allowances["Tokyo"] = local.vpnsync.model.DataAllowance(2.0, 1_000_000_000, 500_000_000, 1000, start.plusSeconds(86400 * 10), start)
        var now = "GUARD\toff\n"
        var changed = false
        connector.respond = { c, _ ->
            when {
                "vpn-usage guard on" in c -> { if (done) now = onLine; changed = true; if (fail != null) throw fail; ok("what is this") }
                "vpn-usage guard off" in c -> { if (done) now = "GUARD\toff\n"; changed = true; if (fail != null) throw fail; ok("what is this") }
                "vpn-usage guard status" in c -> if (changed && !readable) throw SSHError.Closed else ok(now)
                else -> null
            }
        }
        s.readGuard("Tokyo")
        return s to { asked().count { "guard status" in it } }
    }

    @Test fun aGuardWhoseAnswerWasLostIsReadAgain() = storeTest {
        for (fail in listOf(SSHError.Timeout, null)) {
            val (s, reads) = guarded(done = true, fail)
            check("on all the same", s.setGuard("Tokyo", listOf("pixel-8")), null)
            check("shown as it is, read again once", s.guards["Tokyo"]?.on to reads(), true to 2)
            check("and off", s.setGuard("Tokyo", null), null)
            check("off", s.guards["Tokyo"]?.on, false)
            connector.opened.clear()
            val (t, _) = guarded(done = false, fail)
            check("not done: said", t.setGuard("Tokyo", listOf("pixel-8")), fail?.message ?: "The server's answer couldn't be read.")
            check("and off", t.guards["Tokyo"]?.on, false)
            connector.opened.clear()
        }
    }

    @Test fun aGuardThatKeepsOthersThanAskedIsNotDone() = storeTest {
        val (s, _) = guarded(done = true, SSHError.Timeout)
        check("not what was asked", s.setGuard("Tokyo", listOf("tv")), SSHError.Timeout.message)
        check("shown as it is", s.guards["Tokyo"]?.kept, listOf("pixel-8"))
    }

    @Test fun aGuardNobodyCanTellIsAskedAgainLater() = storeTest {
        val (s, _) = guarded(done = true, SSHError.Timeout, readable = false)
        check("said", s.setGuard("Tokyo", listOf("pixel-8")), SSHError.Timeout.message)
        check("not shown as off", s.guards["Tokyo"], null)
        check("why there's no switch", s.guardNotes["Tokyo"], SSHError.Closed.message)
        connector.respond = { c, _ -> if ("vpn-usage guard" in c) ok(onLine) else null }
        s.followGuard("Tokyo", s.allowances["Tokyo"]!!)
        check("the next reading asks", s.guards["Tokyo"]?.on to s.guardNotes["Tokyo"], true to null)
    }

    @Test fun aGuardThatWasNeverToldStaysAsItWas() = storeTest {
        val (s, reads) = guarded(done = true, null)
        s.disconnect("Tokyo"); connector.refuse = { SSHError.Timeout }
        check("said", s.setGuard("Tokyo", listOf("pixel-8")), "The server didn't answer in time. Nothing was changed.")
        check("off, as it was", s.guards["Tokyo"]?.on to reads(), false to 1)
    }

    /** vpn-usage may end with an error after it changed the guard (a device it couldn't pause): said, and shown as it is. */
    @Test fun aRefusedGuardIsReadAgainToo() = storeTest {
        val (s, _) = guarded(done = true, StoreError.Failed("tv couldn't be paused"))
        check("said", s.setGuard("Tokyo", listOf("pixel-8")), "tv couldn't be paused")
        check("on", s.guards["Tokyo"]?.on, true)
    }

    @Test fun aSaveWhileAReadingIsPassedOnWaitsForItAndIsThenSent() = storeTest {
        val s = tokyo()
        val a = local.vpnsync.model.DataAllowance(2.0, 1_000_000_000, 500_000_000, 1000, start.plusSeconds(86400 * 10), start)
        s.allowances["Tokyo"] = a
        connector.answers["vpn-usage guard"] = ok(onLine)
        s.readGuard("Tokyo")
        // passing the reading on takes 90 seconds
        connector.takes = { if ("guard used" in it) 90_000L else 0L }
        val follow = async { s.followGuard("Tokyo", a) }
        runCurrent()
        check("changing", "Tokyo" in s.guardChanging, true)
        val saved = async { s.setGuard("Tokyo", listOf("pixel-8", "tv")) }
        advanceTimeBy(30_000); runCurrent()
        check("not done while the other runs", saved.isCompleted, false)
        advanceTimeBy(61_000); runCurrent()
        follow.await()
        check("done", saved.await(), null)
        check("and sent, after it", asked().filter { "vpn-usage guard" in it }.map { it.substringAfter("guard ").substringBefore(" ") }, listOf("status", "used", "on"))
        check("with what was asked", asked().last().endsWith("--keep pixel-8,tv"), true)
        check("nothing left changing", s.guardChanging.isEmpty(), true)
        // a reading that comes while a change is made isn't passed on: the change does that
        connector.takes = { if ("guard on" in it) 60_000L else 0L }
        val again = async { s.setGuard("Tokyo", listOf("pixel-8")) }
        runCurrent()
        s.followGuard("Tokyo", a)
        advanceTimeBy(61_000)
        check("done too", again.await(), null)
        check("no reading passed on meanwhile", asked().count { "guard used" in it }, 1)
    }

    @Test fun anOldReadingIsReadAgainAndOtherwiseNotPassedOnAsTheMonths() = storeTest {
        val s = tokyo()
        // 20 minutes old; this device can't read it again (no key for the provider)
        val old = local.vpnsync.model.DataAllowance(2.0, 1_000_000_000, 500_000_000, 1000, start.plusSeconds(86400 * 10), start.minusSeconds(20 * 60))
        s.allowances["Tokyo"] = old
        connector.answers["vpn-usage guard"] = ok(onLine)
        s.readGuard("Tokyo")
        check("done", s.setGuard("Tokyo", listOf("pixel-8")), null)
        check("a guard that is on keeps its own count", asked().last(), "sudo -n /usr/local/sbin/vpn-usage guard on --allowance ${old.allowanceBytes.toLong()} --counts both --keep pixel-8")
        // one that is off: the old reading of this month, as nothing would be worse
        connector.answers["vpn-usage guard"] = ok("GUARD\toff\n")
        s.readGuard("Tokyo")
        connector.answers["vpn-usage guard"] = ok(onLine)
        check("done", s.setGuard("Tokyo", listOf("pixel-8")), null)
        check("off before: the old reading goes", asked().last().contains("--used 1500000000"), true)
        // a reading of last month never
        connector.answers["vpn-usage guard"] = ok("GUARD\toff\n")
        s.readGuard("Tokyo")
        s.allowances["Tokyo"] = old.copy(updated = java.time.Instant.parse("2026-11-30T23:00:00Z"))
        connector.answers["vpn-usage guard"] = ok(onLine)
        check("done", s.setGuard("Tokyo", listOf("pixel-8")), null)
        check("last month's: left out", asked().last().contains("--used"), false)
        // a fresh one goes as it is
        s.allowances["Tokyo"] = old.copy(updated = start.minusSeconds(60))
        s.setGuard("Tokyo", listOf("pixel-8"))
        check("fresh: passed on", asked().last().contains("--used 1500000000"), true)
    }

    @Test fun anOldReadingIsReadAgainFirst() = storeTest {
        val s = store(demo = true)
        try {
            s.allowances["Tokyo"] = local.vpnsync.model.DataAllowance(2048.0, 1, 1, 1, start.plusSeconds(86400), start.minusSeconds(3600))
            check("on", s.setGuard("Tokyo", listOf("pixel-8")), null)
            check("read again", s.allowances["Tokyo"]!!.updated, start)
            check("its number", s.guards["Tokyo"]!!.used, s.allowances["Tokyo"]!!.used)
        } finally { DemoAnswers.reset() }
    }

    @Test fun hardeningWhoseAnswerWasLostIsReadBack() = storeTest {
        val s = tokyo(); val care = ServerCare()
        connector.answers["vpn-audit"] = ok(audit)
        care.audit("Tokyo", s)
        connector.before = { if ("--harden" in it) { connector.answers["vpn-audit"] = ok(audit.replace("warn", "ok")); throw SSHError.Closed } }
        check("the card shows what the server has", care.audit("Tokyo", s, harden = true), null)
        check("hardened", local.vpnsync.model.SecurityAudit.problems(care.findings!!), 0)
        check("read with a plain audit", asked().last().trim(), "sudo -n /usr/local/sbin/vpn-audit")
        // and when it can't be read either
        connector.before = { if ("vpn-audit" in it) throw SSHError.Timeout }
        check("said", care.audit("Tokyo", s, harden = true), SSHError.Timeout.message)
    }

    @Test fun alertsWhoseAnswerWasLostAreReadBack() = storeTest {
        val s = tokyo(); val care = ServerCare()
        connector.answers["vpn-notify status"] = ok("NOTIFY\toff\n")
        care.loadAlerts("Tokyo", s)
        connector.before = { if ("vpn-notify set" in it) { connector.answers["vpn-notify status"] = ok("NOTIFY\ton\ttelegram\tTokyo\t0\t-\n"); throw SSHError.Closed } }
        val r = care.setUpAlerts(AlertsSetup.Kind.telegram, "", "123456:SECRET-TOKEN", "42", "en", "Tokyo", s)
        check("done all the same, and tested", r.ok to asked().any { it.endsWith("vpn-notify test") }, true to true)
        check("on", care.alerts?.kind, "telegram")
        // the same kind as before: can't be told, so it's said, and the card is what the server has
        connector.before = { if ("vpn-notify set" in it) { connector.answers["vpn-notify status"] = ok("NOTIFY\ton\ttelegram\tTokyo\t0\tboom\n"); throw SSHError.Timeout } }
        val tests = asked().count { it.endsWith("vpn-notify test") }
        val again = care.setUpAlerts(AlertsSetup.Kind.telegram, "", "123456:OTHER", "42", "en", "Tokyo", s)
        check("not said as done", again, CareResult(SSHError.Timeout.message!!, false))
        check("read again", care.alerts?.error, "boom")
        check("no test", asked().count { it.endsWith("vpn-notify test") }, tests)
    }

    @Test fun theSampleServersAnswerAll() = storeTest {
        val s = store(demo = true)
        try {
            val care = ServerCare()
            care.audit("Tokyo", s)
            check("problems before", local.vpnsync.model.SecurityAudit.problems(care.findings!!), 5)
            care.audit("Tokyo", s, harden = true)
            check("fewer after", local.vpnsync.model.SecurityAudit.problems(care.findings!!), 2)
            care.audit("Tokyo", s)
            check("it stays", local.vpnsync.model.SecurityAudit.problems(care.findings!!), 2)
            val f = ServerCare(); f.audit("Frankfurt", s)
            check("not on the other", local.vpnsync.model.SecurityAudit.problems(f.findings!!), 5)
            care.loadAlerts("Tokyo", s)
            check("alerts off", care.alerts?.isOn, false)
            check("set up", care.setUpAlerts(AlertsSetup.Kind.telegram, "", "123456:SECRET", "42", "en", "Tokyo", s).ok, true)
            check("on with Telegram", care.alerts?.kind, "telegram")
            check("nothing of it in the answer", DemoAnswers.run("Tokyo", "/usr/local/sbin/vpn-notify status").text.contains("SECRET"), false)
            care.setHeartbeat("https://hc-ping.com/secret-uuid", "Tokyo", s)
            check("only the host", care.alerts?.heartbeat, "hc-ping.com")
            care.loadDDNS("Tokyo", s)
            check("dynamic DNS off", care.ddnsNow, null)
            care.setDDNS(DynamicDNS.Provider.duckdns, "mytokyo", "tok", "Tokyo", s)
            check("on", care.ddnsNow?.let { it.name to it.leadsHere }, "mytokyo" to true)
            // the guard, and the allowance's reading passes the number on
            s.refreshAllowance("Tokyo")
            check("guard off", s.guards["Tokyo"]?.on, false)
            check("on", s.setGuard("Tokyo", listOf("pixel-8")), null)
            s.refreshAllowance("Tokyo")
            check("kept", s.guards["Tokyo"]?.kept, listOf("pixel-8"))
            // Oregon's tools are too old for all of it
            val o = ServerCare()
            o.audit("Oregon", s); o.loadAlerts("Oregon", s); o.loadDDNS("Oregon", s); s.readGuard("Oregon")
            check("too old everywhere", listOf(o.auditNote, o.alertsNote, o.ddnsNote, s.guardNotes["Oregon"]).distinct(), listOf(toolsTooOld("Oregon")))
            check("the sample's backup is whole", BackupSeal.isWholeBackup(DemoAnswers.run("Tokyo", "/usr/local/sbin/vpn-backup create").stdout), true)
        } finally { DemoAnswers.reset() }
    }
}

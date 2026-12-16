package local.vpnsync.model

import kotlin.test.Test

/** `vpn-reality sites`: its lines, and the `moved` issue of vpn-report. */
class CoverSitesTest : ModelTest() {
    private val answer = "CURRENT\twww.microsoft.com\n" +
        "SITE\twww.apple.com\tok\t14\t-\nSITE\twww.microsoft.com\tok\t21\t-\n" +
        "SITE\twww.oracle.com\tno\t40\th2\nSITE\twww.lg.com\tno\t-\tnoanswer\nSITE\twww.sony.com\tno\t33\tsomething-new\n"

    @Test fun readsCurrentAndSites() {
        val r = CoverSites.parse(answer)!!
        check("current", r.current, "www.microsoft.com")
        check("hosts in order", r.sites.map { it.host }, listOf("www.apple.com", "www.microsoft.com", "www.oracle.com", "www.lg.com", "www.sony.com"))
        check("good", r.sites.map { it.good }, listOf(true, true, false, false, false))
        check("ms", r.sites.map { it.ms }, listOf(14, 21, 40, null, 33))
    }

    @Test fun saysWhyInWords() {
        val why = listOf("tls13", "h2", "cert", "x25519", "noanswer", "apple").map { CoverSite("a", false, null, it).reason }
        check("reasons", why, listOf("No TLS 1.3", "No HTTP/2", "Certificate not valid", "No X25519 key exchange", "No answer", "Apple's sites get a server blocked"))
        check("an unknown one is shown as it is", CoverSite("a", false, null, "odd").reason, "odd")
    }

    @Test fun anAnswerWithoutSitesIsNotAnAnswer() {
        check("usage text", CoverSites.parse("usage: vpn-reality set | status\n"), null)
        check("empty", CoverSites.parse(""), null)
        check("only the current one", CoverSites.parse("CURRENT\ta.example\n")?.sites, emptyList<CoverSite>())
    }

    @Test fun movedIssue() {
        val r = ConnectionReport.parse("REPORT\t1000\t0\t1\t1\nDEV\tpixel\tgood\t1\t1\t0\t0\t0\t1\t0\nISSUE\tpixel\twarn\tmoved\treality\topenvpn\t2026-12-14\nEND\n")!!
        val i = r.devices.single().issues.single()
        check("code", i.code, "moved")
        check("level", i.level, ReportIssue.Level.warn)
        check("text", i.text, "It moved from Reality to OpenVPN on ${ServerDay.label("2026-12-14")}: Reality may be blocked where it is now.")
        check("advice", i.advice, "Nothing to do while it works. If other devices move off the same VPN, it's blocked on their networks: offer them another one.")
    }
}

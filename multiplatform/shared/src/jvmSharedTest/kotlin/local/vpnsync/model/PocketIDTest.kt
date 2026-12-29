package local.vpnsync.model

import kotlin.test.Test

/** Pocket ID: what vpn-addon info says (tests/test_shared.swift has the same). */
class PocketIDTest : ModelTest() {
    private val signInNote = "Open the sign-in link and add a passkey within 10 minutes. It signs you in as boss, works once, and stops working after an hour; until there is a passkey, a new one is made each time this is shown."

    @Test fun whatInfoSays() {
        val i = ServiceInfo.parse("PANEL=https://me.duckdns.org:8449\nSIGNIN=https://me.duckdns.org:8449/lc/AbC123\nNOTE=$signInNote\n")
        check("the panel", i.panel, "https://me.duckdns.org:8449")
        check("the sign-in link", i.signIn, "https://me.duckdns.org:8449/lc/AbC123")
        check("the note keeps the admin's name", i.note, signInNote)
        check("the link isn't in what would be logged", "AbC123" in i.toString(), false)
        check("only web addresses are opened", ServiceInfo.parse("PANEL=file:///etc\nSIGNIN=http://x/lc/1\n"), ServiceInfo())
        check("AdGuard Home's login", ServiceInfo.parse("PANEL=http://10.7.0.1\nUSER=admin\nPASSWORD=a=b\n").password, "a=b")
    }

    @Test fun theNamesCompared() {
        check("DuckDNS's whole name", DynamicDNS.fullName(" MyTokyo ", DynamicDNS.Provider.duckdns), "mytokyo.duckdns.org")
        check("DuckDNS's given whole", DynamicDNS.fullName("mytokyo.duckdns.org", DynamicDNS.Provider.duckdns), "mytokyo.duckdns.org")
        check("Cloudflare's", DynamicDNS.fullName("VPN.Example.com.", DynamicDNS.Provider.cloudflare), "vpn.example.com")
        check("Pocket ID's name", ServiceInfo.parse("PANEL=https://tokyo.duckdns.org:8449\n").panelName, "tokyo.duckdns.org")
    }

    @Test fun theNotesKeepTheirNames() {
        for (n in listOf(
            "Dynamic DNS is off. Pocket ID and its passkeys work only while a.example.com still leads to this server: turn dynamic DNS on again with that name.",
            "Pocket ID moves to b.example.com once there is a certificate for it. The passkeys made for a.example.com stop working then.",
            "Something newer.")) check(n, AddonText.note(n), n)
    }

    @Test fun theAudit() {
        val found = SecurityAudit.parse("AUDIT\twarn\tpocketid\tPocket ID's admin still has no passkey: open its one-time sign-in link and add one\nAUDIT\tok\tpocketid\tPocket ID is running\n")
        check("Pocket ID's findings", found.map { it.text }, listOf("Pocket ID's admin still has no passkey: open its one-time sign-in link and add one", "Pocket ID is running"))
    }
}

package local.vpnsync.model

import kotlin.test.Test

/** The message on every page, and a device's own page address (the Swift tests' PageNotice and Subscription.page). */
class PageNoticeTest : ModelTest() {
    @Test fun readsTheServersAnswer() {
        val n = PageNotice.parse("NOTICE\t5\t0\tMoving\\non Sunday \\\\o/\nCONTACT\thttps://t.me/me\n")
        check("text", n.text, "Moving\non Sunday \\o/")
        check("contact", listOf(n.contact, n.until), listOf("https://t.me/me", null))
        check("until", PageNotice.parse("NOTICE\t5\t1797206400\tx").until?.epochSecond, 1797206400L)
        check("nothing", PageNotice.parse("\n"), PageNotice())
    }

    @Test fun aContactIsAWebOrMailAddress() {
        check("typed", listOf("https://t.me/me", " t.me/me ", "me@example.com", "http://x.example", "me", "javascript:x").map { PageNotice.contact(it) },
            listOf("https://t.me/me", "https://t.me/me", "me@example.com", null, null, null))
        check("too long", PageNotice.contact("https://example.com/" + "a".repeat(200)), null)
    }

    @Test fun aPageAddressIsTheLastOneOfItsShape() {
        check("page", Subscription.page("x\nhttps://vpn.example.org:8446/u/abc_-9\n"), "https://vpn.example.org:8446/u/abc_-9")
        check("not a subscription address", Subscription.page("https://1.2.3.4:8446/s/abc"), null)
        check("an address with an IP", Subscription.page("  https://1.2.3.4:8446/u/abc  "), "https://1.2.3.4:8446/u/abc")
    }
}

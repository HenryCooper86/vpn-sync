package local.vpnsync.model

import java.time.Instant
import java.util.Locale
import kotlin.test.Test
import kotlin.test.assertTrue

/** What goes to the server, or is a key, is in ASCII digits, whatever digits the phone's language writes. */
class LocalDigitsTest : ModelTest() {
    private fun inLocales(block: () -> Unit) {
        val saved = Locale.getDefault()
        try {
            // Persian and Arabic (with its own digits, as an Egyptian phone has) write digits that "%02d" follows
            for (tag in listOf("fa-IR", "ar-EG-u-nu-arab", "bn-BD")) {
                Locale.setDefault(Locale.forLanguageTag(tag))
                assertTrue("%d".format(7) != "7", "$tag has its own digits here")
                block()
            }
        } finally { Locale.setDefault(saved) }
    }

    @Test fun whatTheServerGets() = inLocales {
        val day = Instant.parse("2026-12-05T10:00:00Z")
        check("a last day", ServerDay.string(day).matches(Regex("[0-9]{4}-[0-9]{2}-[0-9]{2}")), true)
        check("a last day is read back", ServerDay.date(ServerDay.string(day)) != null, true)
        val spec = InternetHours(listOf(InternetHours.Rule())).spec
        check("hours", spec, "1-7 07:00-22:00")
        check("hours are read back", InternetHours.fromSpec(spec) != null, true)
        val allow = DataAllowance(1.0, 0, 0, 0, DataAllowance.month(day).second, day)
        check("the month's key", allow.monthKey, "2026-12")
        check("an hour's label in a report", HourTraffic(7, 0, 0).label, "07:00")
    }
}

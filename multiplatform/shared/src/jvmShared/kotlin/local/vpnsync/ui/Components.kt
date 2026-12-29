// Small pieces every screen uses, ported from the iPhone's Style.swift: cards, pills, switches, the status dot, the
// device's avatar, the Paused badge, the usage meter, the speed sparkline, Lucide icons, relative times.
package local.vpnsync.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import java.time.Duration
import java.time.Instant
import local.vpnsync.Strings
import local.vpnsync.model.DeviceKind
import local.vpnsync.model.PauseInfo
import local.vpnsync.model.TrafficPoint
import local.vpnsync.model.usageWarnFraction
import local.vpnsync.resources.Res
import local.vpnsync.resources.allDrawableResources
import local.vpnsync.tr
import org.jetbrains.compose.resources.painterResource

/** A rounded card: a faint fill and a hairline edge on the backdrop. */
@Composable
fun Card(modifier: Modifier = Modifier, radius: Dp = 22.dp, padding: Dp = 16.dp, content: @Composable ColumnScope.() -> Unit) {
    Surface(
        modifier = modifier.fillMaxWidth(),
        shape = RoundedCornerShape(radius),
        color = palette.panel,
        contentColor = MaterialTheme.colorScheme.onSurface,
        tonalElevation = 0.dp,
        shadowElevation = 0.dp,
        border = androidx.compose.foundation.BorderStroke(1.dp, palette.rim),
    ) {
        Column(Modifier.padding(padding), content = content)
    }
}

/** A small capsule (status pills, badges), tinted when [tint] is given. */
@Composable
fun Pill(tint: Color? = null, modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    val bg = tint?.copy(alpha = 0.18f) ?: palette.pill
    val edge = tint?.copy(alpha = 0.45f) ?: palette.rim
    Box(modifier.clip(CircleShape).background(bg).border(1.dp, edge, CircleShape).padding(horizontal = 11.dp, vertical = 6.dp)) { content() }
}

/** Material's switch in the app's colours. */
@Composable
fun Switch(checked: Boolean, onCheckedChange: ((Boolean) -> Unit)?, modifier: Modifier = Modifier, enabled: Boolean = true) {
    androidx.compose.material3.Switch(checked, onCheckedChange, modifier, enabled = enabled, colors = switchColors())
}

/** A coloured dot, glowing when on. */
@Composable
fun StatusDot(color: Color, on: Boolean = true, size: Dp = 8.dp) {
    Box(
        Modifier.size(size)
            .then(if (on) Modifier.shadow(3.dp, CircleShape, ambientColor = color, spotColor = color) else Modifier)
            .clip(CircleShape).background(color)
    )
}

/**
 * A Lucide icon by its Lucide name ("circle-check") or by the SF Symbol name the Swift code uses
 * ("checkmark.circle"), so ported screens can keep the Swift's names. Colour comes from the content colour.
 */
@Composable
fun LucideIcon(name: String, size: Dp = 16.dp, label: String? = null, tint: Color = LocalContentColor.current, modifier: Modifier = Modifier) {
    val file = lucideName(name).replace('-', '_')
    val res = Res.allDrawableResources["lucide_$file"] ?: Res.allDrawableResources[file]      // (shield_lock is our own)
        ?: Res.allDrawableResources["lucide_circle_question_mark"]!!
    Icon(painterResource(res), contentDescription = label, tint = tint, modifier = modifier.size(size))
}

/** The Lucide icon for an SF Symbol name of the iPhone app; a Lucide name is kept as it is. */
fun lucideName(name: String): String = sfToLucide[name] ?: sfToLucide[name.removeSuffix(".fill")] ?: name

private val sfToLucide = mapOf(
    "arrow.clockwise" to "rotate-cw", "arrow.clockwise.circle" to "rotate-cw", "arrow.down" to "arrow-down",
    "arrow.down.circle" to "circle-arrow-down", "arrow.triangle.2.circlepath" to "refresh-cw", "arrow.up" to "arrow-up",
    "bolt.horizontal.circle" to "zap", "calendar" to "calendar", "chart.bar.doc.horizontal" to "file-chart-column",
    "chart.bar.xaxis" to "chart-column", "checklist" to "list-checks", "checkmark" to "check",
    "checkmark.circle" to "circle-check", "checkmark.seal" to "badge-check", "chevron.right" to "chevron-right",
    "chevron.left" to "chevron-left", "chevron.down" to "chevron-down",
    "circle.dashed" to "circle-dashed", "cpu" to "cpu", "doc.on.doc" to "copy", "doc" to "file", "ellipsis.circle" to "circle-ellipsis",
    "ellipsis" to "ellipsis", "exclamationmark.circle" to "circle-alert", "exclamationmark.shield" to "shield-alert",
    "exclamationmark.triangle" to "triangle-alert", "gauge.with.dots.needle.50percent" to "gauge",
    "gauge.with.dots.needle.67percent" to "gauge", "gearshape" to "settings", "info.circle" to "info", "key" to "key-round",
    "link.badge.plus" to "link-2", "link" to "link", "list.bullet" to "list", "lock" to "lock", "lock.shield" to "shield-lock",
    "network" to "network", "pause" to "pause", "pause.circle" to "circle-pause", "person.2" to "users",
    "person.2.wave.2" to "users", "person.badge.clock" to "calendar-clock", "person.badge.plus" to "user-plus",
    "person" to "user", "play" to "play", "play.circle" to "circle-play", "plus" to "plus", "power" to "power",
    "power.circle" to "power", "qrcode" to "qr-code", "questionmark.circle" to "circle-question-mark",
    "rectangle.stack" to "layers", "server.rack" to "server", "speedometer" to "gauge",
    "square.and.arrow.down" to "download", "square.and.arrow.up" to "share", "stop.circle" to "circle-stop",
    "trash" to "trash-2", "wand.and.stars" to "wand-sparkles", "waveform.path.ecg" to "activity", "wifi" to "wifi",
    "wifi.exclamationmark" to "wifi-off", "wrench.and.screwdriver" to "wrench", "xmark.circle" to "circle-x",
    "xmark.octagon" to "octagon-x", "xmark" to "x", "clock" to "clock", "globe" to "globe", "magnifyingglass" to "search",
    "iphone" to "smartphone", "mappin.and.ellipse" to "map-pin", "ipad" to "tablet", "laptopcomputer" to "laptop", "desktopcomputer" to "monitor", "tv" to "tv",
    "ticket" to "ticket", "person.crop.circle.badge.xmark" to "user-round-x", "faceid" to "fingerprint-pattern",
    "touchid" to "fingerprint-pattern",
)

/** The device kind's icon (the iPhone's choice of symbols). */
fun DeviceKind.icon(): String = when (this) {
    DeviceKind.iphone, DeviceKind.androidPhone, DeviceKind.phone -> "smartphone"
    DeviceKind.ipad, DeviceKind.tablet -> "tablet"
    DeviceKind.mac, DeviceKind.laptop -> "laptop"
    DeviceKind.windows, DeviceKind.linux -> "monitor"
    DeviceKind.tv, DeviceKind.androidTV, DeviceKind.appleTV -> "tv"
    DeviceKind.unknown -> "circle-question-mark"
}

/** The device's icon on a colour picked from its [name] (the Mac's and the iPhone's colour for it), with an online dot. */
@Composable
fun DeviceAvatar(kind: DeviceKind, online: Boolean, size: Dp = 40.dp, name: String = "") {
    val p = palette
    val hue = avatarHue(name)
    // (an offline device's colour is quieter)
    val s = if (online) 1f else 0.45f
    val a = if (online) 1f else 0.75f
    val fill = Brush.verticalGradient(listOf(
        Color.hsv(hue, 0.56f * s, if (p.dark) 0.68f else 0.74f, a), Color.hsv(hue, 0.60f * s, if (p.dark) 0.56f else 0.62f, a),
    ))
    Box(Modifier.size(size).semantics { contentDescription = if (online) tr("Online") else tr("Offline") }) {
        Box(
            Modifier.size(size).clip(CircleShape).background(fill).border(1.dp, Color.White.copy(alpha = 0.25f), CircleShape),
            contentAlignment = Alignment.Center,
        ) {
            LucideIcon(kind.icon(), size = size * 0.46f, tint = Color.White)
        }
        Box(
            Modifier.align(Alignment.BottomEnd).size(size * 0.3f).clip(CircleShape)
                .background(if (online) p.online else p.offline)
                .border(2.dp, p.ring, CircleShape)
        )
    }
}

/** The hue (0 to 360) of a device's avatar: the same sum over the name's bytes as the Apple apps make. */
fun avatarHue(name: String): Float {
    val sum = name.encodeToByteArray().fold(5381uL) { h, b -> (h shl 5) + h + b.toUByte().toULong() }
    return (sum % 1000uL).toFloat() / 1000f * 360f
}

/** The "Paused" capsule (or "Expired", "Off hours"). */
@Composable
fun PausedBadge(info: PauseInfo) {
    val orange = palette.warning
    Row(
        Modifier.clip(CircleShape).background(orange.copy(alpha = 0.16f)).padding(horizontal = 7.dp, vertical = 2.dp)
            .semantics { contentDescription = info.label },
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        LucideIcon(if (info.reason == "hours") "clock" else "pause", size = 11.dp, tint = orange)
        Text(
            when (info.reason) { "expired" -> tr("Expired"); "hours" -> tr("Off hours"); else -> tr("Paused") },
            color = orange, fontSize = 11.sp, fontWeight = FontWeight.SemiBold,
        )
    }
}

/** A small capsule meter: download blue below the warning level, orange from it, red at 100%. */
@Composable
fun UsageMeter(fraction: Double, width: Dp = 60.dp) {
    val f = fraction.coerceIn(0.0, 1.0).toFloat()
    val p = palette
    val color = when {
        fraction >= 1 -> p.danger
        fraction >= (usageWarnFraction ?: 1.0) -> p.warning
        else -> p.download
    }
    Box(
        Modifier.width(width).height(5.dp).clip(CircleShape).background(MaterialTheme.colorScheme.onSurface.copy(alpha = 0.12f))
            .semantics { contentDescription = tr("%lld percent of the limit", (fraction * 100).toInt()) }
    ) {
        if (f > 0) Box(Modifier.width(maxOf(4.dp, width * f)).height(5.dp).clip(CircleShape).background(color))
    }
}

/** Download above the line, upload below it: the last 15 minutes. */
@Composable
fun Sparkline(points: List<TrafficPoint>, height: Dp = 26.dp, modifier: Modifier = Modifier) {
    val p = palette
    val rule = MaterialTheme.colorScheme.onSurface.copy(alpha = 0.25f)
    Canvas(modifier.fillMaxWidth().height(height)) {
        val mid = size.height / 2
        drawLine(rule, Offset(0f, mid), Offset(size.width, mid), strokeWidth = 0.5.dp.toPx())
        if (points.size < 2) return@Canvas
        val top = maxOf(points.maxOf { maxOf(it.down, it.up) }, 1.0)
        val t0 = points.first().time.toEpochMilli().toDouble()
        val span = maxOf(points.last().time.toEpochMilli() - t0, 1.0)
        fun x(pt: TrafficPoint) = ((pt.time.toEpochMilli() - t0) / span * size.width).toFloat()
        for ((sign, color) in listOf(1 to p.download, -1 to p.upload)) {
            fun y(pt: TrafficPoint) = (mid - sign * (if (sign > 0) pt.down else pt.up) / top * mid).toFloat()
            val line = smooth(points.map { Offset(x(it), y(it)) })
            val area = Path().apply { addPath(line); lineTo(x(points.last()), mid); lineTo(x(points.first()), mid); close() }
            drawPath(area, color.copy(alpha = 0.25f))
            drawPath(line, color, style = Stroke(width = 1.5.dp.toPx()))
        }
    }
}

/** A line through the points that bends smoothly without overshooting (monotone, as Swift Charts draws). */
fun smooth(pts: List<Offset>): Path {
    val path = Path()
    if (pts.isEmpty()) return path
    path.moveTo(pts[0].x, pts[0].y)
    if (pts.size == 2) { path.lineTo(pts[1].x, pts[1].y); return path }
    val n = pts.size
    val d = FloatArray(n - 1) { i -> (pts[i + 1].y - pts[i].y) / maxOf(pts[i + 1].x - pts[i].x, 1e-3f) }
    val m = FloatArray(n) { i ->
        when (i) {
            0 -> d[0]
            n - 1 -> d[n - 2]
            else -> if (d[i - 1] * d[i] <= 0) 0f else (d[i - 1] + d[i]) / 2
        }
    }
    for (i in 0 until n - 1) {
        val h = pts[i + 1].x - pts[i].x
        path.cubicTo(pts[i].x + h / 3, pts[i].y + m[i] * h / 3, pts[i + 1].x - h / 3, pts[i + 1].y - m[i + 1] * h / 3, pts[i + 1].x, pts[i + 1].y)
    }
    return path
}

/** "5 minutes ago", "in 2 hours", "yesterday": a time near now, in the app's language. */
fun relative(t: Instant, now: Instant = Instant.now()): String {
    val s = Duration.between(t, now).seconds
    val ahead = s < 0
    val a = kotlin.math.abs(s)
    val zh = Strings.chinese
    fun say(n: Long, en: String, cn: String): String =
        if (zh) (if (ahead) "${n}${cn}后" else "${n}${cn}前")
        else (if (ahead) "in $n $en${if (n == 1L) "" else "s"}" else "$n $en${if (n == 1L) "" else "s"} ago")
    return when {
        a < 60 -> if (zh) "现在" else "now"
        a < 3600 -> say(a / 60, "minute", "分钟")
        a < 86_400 -> say(a / 3600, "hour", "小时")
        a < 2 * 86_400 -> if (zh) (if (ahead) "明天" else "昨天") else (if (ahead) "tomorrow" else "yesterday")
        a < 7 * 86_400 -> say(a / 86_400, "day", "天")
        a < 30 * 86_400 -> say(a / (7 * 86_400), "week", "周")
        a < 365 * 86_400 -> say(a / (30 * 86_400), "month", "个月")
        else -> say(a / (365 * 86_400), "year", "年")
    }
}

/** A gap of [height] between parts of a column. */
@Composable
fun Gap(height: Dp = 12.dp) = Spacer(Modifier.height(height))

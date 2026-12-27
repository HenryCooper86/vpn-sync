// The shared pages with a remote (docs/tv-app.md): the TV app shows the phone app's own pages, and this is what they need
// for it. What has the focus gets a white ring, whatever it is; the arrows also scroll past what can't be pressed; and
// menus, questions and sheets are in the app's one window, each with the focus to itself.
package local.vpnsync.ui

import androidx.compose.ui.platform.PlatformTextInputMethodRequest
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.ui.input.key.onPreviewKeyEvent
import local.vpnsync.ui.tv.fades
import androidx.compose.ui.node.ModifierNodeElement
import androidx.compose.ui.node.DelegatingNode
import androidx.compose.ui.graphics.drawscope.ContentDrawScope
import androidx.compose.ui.focus.getFocusedRect
import androidx.compose.ui.focus.Focusability
import androidx.compose.ui.focus.FocusTargetModifierNode
import androidx.compose.ui.focus.FocusState
import androidx.compose.ui.focus.FocusEventModifierNode
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.focusGroup
import androidx.compose.foundation.focusable
import androidx.compose.foundation.gestures.BringIntoViewSpec
import androidx.compose.foundation.gestures.LocalBringIntoViewSpec
import androidx.compose.foundation.gestures.animateScrollBy
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.focus.FocusDirection
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import kotlin.math.abs
import kotlin.math.roundToInt
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.platform.InterceptPlatformTextInput
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.platform.PlatformTextInputInterceptor
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import local.vpnsync.tr

/** True where the app is used with a remote, from across the room: no pointer, no clipboard, nothing to share to. */
val LocalRemote = staticCompositionLocalOf { false }

/** The shared pages are made for a phone in the hand: this much larger, their smallest text can be read from a sofa. */
private const val LARGER = 1.25f

/** The room at the edges, which some TVs cut off: 48 by 27 dp, counted in [LARGER] ones. */
internal val REMOTE_EDGES = PaddingValues(horizontal = 38.4.dp, vertical = 21.6.dp)

/** [content] as large as it has to be on a TV, with [LocalRemote] set. */
@Composable
internal fun ForRemote(heard: (PlatformTextInputMethodRequest) -> PlatformTextInputMethodRequest = { it }, content: @Composable () -> Unit) {
    val d = LocalDensity.current
    CompositionLocalProvider(LocalRemote provides true, LocalDensity provides Density(d.density * LARGER, d.fontScale)) { KeyboardOnOk(heard, content) }
}

/** The keyboard comes when OK is pressed in a field, not when the arrows only pass it: it covers the page, and has the arrows to itself. */
@OptIn(ExperimentalComposeUiApi::class)
@Composable
private fun KeyboardOnOk(heard: (PlatformTextInputMethodRequest) -> PlatformTextInputMethodRequest, content: @Composable () -> Unit) {
    val waits = remember { arrayOfNulls<CompletableDeferred<Unit>>(1) }
    val asks = remember {
        PlatformTextInputInterceptor { request, next ->
            val ok = CompletableDeferred<Unit>()
            waits[0] = ok
            // (until the field is left)
            try { ok.await(); next.startInputMethod(heard(request)) } finally { if (waits[0] === ok) waits[0] = null }
        }
    }
    InterceptPlatformTextInput(asks) {
        val keyboard = LocalSoftwareKeyboardController.current
        Box(Modifier.onPreviewKeyEvent { e ->
            val field = waits[0]?.takeIf { e.key == Key.DirectionCenter } ?: return@onPreviewKeyEvent false
            // (Back closes the keyboard and leaves the field as it is: OK brings it again)
            if (e.type == KeyEventType.KeyDown && !field.complete(Unit)) keyboard?.show()
            true
        }, propagateMinConstraints = true) { content() }
    }
}

/** Where the focus is inside a part of the screen: asked when it's needed, and told when it moves. */
internal class FocusSpot {
    internal var node: FocusSpotNode? = null
    internal var moved: () -> Unit = {}
    /** What has the focus, seen from the part's own corner. */
    fun rect(): Rect? = node?.rect()
}

private class FocusSpotElement(val spot: FocusSpot) : ModifierNodeElement<FocusSpotNode>() {
    override fun create() = FocusSpotNode(spot)
    override fun update(node: FocusSpotNode) { if (node.spot !== spot) { node.spot.node = null; node.spot = spot; spot.node = node } }
    override fun hashCode() = System.identityHashCode(spot)
    override fun equals(other: Any?) = other is FocusSpotElement && other.spot === spot
}

internal class FocusSpotNode(var spot: FocusSpot) : DelegatingNode(), FocusEventModifierNode {
    // (never has the focus itself: only there to be asked where it is among what's inside)
    private val group = delegate(FocusTargetModifierNode(Focusability.Never))
    override fun onAttach() { spot.node = this }
    override fun onDetach() { if (spot.node === this) spot.node = null }
    override fun onFocusEvent(focusState: FocusState) = spot.moved()
    fun rect(): Rect? = if (isAttached) group.getFocusedRect() else null
}

/** A white ring around what has the focus: the shared pages' own mark for it is too faint for a TV. */
private fun ContentDrawScope.ring(at: Rect) {
    val out = 2.dp.toPx()
    // (a field is only as high as its line)
    val r = if (at.height < 30.dp.toPx()) Rect(at.left - 6.dp.toPx(), at.top - 7.dp.toPx(), at.right + 6.dp.toPx(), at.bottom + 7.dp.toPx()) else at
    val o = Offset(r.left - out, r.top - out); val s = Size(r.width + 2 * out, r.height + 2 * out)
    // (a button is round at its ends, a row across the page isn't)
    val c = CornerRadius(if (r.width > 260.dp.toPx() || r.height > 60.dp.toPx()) 14.dp.toPx() else s.height / 2)
    drawRoundRect(Color.White.copy(alpha = 0.14f), o, s, c)
    drawRoundRect(Color.White, o, s, c, style = Stroke(2.5.dp.toPx()))
}

/** What's scrolled here is scrolled by [RemoteScroll]. */
@OptIn(ExperimentalFoundationApi::class)
private val NOT_BY_ITSELF = object : BringIntoViewSpec {
    override fun calculateScrollDistance(offset: Float, size: Float, containerSize: Float) = 0f
}

/** How far to scroll so that [r] is seen in a window [h] high with some room, but never so far that something is skipped. */
internal fun remoteStep(r: Rect, h: Float): Float {
    val room = h * 0.16f
    val want = when {
        r.height > h - 2 * room -> r.top - room.coerceAtMost((h - r.height).coerceAtLeast(0f) / 2)
        r.top < room -> r.top - room
        r.bottom > h - room -> r.bottom - (h - room)
        else -> 0f
    }
    return want.coerceIn(-h * 0.7f, h * 0.7f)
}

/**
 * A page that scrolls with a remote. The focus leads, but a long stretch without anything to press is read a step at a
 * time: the page never jumps past it. While [active], something in it has the focus: at first the first thing that can
 * have it, later what had it, and when that goes away (a button that's off while it works) its place.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
internal fun RemoteScroll(active: Boolean, modifier: Modifier = Modifier, takeFocus: Boolean = true, spacing: androidx.compose.ui.unit.Dp = 0.dp, content: @Composable ColumnScope.() -> Unit) {
    val scroll = rememberScrollState()
    val scope = rememberCoroutineScope()
    val focus = LocalFocusManager.current
    val page = remember { RemotePlace() }
    val standIn = remember { FocusRequester() }
    var inside by remember { mutableStateOf(false) }
    var place by remember { mutableStateOf(IntOffset.Zero) }
    var above by remember { mutableStateOf(true) }
    var wide by remember { mutableStateOf<Pair<Int, Int>?>(null) }
    // (where the focus is isn't a state: this says that it may be elsewhere now, so the ring is drawn again)
    var moved by remember { mutableIntStateOf(0) }

    fun placeOf(r: Rect) = IntOffset(0, r.top.roundToInt() - (ABOVE.value * page.density).roundToInt())
    fun box(): Rect? = page.spot.rect()?.takeIf { it.height > 2.dp.value * page.density }         // (not the stand-in)
    fun go(by: Float) { page.moving?.cancel(); page.moving = scope.launch { scroll.animateScrollBy(by) } }
    fun follow() { box()?.let { r -> remoteStep(r, page.height).let { if (abs(it) > 1f) go(it) } } }
    /** The focus or the page moved: what has the focus comes into view when it's at another place on the page than before. */
    fun look() {
        moved++
        val r = box()?.translate(0f, scroll.value.toFloat()) ?: return
        val was = page.last
        page.last = r
        if (was == null || abs(was.top - r.top) > 1 || abs(was.height - r.height) > 1) follow()
    }
    page.density = LocalDensity.current.density
    page.spot.moved = { scope.launch { look() } }

    LaunchedEffect(active) {
        if (!active || !takeFocus) return@LaunchedEffect
        page.coming = true
        try {
            // (back from what was on top: right above what had it, just as wide, so that it's the one below)
            page.last?.takeIf { page.had }?.let { place = placeOf(it); wide = it.left.roundToInt() to it.width.roundToInt() }
            withFrameNanos { }
            // (what's in it may take a moment to be there; until then its place has the focus, so that the keys are heard)
            repeat(40) {
                runCatching { standIn.requestFocus() }
                withFrameNanos { }
                if (inside && focus.moveFocus(FocusDirection.Down)) { look(); return@LaunchedEffect }
            }
        } finally { wide = null; page.coming = false }
    }
    // what had the focus is gone: its place has it, so the arrows go on from there
    LaunchedEffect(inside, active) {
        if (inside || !active || !page.had) return@LaunchedEffect
        withFrameNanos { }
        if (page.coming) return@LaunchedEffect
        page.last?.let { place = placeOf(it) }
        withFrameNanos { }
        if (!inside) runCatching { standIn.requestFocus() }
    }

    CompositionLocalProvider(LocalBringIntoViewSpec provides NOT_BY_ITSELF) {
        Box(
            modifier.onSizeChanged { page.height = it.height.toFloat(); follow() }
                .drawWithContent {
                    drawContent()
                    moved; scroll.value
                    if (inside) box()?.let { ring(it) }
                }
                // (whoever takes the key, a field too: afterwards the focus may be elsewhere)
                .onPreviewKeyEvent { e ->
                    scope.launch { withFrameNanos { }; look() }
                    // (before what's in the page has them: a field would keep them for its text, and there'd be no way on)
                    val down = e.key == Key.DirectionDown
                    if (!down && e.key != Key.DirectionUp) return@onPreviewKeyEvent false
                    if (e.type != KeyEventType.KeyDown) return@onPreviewKeyEvent true
                    val r = box(); val h = page.height
                    // (what has the focus isn't on the screen yet, or no longer: on towards it)
                    if (r != null && (if (down) r.top > h - 8 else r.bottom < 8)) { follow(); return@onPreviewKeyEvent true }
                    if (r == null && !down) scope.launch {
                        above = false; withFrameNanos { }; withFrameNanos { }
                        if (!focus.moveFocus(FocusDirection.Up)) go(h * -0.6f)
                        above = true; look()
                    } else if (!focus.moveFocus(if (down) FocusDirection.Down else FocusDirection.Up)) go(h * 0.6f * if (down) 1 else -1)
                    true
                }
                .focusProperties { onExit = { if (requestedFocusDirection == FocusDirection.Up || requestedFocusDirection == FocusDirection.Down) cancelFocusChange() } }
                .onFocusChanged { inside = it.hasFocus; if (it.hasFocus) page.had = true }
                .then(FocusSpotElement(page.spot)).fades({ scroll.canScrollBackward }, { scroll.canScrollForward }).verticalScroll(scroll),
        ) {
            Box(Modifier.onSizeChanged { scope.launch { look() } }.padding(vertical = ABOVE)) {
                // (just above the edge between two rows that touch, or the one below wouldn't be down from it; just below it for Up)
                Box(Modifier.offset { place.copy(y = place.y - if (above) 1.dp.roundToPx() else 0) }.height(1.dp).then(wide?.let { (x, w) -> Modifier.offset { IntOffset(x, 0) }.width(with(LocalDensity.current) { w.toDp() }) } ?: Modifier.fillMaxWidth()).focusRequester(standIn).focusable().testTag("remote-place"))
                Column(Modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(spacing), content = content)
            }
        }
    }
}

/** The room above and below what's in a [RemoteScroll], for the ring. */
private val ABOVE = 6.dp

/** What a [RemoteScroll] keeps between its keys. */
private class RemotePlace {
    val spot = FocusSpot()
    /** Where the last thing that had the focus is on the page (not on the screen). */
    var last: Rect? = null
    var height = 0f
    var density = 1f
    var had = false
    /** The focus is on its way in. */
    var coming = false
    var moving: Job? = null
}

/**
 * A chart that's read with a remote: OK picks its last bar, left and right go to the ones beside it, and OK or Back lets
 * go. (Until OK is pressed the arrows lead past it as past anything else.) [at] is the picked one of [n].
 */
@Composable
internal fun Modifier.remoteSteps(n: Int, at: Int?, pick: (Int?) -> Unit): Modifier {
    if (!LocalRemote.current || n == 0) return this
    BackPress(at != null) { pick(null) }
    return onKeyEvent { e ->
        val step = when (e.key) { Key.DirectionLeft -> -1; Key.DirectionRight -> 1; Key.DirectionCenter, Key.Enter, Key.NumPadEnter -> 0; else -> return@onKeyEvent false }
        if (step != 0 && at == null) return@onKeyEvent false
        if (e.type == KeyEventType.KeyDown) pick(if (step == 0) (if (at == null) n - 1 else null) else (at!! + step).coerceIn(0, n - 1))
        true
    }.focusable()
}

/** Text that can be marked and copied, where there's something to do it with. */
@Composable
internal fun Selectable(modifier: Modifier = Modifier, content: @Composable () -> Unit) {
    if (LocalRemote.current) Box(modifier) { content() } else SelectionContainer(modifier, content = content)
}

/** What's under a sheet, a menu or a question: it stays as it is, but the arrows don't lead into it. */
@Composable
internal fun Modifier.under(covered: Boolean): Modifier = if (covered) focusProperties { onEnter = { cancelFocusChange() } }.focusGroup() else focusGroup()

/** A sheet on a TV: a page of its own, its action (Save) at the end of what's filled in. Back closes it. */
@Composable
internal fun RemoteSheet(s: Sheet, active: Boolean) = CompositionLocalProvider(LocalInSheet provides true, LocalSheet provides s) {
    Box(Modifier.fillMaxSize().backdrop().under(!active).imePadding().padding(REMOTE_EDGES), contentAlignment = Alignment.TopCenter) {
        Column(Modifier.widthIn(max = 600.dp).fillMaxWidth()) {
            if (s.title.isNotBlank()) Text(s.title, Modifier.padding(start = 12.dp, bottom = 8.dp).testTag("remote-title"), fontSize = 24.sp, lineHeight = 30.sp, fontWeight = FontWeight.Bold, maxLines = 1)
            RemoteScroll(active, Modifier.weight(1f).fillMaxWidth()) {
                s.content(this)
                s.action?.let { a ->
                    Button(a.run, Modifier.padding(top = 18.dp).heightIn(min = 48.dp).widthIn(min = 180.dp).testTag("remote-action"), enabled = a.enabled(), colors = mainButtonColors()) {
                        Text(a.label, fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
                    }
                }
                Spacer(Modifier.height(24.dp))
            }
        }
    }
}

/** A menu's lines, handed to the [SheetHost] to be shown as a panel at the right. */
internal class RemoteMenu(val dismiss: () -> Unit, val content: @Composable ColumnScope.() -> Unit)

@Composable
internal fun RemoteMenuPanel(m: RemoteMenu) {
    Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.55f)).padding(REMOTE_EDGES), contentAlignment = Alignment.CenterEnd) {
        Box(Modifier.width(340.dp).clip(RoundedCornerShape(20.dp)).background(MaterialTheme.colorScheme.surfaceContainer).padding(8.dp)) {
            RemoteScroll(true, Modifier.fillMaxWidth().testTag("remote-menu")) { m.content(this) }
        }
    }
}

/** A question on a TV: Cancel has the focus, so pressing OK once too often does nothing. */
@Composable
internal fun RemoteQuestion(c: Confirmation, no: () -> Unit, yes: () -> Unit) {
    val first = remember { FocusRequester() }
    LaunchedEffect(c) { repeat(20) { withFrameNanos { }; if (runCatching { first.requestFocus() }.getOrDefault(false)) return@LaunchedEffect } }
    // (one that only tells something has nothing to cancel)
    val tells = c.confirm == tr("OK")
    Box(Modifier.fillMaxSize().backdrop().padding(REMOTE_EDGES), contentAlignment = Alignment.Center) {
        RemoteScroll(true, Modifier.widthIn(max = 560.dp).fillMaxWidth(), takeFocus = false) {
            Text(c.title, Modifier.testTag("remote-question"), fontSize = 26.sp, lineHeight = 32.sp, fontWeight = FontWeight.Bold)
            if (c.message != null) Text(c.message, Modifier.padding(top = 8.dp), fontSize = 15.sp, lineHeight = 21.sp, color = palette.secondary)
            Row(Modifier.padding(start = 3.dp, top = 22.dp, bottom = 4.dp).focusGroup(), horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                val size = Modifier.heightIn(min = 46.dp).widthIn(min = 120.dp)
                if (!tells) Button(no, size.focusRequester(first).testTag("remote-no"), colors = ButtonDefaults.buttonColors(containerColor = palette.pill, contentColor = MaterialTheme.colorScheme.onSurface)) { Text(tr("Cancel"), fontSize = 16.sp) }
                Button(yes, (if (tells) size.focusRequester(first) else size).testTag("remote-yes"), colors = if (c.destructive) ButtonDefaults.buttonColors(containerColor = palette.dangerFill, contentColor = Color.White) else mainButtonColors()) {
                    Text(c.confirm, fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
                }
            }
        }
    }
}

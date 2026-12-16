// The app lock's question on Windows: Windows Hello (the face, fingerprint or PIN this account has set up), through the
// system's UserConsentVerifier, a Windows Runtime class reached over COM with JNA (which the app already ships, for the
// keyring). Its window belongs to the app's window (IUserConsentVerifierInterop). Whether this account has Windows
// Hello is asked the same way. And whether the session is locked now (WTSQuerySessionInformation), which locks the app.
// Nothing here is loaded off Windows. Anything that goes wrong is a no: the app stays locked.
package local.vpnsync.platform

import com.sun.jna.Function
import com.sun.jna.Native
import com.sun.jna.Pointer
import com.sun.jna.WString
import com.sun.jna.platform.win32.Guid.GUID
import com.sun.jna.ptr.IntByReference
import com.sun.jna.ptr.PointerByReference
import com.sun.jna.win32.StdCallLibrary
import local.vpnsync.tr

internal object WindowsHello {
    /** UserConsentVerificationResult, and Failed for anything that went wrong on the way. */
    enum class Answer { Verified, DeviceNotPresent, NotConfiguredForUser, DisabledByPolicy, DeviceBusy, RetriesExhausted, Canceled, Failed }

    /** UserConsentVerifierAvailability (Available is 0), or Failed. */
    enum class Availability { Available, DeviceNotPresent, NotConfiguredForUser, DisabledByPolicy, DeviceBusy, Failed }

    private const val CLASS = "Windows.Security.Credentials.UI.UserConsentVerifier"
    // (the interfaces; the two IAsyncOperation<…> are the Windows Runtime's IDs for those types, which
    // WindowsHelloTest works out again from their signatures)
    internal const val IID_INTEROP = "{39E050C3-4E74-441A-8DC0-B81104DF949C}"                // IUserConsentVerifierInterop
    internal const val IID_STATICS = "{AF4F3F91-564C-4DDC-B8B5-973447627C65}"                // IUserConsentVerifierStatics
    internal const val IID_ASYNC_RESULT = "{FD596FFD-2318-558F-9DBE-D21DF43764A5}"           // IAsyncOperation<UserConsentVerificationResult>
    internal const val IID_ASYNC_AVAILABILITY = "{DDD384F3-D818-5D83-AB4B-32119C28587C}"     // IAsyncOperation<UserConsentVerifierAvailability>
    private const val IID_ASYNC_INFO = "{00000036-0000-0000-C000-000000000046}"              // IAsyncInfo

    @Suppress("FunctionName")
    private interface Combase : StdCallLibrary {
        fun RoInitialize(type: Int): Int
        fun RoUninitialize()
        fun WindowsCreateString(source: WString, length: Int, string: PointerByReference): Int
        fun WindowsDeleteString(string: Pointer?): Int
        fun RoGetActivationFactory(classId: Pointer, iid: GUID, factory: PointerByReference): Int
    }

    @Suppress("FunctionName")
    private interface Wtsapi32 : StdCallLibrary {
        fun WTSQuerySessionInformationW(server: Pointer?, session: Int, infoClass: Int, buffer: PointerByReference, bytes: IntByReference): Boolean
        fun WTSFreeMemory(memory: Pointer?)
    }

    private val combase by lazy { Native.load("combase", Combase::class.java) }
    private val wtsapi by lazy { Native.load("wtsapi32", Wtsapi32::class.java) }

    private class Failure(hr: Int) : Exception("0x%08X".format(hr))

    private fun ok(hr: Int) { if (hr < 0) throw Failure(hr) }

    /** A COM method: the [slot]th of the object's table (0–2 IUnknown, 3–5 IInspectable, then the interface's own). */
    private fun call(obj: Pointer, slot: Int, vararg args: Any?): Int {
        val fn = Function.getFunction(obj.getPointer(0).getPointer(slot.toLong() * Native.POINTER_SIZE), Function.ALT_CONVENTION)
        return fn.invokeInt(arrayOf<Any?>(obj, *args))
    }

    private fun release(obj: Pointer?) { if (obj != null) call(obj, 2) }

    /**
     * Runs [block] on a thread of its own, in the Windows Runtime's multithreaded apartment (nothing of the caller's
     * apartment, an AWT thread's, is touched), and waits for it.
     */
    private fun <T> onOwnThread(block: () -> T): T {
        var result: Result<T>? = null
        val t = Thread {
            result = runCatching {
                val hr = combase.RoInitialize(1)                // RO_INIT_MULTITHREADED
                try { block() } finally { if (hr == 0 || hr == 1) combase.RoUninitialize() }
            }
        }
        t.isDaemon = true
        t.start()
        t.join()
        return result!!.getOrThrow()
    }

    private fun factory(iid: String): Pointer {
        val name = PointerByReference()
        ok(combase.WindowsCreateString(WString(CLASS), CLASS.length, name))
        try {
            val f = PointerByReference()
            ok(combase.RoGetActivationFactory(name.value, GUID(iid), f))
            return f.value
        } finally { combase.WindowsDeleteString(name.value) }
    }

    /** Waits for an IAsyncOperation of an enum and gives the enum's number; null when it was cancelled or failed. */
    private fun await(op: Pointer, giveUpAfterMs: Long?): Int? {
        val info = PointerByReference()
        ok(call(op, 0, GUID(IID_ASYNC_INFO), info))
        try {
            val status = IntByReference()
            val until = giveUpAfterMs?.let { System.currentTimeMillis() + it }
            var cancelled = false
            while (true) {
                ok(call(info.value, 7, status))                 // IAsyncInfo.get_Status: 0 started, 1 completed, 2 canceled, 3 error
                if (status.value != 0) break
                if (!cancelled && until != null && System.currentTimeMillis() > until) { call(info.value, 9); cancelled = true }
                Thread.sleep(100)
            }
            if (status.value != 1) return null
            val result = IntByReference()
            ok(call(op, 8, result))                             // IAsyncOperation.GetResults
            return result.value
        } finally {
            call(info.value, 10)                                // IAsyncInfo.Close
            release(info.value)
        }
    }

    /** Whether this account has Windows Hello (a PIN is enough). */
    fun availability(): Availability = try {
        onOwnThread {
            val statics = factory(IID_STATICS)
            try {
                val op = PointerByReference()
                ok(call(statics, 6, op))                        // CheckAvailabilityAsync
                try { await(op.value, 15_000) } finally { release(op.value) }
            } finally { release(statics) }
        }?.let { Availability.entries.getOrNull(it) } ?: Availability.Failed
    } catch (_: Throwable) {
        Availability.Failed
    }

    /** Asks for Windows Hello, its window over [window] (the app's HWND). */
    fun verify(window: Pointer?, message: String): Answer = try {
        onOwnThread {
            val interop = factory(IID_INTEROP)
            try {
                val text = PointerByReference()
                ok(combase.WindowsCreateString(WString(message), message.length, text))
                try {
                    val op = PointerByReference()
                    ok(call(interop, 6, window, text.value, GUID(IID_ASYNC_RESULT), op))     // RequestVerificationForWindowAsync
                    try { await(op.value, null) } finally { release(op.value) }
                } finally { combase.WindowsDeleteString(text.value) }
            } finally { release(interop) }
        }?.let { Answer.entries.getOrNull(it) } ?: Answer.Failed
    } catch (_: Throwable) {
        Answer.Failed
    }

    /** The app's window as Windows knows it, for the question to belong to (null: it stands on its own). */
    fun handle(window: java.awt.Window?): Pointer? = try { window?.let { Native.getWindowPointer(it) } } catch (_: Throwable) { null }

    /** Whether this Windows session is locked now (the lock screen is up); false when it can't be told. */
    fun sessionLocked(): Boolean = try {
        val buf = PointerByReference()
        val bytes = IntByReference()
        // WTS_CURRENT_SERVER_HANDLE, WTS_CURRENT_SESSION, WTSSessionInfoEx
        if (!wtsapi.WTSQuerySessionInformationW(null, -1, 25, buf, bytes) || buf.value == null) false
        else try {
            locked(buf.value.getByteArray(0, minOf(bytes.value, 64).coerceAtLeast(0)))
        } finally { wtsapi.WTSFreeMemory(buf.value) }
    } catch (_: Throwable) {
        false
    }

    /**
     * What WTSQuerySessionInformation's WTSINFOEXW says ([b], as many of its bytes as it gave): DWORD Level (1), then
     * WTSINFOEX_LEVEL1_W, aligned to 8 since it holds LARGE_INTEGERs: SessionId at 8, SessionState at 12, SessionFlags
     * at 16 (WTS_SESSIONSTATE_LOCK 0, UNLOCK 1, UNKNOWN 0xFFFFFFFF). Locked only for a plain 0 there; anything it
     * can't read is not locked (the app locks for that only, and must not lock again and again for nothing).
     */
    internal fun locked(b: ByteArray): Boolean {
        if (b.size < 20) return false
        val le = java.nio.ByteBuffer.wrap(b).order(java.nio.ByteOrder.LITTLE_ENDIAN)
        return le.getInt(0) == 1 && le.getInt(16) == 0
    }

    /** What to say under the lock, or in Settings, for an answer or an availability that isn't a yes. */
    fun problem(a: Answer): String? = when (a) {
        Answer.Verified, Answer.Canceled -> null
        Answer.DeviceNotPresent, Answer.NotConfiguredForUser -> notSetUp()
        Answer.DisabledByPolicy -> tr("Windows Hello is turned off on this computer by its administrator.")
        Answer.DeviceBusy -> tr("Windows Hello is busy. Try again in a moment.")
        Answer.RetriesExhausted -> tr("Too many tries. Try again in a moment.")
        Answer.Failed -> tr("Windows Hello didn't answer.")
    }

    fun problem(a: Availability): String? = when (a) {
        Availability.Available -> null
        Availability.DeviceNotPresent, Availability.NotConfiguredForUser -> notSetUp()
        Availability.DisabledByPolicy -> problem(Answer.DisabledByPolicy)
        Availability.DeviceBusy -> problem(Answer.DeviceBusy)
        Availability.Failed -> problem(Answer.Failed)
    }

    private fun notSetUp() = tr("Windows Hello isn't set up for this account. Set up a PIN, your face or a fingerprint in Windows Settings → Accounts → Sign-in options.")
}

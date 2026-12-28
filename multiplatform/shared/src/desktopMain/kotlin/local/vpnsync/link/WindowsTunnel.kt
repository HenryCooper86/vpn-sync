// The real TunnelSystem: the program in the app's resources, run as the person, or with Windows' question as an
// administrator (ShellExecuteEx, "runas"). Nothing here is loaded off Windows.
package local.vpnsync.link

import com.sun.jna.Native
import com.sun.jna.Pointer
import com.sun.jna.Structure
import com.sun.jna.WString
import com.sun.jna.platform.win32.Advapi32
import com.sun.jna.platform.win32.Kernel32
import com.sun.jna.platform.win32.WinNT
import com.sun.jna.ptr.IntByReference
import com.sun.jna.ptr.ShortByReference
import com.sun.jna.win32.StdCallLibrary
import java.io.File
import java.io.IOException
import java.util.concurrent.TimeUnit

class WindowsTunnel(
    /** The folder with vpn-sync-tunnel.exe, wireguard.dll and its licence, for this computer's processor. */
    private val folder: File = File(File(System.getProperty("compose.application.resources.dir").orEmpty(), "tunnel"), arch(nativeMachine())),
    private val programFiles: File = File(System.getenv("ProgramFiles") ?: "C:\\Program Files"),
) : TunnelSystem {
    private val exe = File(folder, "vpn-sync-tunnel.exe")

    override val present: Boolean get() = exe.isFile && File(folder, "wireguard.dll").isFile
    override val installed: Boolean get() = File(programFiles, "VPN Sync Tunnel").isDirectory

    override fun run(args: List<String>, stdin: String?, seconds: Long): TunnelRan {
        val p = try { ProcessBuilder(listOf(exe.absolutePath) + args).start() } catch (_: IOException) { return TunnelRan(TunnelRan.NOT_RUN) }
        var out = ""; var err = ""
        // (read beside the wait, or one that hangs would never be given up on)
        val readers = listOf(
            Thread { out = try { p.inputStream.bufferedReader().readText() } catch (_: IOException) { "" } },
            Thread { err = try { p.errorStream.bufferedReader().readText().takeLast(4000) } catch (_: IOException) { "" } },
        ).onEach { it.isDaemon = true; it.start() }
        try { p.outputStream.use { o -> if (stdin != null) o.write(stdin.toByteArray()) } } catch (_: IOException) {}
        if (!p.waitFor(seconds, TimeUnit.SECONDS)) { p.destroyForcibly(); return TunnelRan(TunnelRan.NOT_ANSWERED) }
        readers.forEach { it.join(2000) }
        return TunnelRan(p.exitValue(), out, err)
    }

    override fun elevated(args: List<String>): Int? {
        var result: Result<Int?>? = null
        // (a thread of its own: ShellExecuteEx wants COM set up on it)
        val t = Thread { result = runCatching { runAs(args) } }
        t.isDaemon = true
        t.start()
        t.join()
        return result!!.getOrDefault(TunnelRan.NOT_RUN)
    }

    private fun runAs(args: List<String>): Int? {
        ole32.CoInitializeEx(null, 0x2 or 0x4)      // apartment threaded, without OLE1's
        val info = ShellInfo()
        info.cbSize = info.size()
        // the process's handle; done before the call returns; no message boxes of Windows' own
        info.fMask = 0x40 or 0x100 or 0x400
        info.lpVerb = WString("runas")
        info.lpFile = WString(exe.absolutePath)
        info.lpParameters = WString(args.joinToString(" ") { quoted(it) })
        info.nShow = 0                              // SW_HIDE
        if (!shell32.ShellExecuteExW(info)) return if (Native.getLastError() == CANCELLED) null else TunnelRan.NOT_RUN
        val process = WinNT.HANDLE(info.hProcess ?: return TunnelRan.NOT_RUN)
        try {
            val k = Kernel32.INSTANCE
            if (k.WaitForSingleObject(process, 15 * 60 * 1000) != 0) return 15
            val code = IntByReference()
            return if (k.GetExitCodeProcess(process, code)) code.value else TunnelRan.NOT_RUN
        } finally { Kernel32.INSTANCE.CloseHandle(process) }
    }

    override fun userSid(): String {
        val token = WinNT.HANDLEByReference()
        if (!Advapi32.INSTANCE.OpenProcessToken(Kernel32.INSTANCE.GetCurrentProcess(), WinNT.TOKEN_QUERY, token)) return ""
        // (the SID as it stands: asking for the account's name too fails for one of a domain that can't be reached)
        return try {
            val size = IntByReference()
            Advapi32.INSTANCE.GetTokenInformation(token.value, WinNT.TOKEN_INFORMATION_CLASS.TokenUser, null, 0, size)
            val user = WinNT.TOKEN_USER(size.value)
            if (Advapi32.INSTANCE.GetTokenInformation(token.value, WinNT.TOKEN_INFORMATION_CLASS.TokenUser, user, size.value, size)) user.User.Sid.sidString else ""
        } finally { Kernel32.INSTANCE.CloseHandle(token.value) }
    }

    /** SHELLEXECUTEINFOW. */
    @Structure.FieldOrder("cbSize", "fMask", "hwnd", "lpVerb", "lpFile", "lpParameters", "lpDirectory", "nShow", "hInstApp", "lpIDList", "lpClass", "hkeyClass", "dwHotKey", "hIcon", "hProcess")
    class ShellInfo : Structure() {
        @JvmField var cbSize: Int = 0
        @JvmField var fMask: Int = 0
        @JvmField var hwnd: Pointer? = null
        @JvmField var lpVerb: WString? = null
        @JvmField var lpFile: WString? = null
        @JvmField var lpParameters: WString? = null
        @JvmField var lpDirectory: WString? = null
        @JvmField var nShow: Int = 0
        @JvmField var hInstApp: Pointer? = null
        @JvmField var lpIDList: Pointer? = null
        @JvmField var lpClass: WString? = null
        @JvmField var hkeyClass: Pointer? = null
        @JvmField var dwHotKey: Int = 0
        @JvmField var hIcon: Pointer? = null
        @JvmField var hProcess: Pointer? = null
    }

    @Suppress("FunctionName")
    private interface Shell32 : StdCallLibrary { fun ShellExecuteExW(info: ShellInfo): Boolean }
    @Suppress("FunctionName")
    private interface Ole32 : StdCallLibrary { fun CoInitializeEx(reserved: Pointer?, how: Int): Int }
    @Suppress("FunctionName")
    private interface Wow : StdCallLibrary { fun IsWow64Process2(process: WinNT.HANDLE, processMachine: ShortByReference, nativeMachine: ShortByReference): Boolean }

    private val shell32 by lazy { Native.load("shell32", Shell32::class.java) }
    private val ole32 by lazy { Native.load("ole32", Ole32::class.java) }

    companion object {
        private const val CANCELLED = 1223

        /** The computer's own kind of processor, which the Java that runs needn't be: an x64 one runs on ARM too. 0: not told. */
        fun nativeMachine(): Int = try {
            val process = ShortByReference(); val machine = ShortByReference()
            val k = Native.load("kernel32", Wow::class.java)
            if (k.IsWow64Process2(Kernel32.INSTANCE.GetCurrentProcess(), process, machine)) machine.value.toInt() and 0xffff else 0
        } catch (_: Throwable) { 0 }

        /** The folder's name for that machine. */
        fun arch(machine: Int): String = if (machine == 0xAA64) "arm64" else "amd64"

        /** [arg] as Windows' own way of splitting a command line reads it back. */
        fun quoted(arg: String): String {
            if (arg.isNotEmpty() && arg.none { it == ' ' || it == '\t' || it == '"' }) return arg
            val out = StringBuilder("\"")
            var slashes = 0
            for (c in arg) {
                if (c == '\\') { slashes++; continue }
                // (backslashes count only before a quote)
                repeat(if (c == '"') slashes * 2 + 1 else slashes) { out.append('\\') }
                slashes = 0
                out.append(c)
            }
            repeat(slashes * 2) { out.append('\\') }
            return out.append('"').toString()
        }
    }
}

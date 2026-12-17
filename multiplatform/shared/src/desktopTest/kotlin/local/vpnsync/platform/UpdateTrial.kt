package local.vpnsync.platform

import java.io.File
import java.util.concurrent.Executors
import kotlin.system.exitProcess
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import local.vpnsync.Strings
import local.vpnsync.store.Store
import local.vpnsync.store.Updating
import local.vpnsync.store.checkLatest
import local.vpnsync.store.startUpdate

/**
 * Not a test itself: a program for trying the Update button on a real Linux system, with an installed copy of the
 * app (tests/updates/linux-trial.sh runs it in a container). It runs on the installed copy's own jars and its
 * launcher's path, so it finds how that copy was installed as the app does; asks "GitHub" (a stand-in in the
 * container) for the newest version; and does what pressing Update does, with a throwaway key given here. What it
 * changes is only the key, and, with --root-stand-in, pkexec: `sudo -n` with pkexec's clean environment (a container
 * has no password window).
 *
 *   <app>/lib/runtime/bin/java -cp <the jars in <app>/lib/app, and these classes> "-Djpackage.app-path=<app>/bin/VPN Sync" \
 *       local.vpnsync.platform.UpdateTrialKt <public key> [--root-stand-in]
 */
fun main(args: Array<String>) {
    val key = args[0]
    val launcher = File(System.getProperty("jpackage.app-path") ?: error("no jpackage.app-path"))
    // the installed copy's version, as its launcher gives it to the app
    val cfg = File(launcher.parentFile.parentFile, "lib/app/${launcher.name}.cfg").readText()
    AppInfo.version = Regex("-Dvpnsync.version=([0-9.]+)").find(cfg)!!.groupValues[1]
    val platform = DesktopPlatform()
    Platforms.current = platform
    runBlocking { Strings.load() }
    val way = platform.selfUpdate as? DesktopSelfUpdate
    println("trial: this copy is ${AppInfo.version}, installed as ${way?.install}")
    if (way == null) exitProcess(2)
    if ("--root-stand-in" in args) way.elevate = listOf("sudo", "-n", "env", "-i", "PATH=/usr/sbin:/usr/bin:/sbin:/bin")
    val main = Executors.newSingleThreadExecutor().asCoroutineDispatcher()
    val store = Store(platform = platform, main = main)
    platform.quit = { println("trial: the app quits"); store.end(); exitProcess(0) }
    runBlocking(main) {
        store.updateKeys = listOf(key)
        store.checkLatest()
        val v = store.newVersion ?: run { println("trial: no newer version"); exitProcess(3) }
        println("trial: VPN Sync $v is out; Update says beforehand: ${way.note(v)}; its file: ${way.fileName(v)}")
        store.startUpdate()
        var last: Updating? = null
        var waited = 0
        while (waited < 20 * 60 * 10) {
            val u = store.updating
            if (u != last && (u !is Updating.Downloading || last !is Updating.Downloading || u.done == u.total)) { println("trial:   $u"); last = u }
            if (u == null || u is Updating.Stopped) { println("trial: stopped"); exitProcess(1) }
            delay(100); waited++
        }
        exitProcess(4)
    }
}

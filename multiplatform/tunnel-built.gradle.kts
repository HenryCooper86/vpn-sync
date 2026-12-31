// For the phone's and the TV's app, which set extra["tunnelAbis"]: no APK is packaged without the VPN library that
// androidtunnel/build.sh makes from the sources as they are now. (Only packaging asks: everything else works without it.)
@Suppress("UNCHECKED_CAST")
val abis = extra["tunnelAbis"] as List<String>
val tunnel = rootProject.file("../androidtunnel")

val tunnelIsBuilt = tasks.register("tunnelIsBuilt") {
    val folder = tunnel          // (a script's own variable can't go in Gradle's configuration cache)
    val kinds = abis
    doLast {
        // (without it the app would be built all the same, and never connect)
        val missing = kinds.map { folder.resolve("out/jniLibs/$it/libvpnsync-tunnel.so") }.filter { !it.isFile }
        if (missing.isNotEmpty()) throw GradleException("The VPN library isn't built: run androidtunnel/build.sh first (missing: ${missing.joinToString()})")

        // What a library is made from, as one number: worked out here as build.sh does it, which says what goes into it
        fun sha(bytes: ByteArray) = java.security.MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
        val listing = folder.walkTopDown()
            .onEnter { !(it.parentFile == folder && (it.name == "out" || it.name == "build")) }
            .filter { it.isFile }
            .map { it.relativeTo(folder).invariantSeparatorsPath }
            .filter { path ->
                val name = path.substringAfterLast('/')
                (name.endsWith(".go") || name.endsWith(".c") || name in setOf("go.mod", "go.sum", "build.sh")) &&
                    !name.endsWith("_test.go") && "testdata" !in path.split('/').dropLast(1)
            }
            .sorted()
            .joinToString("") { "${sha(folder.resolve(it).readBytes())}  $it\n" }
        val now = sha(listing.toByteArray())
        val old = kinds.filter { abi -> folder.resolve("out/stamps/$abi").let { !it.isFile || it.readText().trim() != now } }
        if (old.isNotEmpty()) throw GradleException("The VPN library is out of date: run androidtunnel/build.sh first (made from other sources than these: ${old.joinToString()})")
    }
}
tasks.configureEach { if (name.startsWith("merge") && name.endsWith("JniLibFolders")) dependsOn(tunnelIsBuilt) }

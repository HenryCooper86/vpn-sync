// For the phone's and the TV's app, which set extra["tunnelAbis"]: no APK is packaged without the VPN libraries that
// androidtunnel/build.sh and androidopenvpn/build.sh make from the sources as they are now. (Only packaging asks: everything
// else works without them.)
@Suppress("UNCHECKED_CAST")
val abis = extra["tunnelAbis"] as List<String>
val repository = rootProject.file("..")

val tunnelIsBuilt = tasks.register("tunnelIsBuilt") {
    val folder = repository          // (a script's own variable can't go in Gradle's configuration cache)
    val kinds = abis
    doLast {
        fun sha(bytes: ByteArray) = java.security.MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
        // What each is made from: worked out here as its build.sh does it, which says what goes into it
        fun goes(source: String, path: String): Boolean {
            val name = path.substringAfterLast('/')
            return if (source == "androidtunnel")
                (name.endsWith(".go") || name.endsWith(".c") || name in setOf("go.mod", "go.sum", "build.sh")) &&
                    !name.endsWith("_test.go") && "testdata" !in path.split('/').dropLast(1)
            else path in setOf("CMakeLists.txt", "build.sh", "fetch.sh") || !name.startsWith(".") && (path.startsWith("jni/") || path.startsWith("patches/"))
        }
        for ((source, library, called) in listOf(
            Triple("androidtunnel", "libvpnsync-tunnel.so", "The VPN library"), Triple("androidopenvpn", "libvpnsync-openvpn.so", "The OpenVPN library"),
        )) {
            val from = folder.resolve(source)
            // (without it the app would be built all the same, and never connect)
            val missing = kinds.map { from.resolve("out/jniLibs/$it/$library") }.filter { !it.isFile }
            if (missing.isNotEmpty()) throw GradleException("$called isn't built: run $source/build.sh first (missing: ${missing.joinToString()})")

            // As one number, from the files by their paths in byte order
            val listing = from.walkTopDown()
                .onEnter { !(it.parentFile == from && (it.name == "out" || it.name == "build")) }
                .filter { it.isFile }
                .map { it.relativeTo(from).invariantSeparatorsPath }
                .filter { goes(source, it) }
                .sorted()
                .joinToString("") { "${sha(from.resolve(it).readBytes())}  $it\n" }
            val now = sha(listing.toByteArray())
            // (a stamp's first line; the second is the library that it was written for)
            fun stamp(abi: String) = from.resolve("out/stamps/$abi").let { if (it.isFile) it.readLines() else emptyList() }
            val old = kinds.filter { stamp(it).firstOrNull() != now }
            if (old.isNotEmpty()) throw GradleException("$called is out of date: run $source/build.sh first (made from other sources than these: ${old.joinToString()})")
            val others = kinds.filter { stamp(it).getOrNull(1) != sha(from.resolve("out/jniLibs/$it/$library").readBytes()) }
            if (others.isNotEmpty()) throw GradleException("$called isn't the one that $source/build.sh made: run it again (${others.joinToString()})")
        }
    }
}
tasks.configureEach { if (name.startsWith("merge") && name.endsWith("JniLibFolders")) dependsOn(tunnelIsBuilt) }

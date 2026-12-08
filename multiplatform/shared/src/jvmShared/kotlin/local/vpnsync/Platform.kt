package local.vpnsync

/** The SSH library's version, to show that jvmShared code reaches both targets. */
fun sshLibrary(): String = net.schmizz.sshj.SSHClient::class.java.`package`?.implementationVersion ?: "sshj"

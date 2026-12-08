package local.vpnsync

internal actual fun formatJava(format: String, args: Array<out Any?>): String = String.format(format, *args)

package local.vpnsync.platform

/** What the app knows about itself, set at start: Android from its package, the desktop from the launcher's property. */
object AppInfo {
    /** "1.9.0"; empty when it isn't known (tests). */
    var version: String = ""
}

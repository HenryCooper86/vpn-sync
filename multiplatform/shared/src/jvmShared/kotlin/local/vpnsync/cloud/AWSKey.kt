package local.vpnsync.cloud

import kotlinx.serialization.Serializable

/** An AWS access key (Lightsail's Start/Stop Server), as the Mac exports it. */
@Serializable
data class AWSKey(val keyID: String, val secret: String) {
    /** (never the secret, should one end up in a log) */
    override fun toString(): String = "AWSKey($keyID)"
}

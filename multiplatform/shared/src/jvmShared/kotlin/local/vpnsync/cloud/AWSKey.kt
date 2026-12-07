package local.vpnsync.cloud

import kotlinx.serialization.Serializable

/** An AWS access key (Lightsail's Start/Stop Server), as the Mac exports it. */
@Serializable
data class AWSKey(val keyID: String, val secret: String)

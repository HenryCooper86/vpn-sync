package local.vpnsync.platform

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import androidx.activity.result.ActivityResult
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContracts
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/**
 * What the platform needs an activity for: other apps' screens that answer (the system's file pickers) and the
 * fingerprint or screen lock prompt. MainActivity [attach]es itself in onCreate, before it starts, as Android wants.
 *
 * The bridge outlives the activity: when the activity is made again (the screen turned, the language changed)
 * while a picker or the prompt is open, the new one attaches, Android hands the answer to its launcher, and the
 * caller that is waiting gets it. When the activity goes for good (Back), a waiting caller gets "cancelled".
 * One request at a time.
 */
class ActivityBridge {
    private var activity: FragmentActivity? = null
    private var launcher: ActivityResultLauncher<Intent>? = null
    private var prompt: BiometricPrompt? = null
    private var pendingResult: CompletableDeferred<ActivityResult?>? = null
    private var pendingUnlock: CompletableDeferred<Boolean>? = null
    private val one = Mutex()

    /** The activity on screen now, if there is one. */
    val current: Activity? get() = activity

    /**
     * A picker, the save screen or the unlock prompt is in front, waiting to answer: the app hasn't been left (as
     * an iPhone's picker doesn't leave the app), so it isn't locked and its connections stay open meanwhile.
     */
    val waiting: Boolean get() = pendingResult?.isActive == true || pendingUnlock?.isActive == true

    fun attach(a: FragmentActivity) {
        activity = a
        launcher = a.registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { r ->
            pendingResult?.complete(r)
            pendingResult = null
        }
        prompt = BiometricPrompt(a, ContextCompat.getMainExecutor(a), object : BiometricPrompt.AuthenticationCallback() {
            override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult) = unlocked(true)
            override fun onAuthenticationError(errorCode: Int, errString: CharSequence) = unlocked(false)
            // (onAuthenticationFailed: one finger that didn't match; the prompt stays and says so)
        })
        a.lifecycle.addObserver(object : DefaultLifecycleObserver {
            override fun onDestroy(owner: LifecycleOwner) {
                if (activity !== a) return
                activity = null
                launcher = null
                prompt = null
                if (!a.isChangingConfigurations) {
                    pendingResult?.complete(null)
                    pendingResult = null
                    unlocked(false)
                }
            }
        })
    }

    private fun unlocked(ok: Boolean) {
        pendingUnlock?.complete(ok)
        pendingUnlock = null
    }

    /** Starts [intent] for its answer; null when nothing can handle it or the activity is gone. */
    suspend fun result(intent: Intent): ActivityResult? = one.withLock {
        withContext(Dispatchers.Main) {
            val l = launcher ?: return@withContext null
            val d = CompletableDeferred<ActivityResult?>()
            pendingResult = d
            try {
                l.launch(intent)
            } catch (_: ActivityNotFoundException) {
                pendingResult = null
                return@withContext null
            }
            d.await()
        }
    }

    /** Asks for the fingerprint, face or screen lock; false when cancelled or there's no activity. */
    suspend fun unlock(info: BiometricPrompt.PromptInfo): Boolean = one.withLock {
        withContext(Dispatchers.Main) {
            val p = prompt ?: return@withContext false
            val d = CompletableDeferred<Boolean>()
            pendingUnlock = d
            try {
                p.authenticate(info)
            } catch (_: Exception) {
                pendingUnlock = null
                return@withContext false
            }
            d.await()
        }
    }
}

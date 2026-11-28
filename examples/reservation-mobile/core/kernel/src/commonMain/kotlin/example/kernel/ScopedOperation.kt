package example.kernel

import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withTimeoutOrNull
import kotlin.coroutines.cancellation.CancellationException
import kotlin.time.Duration

suspend fun <T> observeWithTimeout(timeout: Duration, unconfirmed: T, call: suspend () -> T): T {
    val observation = try {
        withTimeoutOrNull(timeout) { call() } ?: unconfirmed
    } catch (e: CancellationException) {
        unconfirmed
    } catch (@Suppress("TooGenericExceptionCaught") e: Exception) {
        unconfirmed
    }
    currentCoroutineContext().ensureActive()
    return observation
}

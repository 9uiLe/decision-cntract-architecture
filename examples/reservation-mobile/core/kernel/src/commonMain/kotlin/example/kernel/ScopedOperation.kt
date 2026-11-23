package example.kernel

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import kotlin.coroutines.cancellation.CancellationException
import kotlin.time.Duration

// Core の排他区間内で親に登録してから受付を公開し、呼び出し側が排他区間の外で start する。
fun CoroutineScope.registerOperation(
    accept: () -> Unit,
    interrupted: () -> Unit,
    run: suspend () -> Unit,
): Job? {
    if (!isActive) return null
    val job = launch(start = CoroutineStart.LAZY) { run() }
    if (job.isCancelled) return null
    accept()
    job.invokeOnCompletion { cause -> if (cause != null) interrupted() }
    return job
}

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

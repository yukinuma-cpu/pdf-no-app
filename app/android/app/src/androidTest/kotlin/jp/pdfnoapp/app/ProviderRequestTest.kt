package jp.pdfnoapp.app

import android.os.Handler
import android.os.Looper
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit.SECONDS
import java.util.concurrent.atomic.AtomicBoolean
import org.junit.Assert.assertTrue
import org.junit.Test

class ProviderRequestTest {
    @Test
    fun timeoutKeepsOtherReadsAvailableAndDiscardsLateResult() {
        val main = Handler(Looper.getMainLooper())
        val incoming = FileAccessChannel.providerWorkers()
        val reads = FileAccessChannel.providerWorkers()
        val disposed = AtomicBoolean(false)
        val release = CountDownLatch(1)
        val started = CountDownLatch(2)
        val timedOut = CountDownLatch(2)
        val discarded = CountDownLatch(2)
        val rejected = CountDownLatch(1)
        val read = CountDownLatch(1)
        try {
            repeat(2) {
                runProviderRequest(
                    incoming, main, disposed, 100,
                    complete = { if (it.isFailure) timedOut.countDown() },
                    discard = { discarded.countDown() },
                ) {
                    started.countDown()
                    release.await(10, SECONDS)
                }
            }
            assertTrue(started.await(5, SECONDS))
            assertTrue(timedOut.await(5, SECONDS))
            runProviderRequest(
                incoming, main, disposed, 10_000,
                complete = { if (it.isFailure) rejected.countDown() },
                discard = {},
            ) { Unit }
            runProviderRequest(
                reads, main, disposed, 10_000,
                complete = { if (it.isSuccess) read.countDown() },
                discard = {},
            ) { Unit }
            assertTrue(rejected.await(1, SECONDS))
            assertTrue(read.await(5, SECONDS))
            release.countDown()
            assertTrue(discarded.await(5, SECONDS))
        } finally {
            release.countDown()
            incoming.shutdownNow()
            reads.shutdownNow()
        }
    }
}

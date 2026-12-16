package com.didichou.inkpaper

import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.async
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * [AnalyticsWorkerRunner] 的纯 JVM 回归：验证 Flutter 生命周期操作被调度到主线程、等待
 * Dart 结果期间两个线程都不被占住，以及超时/取消/异常都会先清理引擎再返回。
 *
 * 用「单线程 executor + asCoroutineDispatcher」分别模拟主线程与 Worker 后台线程，
 * 不引入 Robolectric，也不碰真实 Flutter 引擎或统计接口。
 */
class AnalyticsWorkerRunnerTest {

    private class Threads(
        val executor: ExecutorService,
        val dispatcher: CoroutineDispatcher,
    )

    private fun singleThreadDispatcher(name: String): Threads {
        val executor = Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, name).apply { isDaemon = true }
        }
        return Threads(executor, executor.asCoroutineDispatcher())
    }

    private class FakeEngine : HeadlessAnalyticsEngine {
        val started = CompletableDeferred<Unit>()
        val closed = CompletableDeferred<Unit>()

        @Volatile var startThread: Thread? = null
        @Volatile var closeThread: Thread? = null
        @Volatile var failOnStart: Throwable? = null

        private var onResult: ((String) -> Unit)? = null

        override fun start(entrypoint: String, onResult: (String) -> Unit) {
            startThread = Thread.currentThread()
            failOnStart?.let {
                started.complete(Unit)
                throw it
            }
            this.onResult = onResult
            started.complete(Unit)
        }

        override fun close() {
            closeThread = Thread.currentThread()
            closed.complete(Unit)
        }

        fun emit(message: String) {
            onResult?.invoke(message)
        }
    }

    @Test
    fun `start and close run on the main dispatcher and ok maps to success`() = runBlocking {
        val main = singleThreadDispatcher("test-main")
        val worker = singleThreadDispatcher("test-worker")
        try {
            val engine = FakeEngine()
            val runner = AnalyticsWorkerRunner(main.dispatcher, 5_000L, engine)

            val outcome = async(worker.dispatcher) { runner.run("entry") }
            engine.started.await()
            assertEquals(withContext(main.dispatcher) { Thread.currentThread() }, engine.startThread)

            withContext(main.dispatcher) { engine.emit("ok") }
            assertTrue(outcome.await())

            assertEquals(withContext(main.dispatcher) { Thread.currentThread() }, engine.closeThread)
        } finally {
            main.executor.shutdownNow()
            worker.executor.shutdownNow()
        }
    }

    @Test
    fun `retry reply maps to retry outcome`() = runBlocking {
        val main = singleThreadDispatcher("test-main")
        val worker = singleThreadDispatcher("test-worker")
        try {
            val engine = FakeEngine()
            val runner = AnalyticsWorkerRunner(main.dispatcher, 5_000L, engine)

            val outcome = async(worker.dispatcher) { runner.run("entry") }
            engine.started.await()
            withContext(main.dispatcher) { engine.emit("retry") }

            assertFalse(outcome.await())
        } finally {
            main.executor.shutdownNow()
            worker.executor.shutdownNow()
        }
    }

    @Test
    fun `waiting for the result does not block the worker thread`() = runBlocking {
        val main = singleThreadDispatcher("test-main")
        val worker = singleThreadDispatcher("test-worker")
        try {
            val engine = FakeEngine()
            val runner = AnalyticsWorkerRunner(main.dispatcher, 5_000L, engine)

            var outcome = false
            val runJob = launch(worker.dispatcher) { outcome = runner.run("entry") }
            engine.started.await()

            // 同一个后台单线程上再排一个任务：若 run() 是阻塞等待（如 CountDownLatch），
            // 它永远轮不到执行。
            val progressed = CompletableDeferred<Unit>()
            launch(worker.dispatcher) { progressed.complete(Unit) }
            withTimeout(1_000L) { progressed.await() }

            assertFalse("等待结果时 run() 不应已经结束", runJob.isCompleted)

            withContext(main.dispatcher) { engine.emit("ok") }
            runJob.join()
            assertTrue(outcome)
        } finally {
            main.executor.shutdownNow()
            worker.executor.shutdownNow()
        }
    }

    @Test
    fun `waiting for the result leaves the main dispatcher free`() = runBlocking {
        val main = singleThreadDispatcher("test-main")
        val worker = singleThreadDispatcher("test-worker")
        try {
            val engine = FakeEngine()
            val runner = AnalyticsWorkerRunner(main.dispatcher, 5_000L, engine)

            val runJob = launch(worker.dispatcher) { runner.run("entry") }
            engine.started.await()

            // 主线程必须保持空闲：若把等待放到主线程（阻塞），进入主线程会一直卡到超时。
            withTimeout(1_000L) {
                withContext(main.dispatcher) { /* 能进入主线程即说明没被占住 */ }
            }
            assertFalse(runJob.isCompleted)

            withContext(main.dispatcher) { engine.emit("ok") }
            runJob.join()
        } finally {
            main.executor.shutdownNow()
            worker.executor.shutdownNow()
        }
    }

    @Test
    fun `timeout returns retry and still closes the engine on the main thread`() = runBlocking {
        val main = singleThreadDispatcher("test-main")
        val worker = singleThreadDispatcher("test-worker")
        try {
            val engine = FakeEngine()
            val runner = AnalyticsWorkerRunner(main.dispatcher, 150L, engine)

            val startedAt = System.nanoTime()
            val outcome = withContext(worker.dispatcher) { runner.run("entry") }
            val elapsedMillis = (System.nanoTime() - startedAt) / 1_000_000

            assertFalse("超时应按重试处理", outcome)
            assertTrue("应当确实等待了超时时长，实际 $elapsedMillis ms", elapsedMillis >= 120L)
            assertEquals(withContext(main.dispatcher) { Thread.currentThread() }, engine.closeThread)
            assertTrue(engine.closed.isCompleted)
        } finally {
            main.executor.shutdownNow()
            worker.executor.shutdownNow()
        }
    }

    @Test
    fun `cancellation propagates and still closes the engine`() = runBlocking {
        val main = singleThreadDispatcher("test-main")
        val worker = singleThreadDispatcher("test-worker")
        try {
            val engine = FakeEngine()
            val runner = AnalyticsWorkerRunner(main.dispatcher, 5_000L, engine)

            val runJob = launch(worker.dispatcher) { runner.run("entry") }
            engine.started.await()

            runJob.cancel()
            runJob.join()

            assertTrue("取消必须向外传播（不能被吞成正常返回）", runJob.isCancelled)
            assertTrue("取消后仍应销毁引擎", engine.closed.isCompleted)
            assertEquals(withContext(main.dispatcher) { Thread.currentThread() }, engine.closeThread)
        } finally {
            main.executor.shutdownNow()
            worker.executor.shutdownNow()
        }
    }

    @Test
    fun `engine startup failure propagates and still releases resources`() = runBlocking {
        val main = singleThreadDispatcher("test-main")
        val worker = singleThreadDispatcher("test-worker")
        try {
            val engine = FakeEngine().apply { failOnStart = IllegalStateException("boom") }
            val runner = AnalyticsWorkerRunner(main.dispatcher, 5_000L, engine)

            val error = try {
                withContext(worker.dispatcher) { runner.run("entry") }
                null
            } catch (throwable: Throwable) {
                throwable
            }

            assertTrue("启动异常应向外传播，交给 doWork 映射成 retry", error is IllegalStateException)
            assertEquals(withContext(main.dispatcher) { Thread.currentThread() }, engine.closeThread)
            assertTrue(engine.closed.isCompleted)
        } finally {
            main.executor.shutdownNow()
            worker.executor.shutdownNow()
        }
    }
}

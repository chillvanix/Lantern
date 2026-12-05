//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.support

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlin.time.Duration.Companion.milliseconds
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout

/** The same cases as the Swift side's ChangeBufferTests, plus the late-subscriber guarantee. */
class ChangeBufferTest {
    private data class Item(val id: Int, val value: String = "")

    private data class Blob(val id: Int, val size: Long)

    private fun items(capacity: Int) = ChangeBuffer<Int, Item>(capacity, key = Item::id)

    private fun blobs(maximumCost: Long) = ChangeBuffer<Int, Blob>(capacity = 100, maximumCost = maximumCost, key = Blob::id, cost = Blob::size)

    @Test
    fun evictsTheOldestBeyondCapacity() {
        val buffer = items(capacity = 3)
        (1..5).forEach { buffer.upsert(Item(it)) }
        assertEquals(listOf(3, 4, 5), buffer.history().map(Item::id))
    }

    @Test
    fun coalescesPendingChangesPerElement() {
        val buffer = items(capacity = 10)
        buffer.upsert(Item(1, "a"))
        buffer.upsert(Item(2, "b"))
        buffer.update(1) { it.copy(value = "a2") }

        assertEquals(listOf(Item(1, "a2"), Item(2, "b")), buffer.takePending())
        assertEquals(emptyList(), buffer.takePending())
    }

    @Test
    fun replacingAnElementKeepsItsPlaceInHistory() {
        val buffer = items(capacity = 10)
        buffer.upsert(Item(1, "a"))
        buffer.upsert(Item(2, "b"))
        buffer.upsert(Item(1, "a2"))
        assertEquals(listOf(Item(1, "a2"), Item(2, "b")), buffer.history())
    }

    @Test
    fun survivesConcurrentWriters() = runBlocking<Unit> {
        val buffer = items(capacity = 10_000)
        List(8) { writer ->
            async(Dispatchers.Default) { repeat(500) { buffer.upsert(Item(writer * 1_000 + it)) } }
        }.awaitAll()
        assertEquals(4_000, buffer.history().size)
        assertEquals(4_000, buffer.takePending().size)
    }

    @Test
    fun evictsTheOldestWhenOverBudget() {
        val buffer = blobs(maximumCost = 10)
        (1..4).forEach { buffer.upsert(Blob(it, size = 4)) }
        assertEquals(listOf(3, 4), buffer.history().map(Blob::id))
        assertEquals(8, buffer.totalCost)
    }

    @Test
    fun growingAnElementCanEvictOthers() {
        val buffer = blobs(maximumCost = 10)
        buffer.upsert(Blob(1, size = 3))
        buffer.upsert(Blob(2, size = 3))
        buffer.update(2) { it.copy(size = 9) } // The response body arrived.
        assertEquals(listOf(2), buffer.history().map(Blob::id))
        assertEquals(9, buffer.totalCost)
    }

    @Test
    fun keepsTheNewestEvenIfItAloneIsOverBudget() {
        val buffer = blobs(maximumCost = 10)
        buffer.upsert(Blob(1, size = 50))
        assertEquals(listOf(1), buffer.history().map(Blob::id))
    }

    @Test
    fun aBurstOfChangesArrivesAsOneBatch() = runBlocking<Unit> {
        val buffer = items(capacity = 100)
        val batches = Channel<List<Item>>(Channel.UNLIMITED)
        val consumer = launch(Dispatchers.Default) { buffer.forEachBatch(coalescing = 50.milliseconds) { batches.send(it) } }

        (1..20).forEach { buffer.upsert(Item(it)) }
        assertEquals(20, withTimeout(5.seconds) { batches.receive() }.size)
        consumer.cancel()
    }

    /** Lantern.stop() cancels the old consumer; one that starts later must still get what is pending. */
    @Test
    fun aLateConsumerStillGetsWhatIsPending() = runBlocking<Unit> {
        val buffer = items(capacity = 10)
        buffer.upsert(Item(1))
        val batches = Channel<List<Item>>(Channel.UNLIMITED)
        val consumer = launch(Dispatchers.Default) { buffer.forEachBatch(coalescing = 10.milliseconds) { batches.send(it) } }

        assertEquals(listOf(Item(1)), withTimeout(5.seconds) { batches.receive() })
        consumer.cancel()
        assertTrue(buffer.takePending().isEmpty())
    }
}

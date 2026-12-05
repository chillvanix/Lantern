//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.support

import kotlin.time.Duration
import kotlin.time.Duration.Companion.milliseconds
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update

/**
 * A bounded, thread-safe history plus the set of changes not yet sent to hosts: the Kotlin
 * counterpart of the Swift SDK's `ChangeBuffer`.
 *
 * Producers (an OkHttp interceptor, a log call on any thread) need a synchronous, ordered
 * append, which is why this is a lock and not a coroutine. A consumer waits on [version] —
 * a conflated signal, so a burst of 1,000 appends wakes it once — and then drains
 * [takePending] in one batch ([forEachBatch] does both).
 *
 * Bounded twice: by element count and by total cost (bytes), whichever is hit first evicts
 * the oldest elements. The newest element always stays, however costly.
 *
 * @param key an element's identity: [upsert] replaces the element with the same key.
 * @param cost an element's weight against [maximumCost], e.g. its body sizes.
 */
internal class ChangeBuffer<K : Any, E : Any>(
    val capacity: Int,
    val maximumCost: Long = Long.MAX_VALUE,
    private val key: (E) -> K,
    private val cost: (E) -> Long = { 0 },
) {
    private val lock = Any()

    /** Insertion order is history order; replacing an element keeps its place. */
    private val elements = LinkedHashMap<K, E>()
    private val costs = HashMap<K, Long>()

    /** Changed since the last [takePending], in the order they first changed. */
    private val pending = LinkedHashSet<K>()
    private var currentCost = 0L
    private val changes = MutableStateFlow(0L)

    init {
        require(capacity > 0) { "A change buffer needs room for at least one element" }
    }

    /**
     * Increases with every change. A [StateFlow], so a collector that starts late still
     * sees the latest value — and drains whatever is pending — instead of waiting for the
     * next change to wake it.
     */
    val version: StateFlow<Long> = changes.asStateFlow()

    val totalCost: Long get() = synchronized(lock) { currentCost }

    /** Inserts an element, or replaces the one with the same key. */
    fun upsert(element: E) {
        val elementCost = cost(element)
        synchronized(lock) {
            val id = key(element)
            elements[id] = element
            markChanged(id, elementCost)
        }
        changes.update { it + 1 }
    }

    /** Replaces an element with [transform] of it; ignored if it has been evicted meanwhile. */
    fun update(id: K, transform: (E) -> E) {
        val changed = synchronized(lock) {
            val element = elements[id] ?: return@synchronized false
            val updated = transform(element)
            elements[id] = updated
            markChanged(id, cost(updated))
            true
        }
        if (changed) changes.update { it + 1 }
    }

    fun element(id: K): E? = synchronized(lock) { elements[id] }

    /** Everything kept, oldest first. */
    fun history(): List<E> = synchronized(lock) { elements.values.toList() }

    /** The elements changed since the last call, in the order they first changed. */
    fun takePending(): List<E> = synchronized(lock) {
        val batch = pending.mapNotNull { elements[it] }
        pending.clear()
        batch
    }

    fun removeAll() {
        synchronized(lock) {
            elements.clear()
            costs.clear()
            pending.clear()
            currentCost = 0
        }
    }

    /**
     * Waits for changes, lets a burst settle for [coalescing], then hands [body] one batch.
     * Returns only when cancelled.
     */
    suspend fun forEachBatch(coalescing: Duration = 150.milliseconds, body: suspend (List<E>) -> Unit) {
        version.collect {
            delay(coalescing)
            val batch = takePending()
            if (batch.isNotEmpty()) body(batch)
        }
    }

    private fun markChanged(id: K, newCost: Long) {
        currentCost += newCost - (costs.put(id, newCost) ?: 0)
        pending += id
        evictIfNeeded()
    }

    private fun evictIfNeeded() {
        val iterator = elements.keys.iterator()
        while (elements.size > 1 && (elements.size > capacity || currentCost > maximumCost)) {
            val evicted = iterator.next()
            iterator.remove()
            currentCost -= costs.remove(evicted) ?: 0
            pending -= evicted
        }
    }
}

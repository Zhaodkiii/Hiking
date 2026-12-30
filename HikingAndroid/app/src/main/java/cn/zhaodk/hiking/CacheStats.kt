package cn.zhaodk.hiking

import java.util.concurrent.atomic.AtomicLong

internal object CacheStats {
    private val hits = AtomicLong()
    private val misses = AtomicLong()

    fun record(hit: Boolean) {
        if (hit) hits.incrementAndGet() else misses.incrementAndGet()
    }

    fun counts() = hits.get() to misses.get()
}

package cn.zhaodk.hiking.core

/**
 * A request to prepare the recorder, not permission to start GPS or share a position.
 * Keep the original segmented reference in memory, never in a saved-state Bundle.
 */
data class MapRecordingEntry(
    val owner: String,
    val roomId: String = "",
    val roomName: String = "",
    val planId: String? = null,
    val comments: Boolean = true,
    val destinationId: String? = null,
    val reference: List<Pair<Double, Double>> = emptyList(),
) {
    internal fun forAccount(current: String?, hasActivity: Boolean): MapRecordingEntry? =
        when {
            current.orEmpty() != owner -> null
            hasActivity -> MapRecordingEntry(owner)
            else -> this
        }
}

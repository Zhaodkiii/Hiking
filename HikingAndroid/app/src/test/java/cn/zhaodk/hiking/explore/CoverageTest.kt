package cn.zhaodk.hiking.explore

import org.junit.Assert.assertEquals
import org.junit.Test

class CoverageTest {
    @Test
    fun tracesTilesWithoutBridgingBreaks() {
        val visited = mutableListOf<Int>()
        val lines =
            listOf(
                listOf(1.0 to -170.0, 1.0 to -88.0, 1.0 to -150.0),
                listOf(1.0 to 170.0, 1.0 to 176.0),
            )
        assertEquals(
            TileCoverage.Full,
            tileCoverage(lines, 3..3) { _, x, _ ->
                visited += x
                true
            },
        )
        assertEquals(listOf(0, 1, 2, 7), visited)
        assertEquals(TileCoverage.Partial, tileCoverage(lines, 3..3) { _, x, _ -> x != 1 })
        assertEquals(TileCoverage.Missing, tileCoverage(lines, 3..3) { _, _, _ -> false })
    }

    @Test
    fun crossesDateLineOverShortArc() {
        val columns = mutableListOf<Int>()
        val line = listOf(listOf(1.0 to 179.8, 1.0 to -179.8))
        assertEquals(
            TileCoverage.Full,
            tileCoverage(line, 8..8) { _, x, _ ->
                columns += x
                true
            },
        )
        assertEquals(listOf(255, 0), columns)
    }

    @Test
    fun limitsInspectionAndRejectsPolarPoints() {
        val line = listOf(listOf(0.0 to 0.0, 0.0 to 100.0))
        var calls = 0
        assertEquals(
            TileCoverage.Unknown,
            tileCoverage(line, 22..22) { _, _, _ ->
                calls++
                true
            },
        )
        assertEquals(2048, calls)
        assertEquals(
            TileCoverage.Unknown,
            tileCoverage(listOf(listOf(86.0 to 0.0, 80.0 to 32.0)), 3..3) { _, _, _ -> true },
        )
        assertEquals(TileCoverage.Unknown, tileCoverage(emptyList(), 3..3) { _, _, _ -> false })
    }

    @Test
    fun previewUsesHalfHours() {
        assertEquals("1.5 小时", previewTime(5400, true))
        assertEquals("1 小时 31 分钟", previewTime(5460, true))
    }
}

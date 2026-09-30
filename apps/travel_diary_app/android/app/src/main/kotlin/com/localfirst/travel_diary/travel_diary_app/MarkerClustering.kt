package com.localfirst.travel_diary.travel_diary_app

import kotlin.math.floor

internal data class ScreenMarker<T>(val x: Double, val y: Double, val priority: Int, val value: T)
internal data class MarkerGroup<T>(val anchor: ScreenMarker<T>, val members: MutableList<T>)

/** Group in screen pixels around fixed anchors; no transitive chains or data edits. */
internal fun <T> clusterMarkers(points: List<ScreenMarker<T>>, radius: Double): List<MarkerGroup<T>> {
    require(radius > 0 && radius.isFinite())
    val groups = mutableListOf<MarkerGroup<T>>()
    val cells = mutableMapOf<Pair<Int, Int>, MutableList<MarkerGroup<T>>>()
    for (point in points.sortedBy { it.priority }) {
        if (!point.x.isFinite() || !point.y.isFinite()) continue
        val x = floor(point.x / radius).toInt()
        val y = floor(point.y / radius).toInt()
        var nearest: MarkerGroup<T>? = null
        var distance = radius * radius
        for (dx in -1..1) for (dy in -1..1) {
            for (group in cells[x + dx to y + dy].orEmpty()) {
                val d = (point.x - group.anchor.x).let { it * it } +
                    (point.y - group.anchor.y).let { it * it }
                if (d <= distance) { nearest = group; distance = d }
            }
        }
        if (nearest != null) nearest.members.add(point.value)
        else {
            val group = MarkerGroup(point, mutableListOf(point.value))
            groups.add(group)
            cells.getOrPut(x to y) { mutableListOf() }.add(group)
        }
    }
    return groups
}

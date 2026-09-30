package com.localfirst.travel_diary.travel_diary_app

/** Pure Kotlin regression runner; compile with MarkerClustering.kt, then run. */
fun main() {
    fun point(x: Double, id: String, priority: Int = 2) = ScreenMarker(x, 0.0, priority, id)
    val input = listOf(point(10.0, "stay"), point(0.0, "live", 0), point(100.0, "far"))
    val grouped = clusterMarkers(input, 40.0)
    check(grouped.size == 2 && grouped[0].anchor.value == "live" && grouped[0].members.size == 2)
    check(clusterMarkers(input.map { it.copy(x = it.x * 5) }, 40.0).size == 3)
    check(input.size == 3 && input[0].value == "stay")
    check(clusterMarkers(listOf(point(0.0, "a"), point(30.0, "b"), point(60.0, "c")), 40.0).map { it.members.size } == listOf(2, 1))
    check(clusterMarkers(listOf(point(-1.0, "a"), point(1.0, "b"), point(1.0, "c")), 40.0).single().members.size == 3)
    check(clusterMarkers(emptyList<ScreenMarker<String>>(), 40.0).isEmpty())
    println("Marker clustering: all regression checks passed")
}

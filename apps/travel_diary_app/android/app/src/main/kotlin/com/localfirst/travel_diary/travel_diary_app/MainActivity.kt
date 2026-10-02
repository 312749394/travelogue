package com.localfirst.travel_diary.travel_diary_app

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Color
import android.os.Build
import android.util.Log
import com.amap.api.maps.model.BitmapDescriptor
import android.net.Uri
import android.os.Bundle
import android.view.View
import androidx.core.app.ActivityCompat
import com.amap.api.maps.AMap
import com.amap.api.maps.CameraUpdateFactory
import com.amap.api.maps.CoordinateConverter
import com.amap.api.maps.MapsInitializer
import com.amap.api.maps.TextureMapView
import com.amap.api.maps.model.BitmapDescriptorFactory
import com.amap.api.maps.model.CameraPosition
import com.amap.api.maps.model.LatLng
import com.amap.api.maps.model.LatLngBounds
import com.amap.api.maps.model.Marker
import com.amap.api.maps.model.MarkerOptions
import com.amap.api.maps.model.Polyline
import com.amap.api.maps.model.PolylineOptions
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

private const val TAG = "TravelDiaryMap"

class MainActivity : FlutterActivity() {
    private val activeMaps = mutableSetOf<TravelMapView>()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        flutterEngine.platformViewsController.registry.registerViewFactory(
            "travel_diary/amap_route_map", TravelMapFactory(messenger),
        )
        MethodChannel(messenger, "travel_diary/amap").setMethodCallHandler { call, result ->
            when (call.method) {
                "status" -> result.success(mapOf(
                    "configured" to isMapKeyConfigured(),
                    "consent" to hasMapConsent(),
                    "asked" to hasMapDecision(),
                ))
                "grantConsent" -> {
                    applyMapConsent()
                    getSharedPreferences("amap_map", Context.MODE_PRIVATE)
                        .edit().putBoolean("consent", true).putBoolean("asked", true).apply()
                    result.success(null)
                }
                "declineConsent" -> {
                    getSharedPreferences("amap_map", Context.MODE_PRIVATE)
                        .edit().putBoolean("consent", false).putBoolean("asked", true).apply()
                    result.success(null)
                }
                "revokeConsent" -> {
                    getSharedPreferences("amap_map", Context.MODE_PRIVATE)
                        .edit().putBoolean("consent", false).putBoolean("asked", true).apply()
                    MapsInitializer.updatePrivacyAgree(applicationContext, false)
                    result.success(null)
                }
                "openPrivacyPolicy" -> {
                    startActivity(Intent(Intent.ACTION_VIEW, Uri.parse("https://lbs.amap.com/pages/privacy/")))
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(messenger, "travel_diary/permissions").setMethodCallHandler { call, result ->
            when (call.method) {
                "requestNotificationPermission" -> {
                    // Android 13+:前台服务通知需要运行时通知权限;结果不
                    // 阻塞记录启动,失败只影响通知可见性。
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
                        ActivityCompat.checkSelfPermission(
                            this, Manifest.permission.POST_NOTIFICATIONS,
                        ) != PackageManager.PERMISSION_GRANTED
                    ) {
                        ActivityCompat.requestPermissions(
                            this, arrayOf(Manifest.permission.POST_NOTIFICATIONS), 3001,
                        )
                        result.success("requested")
                    } else {
                        result.success("granted")
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun isMapKeyConfigured(): Boolean {
        val appInfo = packageManager.getApplicationInfo(packageName, 128)
        return !appInfo.metaData?.getString("com.amap.api.v2.apikey").isNullOrBlank()
    }

    private fun hasMapConsent(): Boolean =
        getSharedPreferences("amap_map", Context.MODE_PRIVATE).getBoolean("consent", false)

    private fun hasMapDecision(): Boolean {
        val preferences = getSharedPreferences("amap_map", Context.MODE_PRIVATE)
        return preferences.getBoolean("asked", false) || preferences.getBoolean("consent", false)
    }

    private fun applyMapConsent() {
        MapsInitializer.updatePrivacyShow(applicationContext, true, true)
        MapsInitializer.updatePrivacyAgree(applicationContext, true)
    }

    private inner class TravelMapFactory(private val messenger: BinaryMessenger) :
        PlatformViewFactory(StandardMessageCodec.INSTANCE) {
        override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
            check(hasMapConsent()) { "AMap consent is required before map creation" }
            applyMapConsent()
            val view = TravelMapView(context, viewId, messenger, args)
            activeMaps.add(view)
            return view
        }
    }

    private data class SceneMarker(val point: LatLng, val kind: String, val label: String)

    private inner class TravelMapView(
        context: Context,
        viewId: Int,
        messenger: BinaryMessenger,
        args: Any?,
    ) : PlatformView {
        private val mapView = TextureMapView(context)
        private val channel = MethodChannel(messenger, "travel_diary/amap_route_map_$viewId")
        // 坐标转换器复用:同一视图内每个点共用一个实例,转换前重新设置坐标。
        private val coordinateConverter = CoordinateConverter(this@MainActivity)
        private val map: AMap
        private var disposed = false
        private var loaded = false
        private var latestScene: Map<*, *>? = args as? Map<*, *>
        private var bounds: LatLngBounds? = null
        private var firstPoint: LatLng? = null
        private var pointCount = 0
        private val routeOverlays = mutableListOf<Polyline>()
        private val markerOverlays = mutableListOf<Marker>()

        private var sceneMarkers = emptyList<SceneMarker>()
        private var hasFittedScene = false
        private var dark = false
        private val density = context.resources.displayMetrics.density
        private val icons = mutableMapOf<String, BitmapDescriptor>()

        init {
            mapView.onCreate(null)
            mapView.onResume()
            map = mapView.map
            map.uiSettings.isZoomControlsEnabled = false
            map.setOnCameraChangeListener(object : AMap.OnCameraChangeListener {
                override fun onCameraChange(position: CameraPosition?) {}
                override fun onCameraChangeFinish(position: CameraPosition?) { renderMarkers() }
            })
            map.setOnMarkerClickListener { marker ->
                @Suppress("UNCHECKED_CAST")
                val members = marker.getObject() as? List<SceneMarker>
                if (members != null && members.size > 1 && map.cameraPosition.zoom < 20f) {
                    map.animateCamera(CameraUpdateFactory.newLatLngZoom(marker.position,
                        (map.cameraPosition.zoom + 2f).coerceAtMost(20f)))
                } else marker.showInfoWindow()
                true
            }
            map.setOnMapLoadedListener {
                if (disposed) return@setOnMapLoadedListener
                loaded = true
                // The SDK can clear overlays while initializing. Draw the latest
                // scene only after it is ready, including updates received early.
                renderScene(latestScene)
                channel.invokeMethod("loaded", null)
            }
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "status" -> result.success(loaded)
                    "setScene" -> {
                        latestScene = call.arguments as? Map<*, *> ?: latestScene
                        if (loaded && !disposed) renderScene(latestScene)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }

        override fun getView(): View = mapView

        override fun dispose() {
            if (disposed) return
            disposed = true
            latestScene = null
            routeOverlays.clear()
            markerOverlays.clear()
            sceneMarkers = emptyList()
            activeMaps.remove(this)
            channel.setMethodCallHandler(null)
            mapView.onPause()
            mapView.onDestroy()
            icons.values.forEach { it.recycle() }
            icons.clear()
        }

        fun resume() { if (!disposed) mapView.onResume() }
        fun pause() { if (!disposed) mapView.onPause() }
        fun saveState(outState: Bundle) { if (!disposed) mapView.onSaveInstanceState(outState) }

        private fun renderScene(raw: Any?) {
            if (disposed || !loaded) return
            val scene = raw as? Map<*, *> ?: return
            dark = scene["dark"] == true
            val mapType = if (dark) AMap.MAP_TYPE_NIGHT else AMap.MAP_TYPE_NORMAL
            if (map.mapType != mapType) map.mapType = mapType
            // AMap.clear() queues a global clear on the render thread. That
            // task can run after the new overlays have been added and erase
            // them. Remove only our previous handles, never the entire map.
            routeOverlays.forEach { it.remove() }
            routeOverlays.clear()
            val boundsBuilder = LatLngBounds.Builder()
            pointCount = 0
            firstPoint = null
            fun include(point: LatLng) {
                boundsBuilder.include(point)
                firstPoint = firstPoint ?: point
                pointCount++
            }
            for (route in scene["routes"] as? List<*> ?: emptyList<Any>()) {
                val item = route as? Map<*, *> ?: continue
                val points = (item["points"] as? List<*>)?.mapNotNull(::convertPoint) ?: emptyList()
                points.forEach(::include)
                if (points.size < 2) continue
                val estimated = item["estimated"] == true
                map.addPolyline(
                    PolylineOptions().addAll(points).width(3.5f * density)
                        .color(if (estimated) Color.rgb(203, 155, 73) else if (dark) Color.rgb(125, 187, 162) else Color.rgb(45, 102, 87))
                        .setDottedLine(estimated),
                )?.let { routeOverlays.add(it) }
            }
            sceneMarkers = (scene["markers"] as? List<*> ?: emptyList<Any>()).mapNotNull { rawMarker ->
                val item = rawMarker as? Map<*, *> ?: return@mapNotNull null
                val point = convertPoint(item["point"]) ?: return@mapNotNull null
                include(point)
                SceneMarker(point, item["kind"] as? String ?: "step", item["label"] as? String ?: "足迹")
            }
            bounds = if (pointCount > 1) boundsBuilder.build() else null
            renderMarkers()
            // Scene updates and zoom-dependent clustering must not reset a user's viewport.
            if (!hasFittedScene && pointCount > 0) {
                hasFittedScene = true
                fitCamera()
            }
        }

        private fun renderMarkers() {
            if (disposed || !loaded) return
            markerOverlays.forEach { it.remove() }
            markerOverlays.clear()
            val projected = sceneMarkers.map { marker ->
                val point = map.projection.toScreenLocation(marker.point)
                val priority = when (marker.kind) { "livePoint" -> 0; "step" -> 1; "stay" -> 2; else -> 3 }
                ScreenMarker(point.x.toDouble(), point.y.toDouble(), priority, marker)
            }
            for (group in clusterMarkers(projected, 40.0 * density)) {
                val item = group.anchor.value
                val count = group.members.size
                val title = if (count > 1) "附近 $count 个标记" else item.label
                map.addMarker(MarkerOptions().position(item.point).anchor(.5f, .5f)
                    .title(title).snippet(if (count > 1) group.members.take(4).joinToString(" · ") { it.label } else null)
                    .icon(markerIcon(item.kind, count)).zIndex(if (item.kind == "livePoint") 10f else 5f))?.let {
                    it.setObject(group.members.toList())
                    markerOverlays.add(it)
                }
            }
        }

        private fun markerIcon(kind: String, count: Int): BitmapDescriptor {
            val badge = if (count > 99) "99+" else count.toString()
            val key = "$kind:$badge:$dark"
            return icons.getOrPut(key) {
                val bitmap = Bitmap.createBitmap((52 * density).toInt(), (52 * density).toInt(), Bitmap.Config.ARGB_8888)
                val canvas = Canvas(bitmap)
                canvas.scale(density, density)
                val paint = Paint(Paint.ANTI_ALIAS_FLAG)
                val color = when (kind) {
                    "livePoint" -> Color.rgb(66, 147, 232)
                    "step" -> if (dark) Color.rgb(230, 160, 128) else Color.rgb(180, 85, 45)
                    "suggestion", "issue" -> Color.rgb(196, 145, 51)
                    else -> if (dark) Color.rgb(125, 187, 162) else Color.rgb(45, 102, 87)
                }
                if (kind == "livePoint") {
                    paint.color = Color.argb(45, 66, 147, 232)
                    canvas.drawCircle(26f, 26f, 22f, paint)
                }
                paint.color = if (dark) Color.rgb(36, 40, 42) else Color.WHITE
                canvas.drawCircle(26f, 26f, if (kind == "step") 13f else 10f, paint)
                paint.color = color
                canvas.drawCircle(26f, 26f, if (kind == "step") 10f else 7f, paint)
                if (kind == "stay" || kind == "suggestion") {
                    paint.color = if (dark) Color.rgb(36, 40, 42) else Color.WHITE
                    canvas.drawCircle(26f, 26f, 3f, paint)
                }
                if (kind == "step") {
                    paint.color = if (dark) Color.rgb(40, 29, 24) else Color.WHITE
                    paint.strokeWidth = 2f
                    canvas.drawLine(22f, 26f, 25f, 29f, paint)
                    canvas.drawLine(25f, 29f, 30f, 23f, paint)
                }
                if (count > 1) {
                    paint.color = if (dark) Color.rgb(236, 232, 225) else Color.rgb(46, 42, 38)
                    canvas.drawCircle(39f, 12f, 11f, paint)
                    paint.color = if (dark) Color.rgb(25, 28, 29) else Color.WHITE
                    paint.textSize = if (count > 99) 9f else 11f
                    paint.textAlign = Paint.Align.CENTER
                    paint.isFakeBoldText = true
                    canvas.drawText(badge, 39f, 12f - (paint.ascent() + paint.descent()) / 2, paint)
                }
                BitmapDescriptorFactory.fromBitmap(bitmap)
            }
        }

        private fun convertPoint(raw: Any?): LatLng? {
            val pair = raw as? List<*> ?: return null
            if (pair.size < 2) return null
            val lat = (pair[0] as? Number)?.toDouble() ?: return null
            val lng = (pair[1] as? Number)?.toDouble() ?: return null
            if (!lat.isFinite() || !lng.isFinite() || lat !in -90.0..90.0 || lng !in -180.0..180.0) return null
            val source = LatLng(lat, lng)
            // 转换失败(异常或 null)回退原始 GPS 点时记日志:中国境内回退
            // 会与底图偏移数百米,静默降级难以排查。
            return try {
                coordinateConverter.from(CoordinateConverter.CoordType.GPS)
                    .coord(source).convert()
            } catch (e: Exception) {
                Log.w(TAG, "coordinate convert failed; using raw GPS point", e)
                source
            } ?: source.also {
                Log.w(TAG, "coordinate convert returned null; using raw GPS point")
            }
        }

        private fun fitCamera() {
            mapView.post {
                if (disposed) return@post
                when {
                    bounds != null && kotlin.math.abs(bounds!!.northeast.latitude - bounds!!.southwest.latitude) < .0005 &&
                        kotlin.math.abs(bounds!!.northeast.longitude - bounds!!.southwest.longitude) < .0005 ->
                        map.moveCamera(CameraUpdateFactory.newLatLngZoom(firstPoint, 17f))
                    pointCount > 1 && bounds != null ->
                        map.moveCamera(CameraUpdateFactory.newLatLngBounds(bounds, (40 * density).toInt()))
                    pointCount == 1 && firstPoint != null ->
                        map.moveCamera(CameraUpdateFactory.newLatLngZoom(firstPoint, 16f))
                    else -> map.moveCamera(CameraUpdateFactory.newCameraPosition(
                        CameraPosition(LatLng(35.0, 104.0), 4f, 0f, 0f),
                    ))
                }
                renderMarkers()
            }
        }
    }

    override fun onResume() {
        super.onResume()
        activeMaps.toList().forEach { it.resume() }
    }

    override fun onPause() {
        activeMaps.toList().forEach { it.pause() }
        super.onPause()
    }

    override fun onSaveInstanceState(outState: Bundle) {
        activeMaps.toList().forEach { it.saveState(outState) }
        super.onSaveInstanceState(outState)
    }

    override fun onDestroy() {
        activeMaps.toList().forEach { it.dispose() }
        super.onDestroy()
    }
}

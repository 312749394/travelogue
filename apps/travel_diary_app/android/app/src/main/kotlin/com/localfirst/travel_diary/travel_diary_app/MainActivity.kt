package com.localfirst.travel_diary.travel_diary_app

import android.content.Context
import android.content.Intent
import android.graphics.Color
import android.net.Uri
import android.os.Bundle
import android.view.View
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

    private inner class TravelMapView(
        context: Context,
        viewId: Int,
        messenger: BinaryMessenger,
        args: Any?,
    ) : PlatformView {
        private val mapView = TextureMapView(context)
        private val channel = MethodChannel(messenger, "travel_diary/amap_route_map_$viewId")
        private val map: AMap
        private var disposed = false
        private var loaded = false
        private var latestScene: Map<*, *>? = args as? Map<*, *>
        private var bounds: LatLngBounds? = null
        private var firstPoint: LatLng? = null
        private var pointCount = 0
        private val routeOverlays = mutableListOf<Polyline>()
        private val markerOverlays = mutableListOf<Marker>()

        init {
            mapView.onCreate(null)
            mapView.onResume()
            map = mapView.map
            map.uiSettings.isZoomControlsEnabled = false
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
            activeMaps.remove(this)
            channel.setMethodCallHandler(null)
            mapView.onPause()
            mapView.onDestroy()
        }

        fun resume() { if (!disposed) mapView.onResume() }
        fun pause() { if (!disposed) mapView.onPause() }
        fun saveState(outState: Bundle) { if (!disposed) mapView.onSaveInstanceState(outState) }

        private fun renderScene(raw: Any?) {
            if (disposed || !loaded) return
            val scene = raw as? Map<*, *> ?: return
            // AMap.clear() queues a global clear on the render thread. That
            // task can run after the new overlays have been added and erase
            // them. Remove only our previous handles, never the entire map.
            routeOverlays.forEach { it.remove() }
            markerOverlays.forEach { it.remove() }
            routeOverlays.clear()
            markerOverlays.clear()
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
                    PolylineOptions().addAll(points).width(9f)
                        .color(if (estimated) Color.rgb(190, 138, 40) else Color.rgb(31, 104, 80))
                        .setDottedLine(estimated),
                )?.let { routeOverlays.add(it) }
            }
            for (marker in scene["markers"] as? List<*> ?: emptyList<Any>()) {
                val item = marker as? Map<*, *> ?: continue
                val point = convertPoint(item["point"]) ?: continue
                include(point)
                map.addMarker(
                    MarkerOptions().position(point).title(item["label"] as? String ?: "足迹")
                        .icon(BitmapDescriptorFactory.defaultMarker(
                            if (item["suggestion"] == true) BitmapDescriptorFactory.HUE_ORANGE
                            else BitmapDescriptorFactory.HUE_GREEN,
                        )),
                )?.let { markerOverlays.add(it) }
            }
            bounds = if (pointCount > 1) boundsBuilder.build() else null
            if (loaded) fitCamera()
        }

        private fun convertPoint(raw: Any?): LatLng? {
            val pair = raw as? List<*> ?: return null
            if (pair.size < 2) return null
            val lat = (pair[0] as? Number)?.toDouble() ?: return null
            val lng = (pair[1] as? Number)?.toDouble() ?: return null
            if (!lat.isFinite() || !lng.isFinite() || lat !in -90.0..90.0 || lng !in -180.0..180.0) return null
            val source = LatLng(lat, lng)
            return CoordinateConverter(this@MainActivity).from(CoordinateConverter.CoordType.GPS)
                .coord(source).convert() ?: source
        }

        private fun fitCamera() {
            mapView.post {
                if (disposed) return@post
                when {
                    pointCount > 1 && bounds != null ->
                        map.moveCamera(CameraUpdateFactory.newLatLngBounds(bounds, 64))
                    pointCount == 1 && firstPoint != null ->
                        map.moveCamera(CameraUpdateFactory.newLatLngZoom(firstPoint, 14f))
                    else -> map.moveCamera(CameraUpdateFactory.newCameraPosition(
                        CameraPosition(LatLng(35.0, 104.0), 4f, 0f, 0f),
                    ))
                }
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

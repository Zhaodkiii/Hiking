package cn.zhaodk.hiking.explore

import android.content.Context
import android.view.MotionEvent
import org.osmdroid.views.overlay.Polygon
import org.osmdroid.views.overlay.Polyline
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Point
import android.util.LruCache
import com.amap.api.maps.AMap
import com.amap.api.maps.CameraUpdateFactory
import com.amap.api.maps.CoordinateConverter
import com.amap.api.maps.MapsInitializer
import com.amap.api.maps.TextureMapView
import com.amap.api.maps.model.CameraPosition
import com.amap.api.maps.model.LatLng
import org.osmdroid.util.GeoPoint
import org.osmdroid.util.TileSystem
import org.osmdroid.views.MapView
import kotlin.math.log2

/** Keep existing camera commands and observers. Only the active renderer handles gestures. */
internal class TrailOverlayMap(context: Context, val amap: AmapLayer?) : MapView(context) {
    private var observer: OnTouchListener? = null

    override fun setOnTouchListener(listener: OnTouchListener?) {
        if (amap == null) super.setOnTouchListener(listener) else observer = listener
    }

    override fun dispatchTouchEvent(event: MotionEvent): Boolean {
        val layer = amap ?: return super.dispatchTouchEvent(event)
        observer?.onTouch(this, event)
        overlays.forEach { it.onTouchEvent(event, this) }
        return layer.view.dispatchTouchEvent(event)
    }

    override fun dispatchDraw(canvas: Canvas) {
        super.dispatchDraw(canvas)
        amap?.applyCommand(this)
    }
}

internal fun MapView.publishCamera() {
    (this as? TrailOverlayMap)?.amap?.requestCamera()
}

internal fun MapView.displayPoint(lat: Double, lon: Double): GeoPoint {
    val layer = (this as? TrailOverlayMap)?.amap ?: return GeoPoint(lat, lon)
    val point = layer.project(lat to lon)
    return GeoPoint(point.first, point.second)
}

internal fun MapView.worldPoint(lat: Double, lon: Double): LatLon {
    val point = lat to lon
    val layer = (this as? TrailOverlayMap)?.amap ?: return point
    return invertDisplayPoint(point, layer::project)
}

internal class AmapLayer private constructor(
    val view: TextureMapView,
    private val sdk: AMap,
    private val fail: () -> Unit,
) {
    companion object {
        fun create(context: Context, fail: () -> Unit): AmapLayer? {
            if (!MapProvider.enabled(context)) return null
            val app = context.applicationContext
            var texture: TextureMapView? = null
            return runCatching {
                MapsInitializer.updatePrivacyShow(app, true, true)
                MapsInitializer.updatePrivacyAgree(app, true)
                MapsInitializer.setProtocol(MapsInitializer.HTTPS)
                MapsInitializer.setNetWorkEnable(true)
                val view = TextureMapView(context)
                texture = view
                view.onCreate(null)
                AmapLayer(view, checkNotNull(view.map), fail)
            }.getOrElse {
                runCatching { texture?.onDestroy() }
                null
            }
        }

        fun revoke(context: Context) {
            runCatching {
                MapsInitializer.setNetWorkEnable(false)
                MapsInitializer.updatePrivacyAgree(context.applicationContext, false)
            }
        }
    }

    private val converter = CoordinateConverter(view.context.applicationContext)
        .from(CoordinateConverter.CoordType.GPS)
    private val cache = LruCache<LatLon, LatLon>(8192)
    // Only app-originated camera commands may change the engine viewport.
    // A native camera callback updates the legacy observer, never this flag.
    private var pendingCamera = true
    fun requestCamera() {
        pendingCamera = true
        host?.invalidate()
    }
    private var symbols: PinOverlay? = null
    private var paths = emptyList<Polyline>()
    private var regions = emptyList<Polygon>()
    private val native = NativeSymbols(sdk, view.resources.displayMetrics.density) { point ->
        val display = project(point)
        LatLng(display.first, display.second)
    }
    private var adjusting = false
    private var heading: Float? = null
    private var guidance: NativeGuidance? = null
    private var deviation: Pair<GeoPoint?, GeoPoint?>? = null

    fun updateHeading(angle: Float?) {
        if (closed || failed || !ready) return
        val changed = (heading == null) != (angle == null)
        heading = angle
        if (changed) refresh()
        else if (angle != null) native.turn(angle)
    }

    fun animate(center: GeoPoint, zoom: Double): Boolean {
        if (!ready || !calibrated || closed || failed) return false
        return runCatching {
            val camera = CameraPosition(LatLng(center.latitude, center.longitude),
                (zoom + zoomOffset).toFloat(), 0f, sdk.cameraPosition.bearing)
            sdk.animateCamera(CameraUpdateFactory.newCameraPosition(camera), 340L, null)
            true
        }.getOrElse { unavailable(); false }
    }

    fun contents(areas: List<Polygon>, strokes: List<Polyline>, pins: PinOverlay) {
        paths = strokes
        regions = areas
        symbols = pins
        refresh()
    }

    fun refresh() {
        val map = host ?: return
        if (!ready || closed || failed) return
        runCatching {
            native.geometry(regions, paths)
            symbols?.markers(native, map)
            guidance = map.overlays.filterIsInstance<NativeGuidance>().firstOrNull()
            val current = guidance
            current?.renderGuidance(native, map)
            deviation = current?.deviationSegment
            native.deviation(deviation)
            native.finish()
        }.onFailure { unavailable() }
    }
    private var calibrated = false
    private var closed = false
    private var failed = false
    private var ready = false
    private var zoomOffset = log2(view.resources.displayMetrics.density.toDouble() / 2)
    private var lastInset = -1
    private var host: TrailOverlayMap? = null
    private val timeout = Runnable { if (!ready) unavailable() }

    init {
        sdk.uiSettings.apply {
            setAllGesturesEnabled(true)
            isTiltGesturesEnabled = false
            isRotateGesturesEnabled = true
            isZoomControlsEnabled = false
            isMyLocationButtonEnabled = false
            isCompassEnabled = false
            isScaleControlsEnabled = false
        }
        sdk.showBuildings(false)
        sdk.setOnMarkerClickListener { marker ->
            (marker.getObject() as? String)?.let { symbols?.click(it) }
            true
        }
        sdk.setOnMapClickListener { point ->
            host?.worldPoint(point.latitude, point.longitude)?.let { symbols?.point(it) }
        }
        sdk.setOnCameraChangeListener(object : AMap.OnCameraChangeListener {
            override fun onCameraChange(camera: CameraPosition) = Unit
            override fun onCameraChangeFinish(camera: CameraPosition) {
                observe(camera)
                refresh()
            }
        })
        sdk.setOnMapLoadedListener {
            if (!closed && !failed) {
                ready = true
                pendingCamera = true
                host?.invalidate()
                refresh()
            }
        }
    }

    fun project(wgs: LatLon): LatLon {
        if (closed || failed || !wgs.valid()) return wgs
        cache.get(wgs)?.let { return it }
        return runCatching {
            if (!CoordinateConverter.isAMapDataAvailable(wgs.first, wgs.second)) wgs
            else converter.coord(LatLng(wgs.first, wgs.second)).convert().let { it.latitude to it.longitude }
        }.getOrElse { unavailable(); wgs }.also { cache.put(wgs, it) }
    }

    private fun unavailable() {
        if (closed || failed) return
        failed = true
        view.post { if (!closed) fail() }
    }

    fun style(satellite: Boolean, hybrid: Boolean) {
        if (closed || failed) return
        runCatching {
            val type = if (satellite || hybrid) AMap.MAP_TYPE_SATELLITE else AMap.MAP_TYPE_NORMAL
            if (sdk.mapType != type) sdk.mapType = type
            sdk.showMapText(!satellite || hybrid)
        }.onFailure { unavailable() }
    }

    fun inset(pixels: Int) {
        if (closed || failed) return
        runCatching {
            val room = view.height - (56 * view.resources.displayMetrics.density).toInt()
            val bottom = pixels.coerceIn(0, room.coerceAtLeast(0))
            if (bottom != lastInset) {
                sdk.uiSettings.setLogoBottomMargin(bottom)
                lastInset = bottom
            }
        }
    }

    /** Only used after settling, never during a pan. No screenshot is stored. */
    fun preview(receive: (Bitmap) -> Unit) {
        if (closed || failed || !ready) return
        runCatching {
            sdk.getMapScreenShot(object : AMap.OnMapScreenShotListener {
                private var delivered = false
                override fun onMapScreenShot(image: Bitmap?, status: Int) = onMapScreenShot(image)
                override fun onMapScreenShot(image: Bitmap?) {
                    if (image == null || image.isRecycled || delivered || closed || failed) return
                    delivered = true
                    receive(image)
                }
            })
        }
    }

    private fun calibrate(map: TrailOverlayMap) {
        val camera = sdk.cameraPosition ?: return
        val x = map.width / 4
        val y = map.height / 2
        val projection = sdk.projection ?: return
        val a = projection.fromScreenLocation(Point(x, y)) ?: return
        val b = projection.fromScreenLocation(Point(3 * x, y)) ?: return
        zoomOffset = mapZoomOffset(a.latitude to a.longitude, b.latitude to b.longitude, 2 * x,
            camera.zoom, TileSystem.getTileSize()) ?: return
        calibrated = true
        val min = sdk.minZoomLevel - zoomOffset
        val max = sdk.maxZoomLevel - zoomOffset
        if (min < max) {
            map.setMinZoomLevel(min)
            map.setMaxZoomLevel(max)
            val current = map.zoomLevelDouble
            if (current !in min..max) map.controller.setZoom(current.coerceIn(min, max))
        }
    }

    private fun position(map: TrailOverlayMap): CameraPosition {
        val center = map.mapCenter
        return CameraPosition(LatLng(center.latitude, center.longitude),
            (map.zoomLevelDouble + zoomOffset).toFloat(), 0f, -map.mapOrientation)
    }

    // Copy the settled native viewport back for search, restoring the map provider and
    // existing follow-mode controls. Never push this observation back into the renderer.
    private fun observe(camera: CameraPosition) {
        val map = host ?: return
        if (!calibrated || closed || failed || map.isAnimating) return
        adjusting = true
        try {
            map.mapOrientation = -camera.bearing
            map.controller.setZoom((camera.zoom - zoomOffset).coerceIn(map.minZoomLevel, map.maxZoomLevel))
            map.controller.setCenter(GeoPoint(camera.target.latitude, camera.target.longitude))
        } finally {
            adjusting = false
        }
    }

    fun applyCommand(map: TrailOverlayMap) {
        if (adjusting) return
        if (closed || failed || map.width == 0 || map.height == 0) return
        host = map
        runCatching {
            if (ready && !calibrated) calibrate(map)
            if (deviation != guidance?.deviationSegment) {
                deviation = guidance?.deviationSegment
                native.deviation(deviation)
            }
            if (pendingCamera) {
                pendingCamera = false
                sdk.moveCamera(CameraUpdateFactory.newCameraPosition(position(map)))
            }
        }.onFailure { unavailable() }
    }

    fun resume() {
        if (closed || failed) return
        runCatching {
            view.onResume()
            if (!ready) view.postDelayed(timeout, 15000)
        }.onFailure { unavailable() }
    }

    fun pause() {
        view.removeCallbacks(timeout)
        if (!closed) runCatching { view.onPause() }
    }

    fun dispose() {
        if (closed) return
        closed = true
        view.removeCallbacks(timeout)
        host = null
        cache.evictAll()
        runCatching {
            sdk.setOnMapLoadedListener(null)
            sdk.setOnMapClickListener(null)
            sdk.setOnMarkerClickListener(null)
            sdk.setOnCameraChangeListener(null)
            native.clear()
        }
        runCatching { view.onDestroy() }
    }
}

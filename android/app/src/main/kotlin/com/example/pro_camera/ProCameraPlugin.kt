package com.example.pro_camera

import android.Manifest
import android.content.ContentValues
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.ColorSpace
import android.graphics.ImageFormat
import android.graphics.Rect
import android.graphics.SurfaceTexture
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CaptureRequest
import android.hardware.camera2.TotalCaptureResult
import android.hardware.camera2.params.MeteringRectangle
import android.media.MediaRecorder
import android.media.ImageReader
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.provider.MediaStore
import android.util.Log
import android.util.Range
import android.view.Surface
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.MethodCallHandler
import io.flutter.plugin.common.MethodChannel.Result
import io.flutter.plugin.common.PluginRegistry
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.Executors

class ProCameraPlugin :
    FlutterPlugin,
    MethodCallHandler,
    ActivityAware,
    PluginRegistry.RequestPermissionsResultListener {

    companion object {
        private const val TAG = "ProCamera"
        private const val CHANNEL = "pro_camera"
    }

    private lateinit var appContext: Context
    private lateinit var channel: MethodChannel
    private var activityBinding: ActivityPluginBinding? = null
    private var pendingPermissionResult: Result? = null

    private val handlerThread = HandlerThread("pro_camera_thread").apply { start() }
    private val handler = Handler(handlerThread.looper)

    private var cameraManager: CameraManager? = null
    private var cameraDevice: CameraDevice? = null
    private var captureSession: CameraCaptureSession? = null
    private var previewBuilder: CaptureRequest.Builder? = null
    private var previewSurface: Surface? = null
    private var imageReader: ImageReader? = null
    private var textureEntry: io.flutter.view.TextureRegistry.SurfaceTextureEntry? = null
    private var mediaRecorder: MediaRecorder? = null
    private var recorderSurface: Surface? = null

    private var cameraId: String? = null
    private var characteristics: CameraCharacteristics? = null
    private var facing: Int = CameraCharacteristics.LENS_FACING_BACK
    private var isFront = false
    private var sensorOrientation = 90
    private var activeArray: Rect? = null
    private var jpegSizes: Array<android.util.Size>? = null
    private var previewSizes: Array<android.util.Size>? = null
    private var previewWidth = 1280
    private var previewHeight = 720

    private var zoomMultiplier = 1.0
    private var maxZoom = 10.0
    private var flashModeName = "off" // off | auto | on | torch
    private var exposureCompensation = 0
    private var exposureCompStep = 0.5
    private var exposureCompRange = android.util.Range(0, 0)
    private var manualMode = false
    private var manualIso = -1
    private var manualShutterNanos = -1L
    private var manualWbKelvin = -1
    private var manualFocusDistance = -1f
    private var meteringRect: Rect? = null
    private var fpsMode = "normal"
    private var chosenFpsRange: Range<Int>? = null
    private var isRecording = false
    private var videoFile: File? = null
    private var pendingCaptureResult: Result? = null
    private var pendingStillResult: Result? = null

    private fun appContextSafe(): Context {
        return if (::appContext.isInitialized) appContext else throw IllegalStateException("context not ready")
    }

    // ---------- FlutterPlugin ----------

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        closeCamera()
        handlerThread.quitSafely()
    }

    // ---------- ActivityAware ----------

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activityBinding = binding
        binding.addRequestPermissionsResultListener(this)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activityBinding?.removeRequestPermissionsResultListener(this)
        activityBinding = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activityBinding = binding
        binding.addRequestPermissionsResultListener(this)
    }

    override fun onDetachedFromActivity() {
        activityBinding?.removeRequestPermissionsResultListener(this)
        activityBinding = null
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ): Boolean {
        if (requestCode == 1001) {
            val granted = grantResults.isNotEmpty() &&
                grantResults.all { it == PackageManager.PERMISSION_GRANTED }
            pendingPermissionResult?.success(granted)
            pendingPermissionResult = null
            return true
        }
        return false
    }

    // ---------- MethodChannel ----------

    override fun onMethodCall(call: MethodCall, result: Result) {
        when (call.method) {
            "requestPermissions" -> requestPermissions(result)
            "getCameras" -> result.success(getCamerasInfo())
            "init" -> {
                val lens = call.argument<String>("lens") ?: "back"
                openCamera(lens == "front", result)
            }
            "switchCamera" -> {
                val lens = call.argument<String>("lens") ?: if (isFront) "back" else "front"
                reopenCamera(lens == "front", result)
            }
            "setZoom" -> {
                zoomMultiplier = (call.argument<Double>("value") ?: 1.0).coerceIn(1.0, maxZoom)
                applyZoom()
                result.success(null)
            }
            "getZoom" -> result.success(mapOf("value" to zoomMultiplier, "max" to maxZoom))
            "setFlashMode" -> {
                flashModeName = call.argument<String>("mode") ?: "off"
                applyFlash()
                result.success(null)
            }
            "capturePhoto" -> capturePhoto(result)
            "startVideo" -> startVideo(result)
            "stopVideo" -> stopVideo(result)
            "isRecording" -> result.success(isRecording)
            "setExposureCompensation" -> {
                val v = call.argument<Double>("value") ?: 0.0
                exposureCompensation = (v / exposureCompStep).toInt()
                    .coerceIn(exposureCompRange.lower, exposureCompRange.upper)
                applyExposure()
                result.success(null)
            }
            "setFocusPoint" -> {
                val x = call.argument<Double>("x")
                val y = call.argument<Double>("y")
                if (x != null && y != null) {
                    applyTapFocus(x, y)
                    result.success(null)
                } else {
                    result.error("bad_args", "x/y required", null)
                }
            }
            "clearFocusPoint" -> {
                meteringRect = null
                applyRepeating()
                result.success(null)
            }
            "setManualControl" -> {
                val args = call.arguments as? Map<*, *>
                manualIso = (args?.get("iso") as? Number)?.toInt() ?: -1
                manualShutterNanos = (args?.get("shutterNanos") as? Number)?.toLong() ?: -1L
                manualWbKelvin = (args?.get("wbKelvin") as? Number)?.toInt() ?: -1
                manualFocusDistance = (args?.get("focusDistance") as? Number)?.toFloat() ?: -1f
                manualMode = manualIso > 0 || manualShutterNanos > 0 || manualWbKelvin > 0
                applyManual()
                result.success(null)
            }
            "setManualMode" -> {
                manualMode = call.argument<Boolean>("enabled") ?: false
                applyManual()
                result.success(null)
            }
            "setFpsMode" -> {
                fpsMode = call.argument<String>("mode") ?: "normal"
                chooseFpsRange()
                applyRepeating()
                result.success(null)
            }
            "insertToGallery" -> {
                val path = call.argument<String>("path") ?: ""
                val isVideo = call.argument<Boolean>("isVideo") ?: false
                result.success(insertToGallery(path, isVideo))
            }
            "getTempDir" -> result.success(File(appContext.cacheDir, "captures").apply { mkdirs() }.absolutePath)
            else -> result.notImplemented()
        }
    }

    // ---------- Permissions ----------

    private fun requestPermissions(result: Result) {
        val activity = activityBinding?.activity ?: run {
            result.error("no_activity", "No activity", null)
            return
        }
        val needed = mutableListOf<String>()
        if (ContextCompat.checkSelfPermission(activity, Manifest.permission.CAMERA)
            != PackageManager.PERMISSION_GRANTED) needed.add(Manifest.permission.CAMERA)
        if (ContextCompat.checkSelfPermission(activity, Manifest.permission.RECORD_AUDIO)
            != PackageManager.PERMISSION_GRANTED) needed.add(Manifest.permission.RECORD_AUDIO)
        if (needed.isEmpty()) {
            result.success(true)
        } else {
            pendingPermissionResult = result
            activity.requestPermissions(needed.toTypedArray(), 1001)
        }
    }

    // ---------- Camera enumeration ----------

    private fun getCamerasInfo(): List<Map<String, Any?>> {
        val list = mutableListOf<Map<String, Any?>>()
        try {
            for (id in cameraManager?.cameraIdList ?: emptyArray()) {
                val ch = cameraManager?.getCameraCharacteristics(id) ?: continue
                val facing = ch.get(CameraCharacteristics.LENS_FACING)
                list.add(mapOf(
                    "id" to id,
                    "lens" to (if (facing == CameraCharacteristics.LENS_FACING_FRONT) "front" else "back"),
                    "name" to (ch.get(CameraCharacteristics.INFO_VERSION) ?: "")
                ))
            }
        } catch (e: Exception) {
            Log.e(TAG, "getCamerasInfo failed", e)
        }
        return list
    }

    // ---------- Open / configure camera ----------

    private fun findCameraId(front: Boolean): String? {
        val target = if (front) CameraCharacteristics.LENS_FACING_FRONT
        else CameraCharacteristics.LENS_FACING_BACK
        for (id in cameraManager?.cameraIdList ?: emptyArray()) {
            val ch = cameraManager?.getCameraCharacteristics(id) ?: continue
            if (ch.get(CameraCharacteristics.LENS_FACING) == target) return id
        }
        return cameraManager?.cameraIdList?.firstOrNull()
    }

    private fun reopenCamera(front: Boolean, result: Result) {
        closeCamera()
        openCamera(front, result)
    }

    private fun openCamera(front: Boolean, result: Result) {
        handler.post {
            try {
                val id = findCameraId(front) ?: run {
                    result.error("no_camera", "No camera found", null)
                    return@post
                }
                cameraId = id
                isFront = front
                characteristics = cameraManager?.getCameraCharacteristics(id)
                readCharacteristics()

                // texture for preview
                textureEntry?.release()
                textureEntry = bindingTextureEntry()
                val st = textureEntry!!.surfaceTexture()
                val size = pickPreviewSize()
                previewWidth = size.width
                previewHeight = size.height
                st.setDefaultBufferSize(size.width, size.height)
                previewSurface = Surface(st)

                imageReader?.close()
                val jpegSize = pickJpegSize()
                imageReader = ImageReader.newInstance(
                    jpegSize.width, jpegSize.height, ImageFormat.JPEG, 2
                )

                openDevice(id, result)
            } catch (e: Exception) {
                Log.e(TAG, "openCamera failed", e)
                result.error("open_failed", e.message, null)
            }
        }
    }

    private var pluginBinding: FlutterPlugin.FlutterPluginBinding? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        pluginBinding = binding
        appContext = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, CHANNEL)
        channel.setMethodCallHandler(this)
        cameraManager = appContext.getSystemService(Context.CAMERA_SERVICE) as CameraManager
    }

    private fun bindingTextureEntry(): io.flutter.view.TextureRegistry.SurfaceTextureEntry {
        return pluginBinding!!.textureRegistry.createSurfaceTexture()
    }

    private fun readCharacteristics() {
        val ch = characteristics ?: return
        facing = ch.get(CameraCharacteristics.LENS_FACING) ?: CameraCharacteristics.LENS_FACING_BACK
        isFront = facing == CameraCharacteristics.LENS_FACING_FRONT
        sensorOrientation = ch.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 90
        activeArray = ch.get(CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE)
        val map = ch.get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP)
        previewSizes = map?.getOutputSizes(SurfaceTexture::class.java)
        jpegSizes = map?.getOutputSizes(ImageFormat.JPEG)
        maxZoom = (ch.get(CameraCharacteristics.SCALER_AVAILABLE_MAX_DIGITAL_ZOOM) ?: 1f)
            .toDouble().coerceAtLeast(1.0)

        val aeRanges = ch.get(CameraCharacteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES)
        // store for fps selection
        fpsRanges = aeRanges

        exposureCompStep = ch.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_STEP)?.toDouble() ?: 0.5
        val range = ch.get(CameraCharacteristics.CONTROL_AE_COMPENSATION_RANGE)
        exposureCompRange = range ?: android.util.Range(0, 0)

        chooseFpsRange()
    }

    private var fpsRanges: Array<Range<Int>>? = null

    private fun chooseFpsRange() {
        val ranges = fpsRanges ?: return
        chosenFpsRange = if (fpsMode == "slowmo") {
            ranges.maxByOrNull { it.upper } ?: ranges.firstOrNull()
        } else {
            ranges.firstOrNull { it.lower <= 30 && it.upper >= 30 } ?: ranges.firstOrNull()
        }
    }

    private fun pickPreviewSize(): android.util.Size {
        val sizes = previewSizes ?: return android.util.Size(1280, 720)
        // prefer 1080p-ish
        return sizes.filter { it.width <= 1920 && it.height <= 1080 }
            .maxByOrNull { it.width * it.height }
            ?: sizes.maxByOrNull { it.width * it.height }
            ?: android.util.Size(1280, 720)
    }

    private fun pickJpegSize(): android.util.Size {
        val sizes = jpegSizes ?: return android.util.Size(4000, 3000)
        return sizes.maxByOrNull { it.width * it.height } ?: android.util.Size(4000, 3000)
    }

    private fun openDevice(id: String, result: Result) {
        try {
            cameraManager?.openCamera(id, object : CameraDevice.StateCallback() {
                override fun onOpened(camera: CameraDevice) {
                    cameraDevice = camera
                    createPreviewSession(result)
                }

                override fun onDisconnected(camera: CameraDevice) {
                    camera.close()
                    cameraDevice = null
                }

                override fun onError(camera: CameraDevice, error: Int) {
                    camera.close()
                    cameraDevice = null
                    result.error("camera_error", "error $error", null)
                }
            }, handler)
        } catch (e: Exception) {
            result.error("open_failed", e.message, null)
        }
    }

    private fun createPreviewSession(result: Result? = null) {
        val device = cameraDevice ?: run { result?.error("no_device", null, null); return }
        val surfaces = mutableListOf<Surface>()
        previewSurface?.let { surfaces.add(it) }
        imageReader?.surface?.let { surfaces.add(it) }
        try {
            device.createCaptureSession(surfaces, object : CameraCaptureSession.StateCallback() {
                override fun onConfigured(session: CameraCaptureSession) {
                    captureSession = session
                    try {
                        previewBuilder = device.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW).apply {
                            previewSurface?.let { addTarget(it) }
                            configureCommon(this)
                        }
                        session.setRepeatingRequest(previewBuilder!!.build(), null, handler)
                        val info = mapOf(
                            "textureId" to (textureEntry?.id() ?: -1),
                            "maxZoom" to maxZoom,
                            "isFront" to isFront,
                            "previewWidth" to pickPreviewSize().width,
                            "previewHeight" to pickPreviewSize().height
                        )
                        result?.success(info)
                    } catch (e: Exception) {
                        Log.e(TAG, "session configure failed", e)
                        result?.error("session_failed", e.message, null)
                    }
                }

                override fun onConfigureFailed(session: CameraCaptureSession) {
                    Log.e(TAG, "session configure failed")
                    result?.error("session_failed", "configure failed", null)
                }
            }, handler)
        } catch (e: Exception) {
            Log.e(TAG, "createCaptureSession failed", e)
            result?.error("session_failed", e.message, null)
        }
    }

    private fun configureCommon(builder: CaptureRequest.Builder) {
        // AF / AE / AWB defaults
        builder.set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE)
        builder.set(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.CONTROL_AE_MODE_ON)
        builder.set(CaptureRequest.CONTROL_AWB_MODE, CaptureRequest.CONTROL_AWB_MODE_AUTO)
        builder.set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, chosenFpsRange)
        builder.set(CaptureRequest.JPEG_ORIENTATION, computeJpegOrientation())
        applyZoomTo(builder)
        applyFlashTo(builder)
        applyExposureTo(builder)
        applyMeteringTo(builder)
        if (manualMode) applyManualTo(builder)
    }

    private fun computeJpegOrientation(): Int {
        val rotation = getDisplayRotation()
        val degrees = rotation * 90
        return if (isFront) {
            (sensorOrientation + degrees) % 360
        } else {
            (sensorOrientation - degrees + 360) % 360
        }
    }

    private fun getDisplayRotation(): Int {
        val activity = activityBinding?.activity
        val rotation = activity?.window?.decorView?.display?.rotation
            ?: activity?.windowManager?.defaultDisplay?.rotation
            ?: Surface.ROTATION_0
        return rotation
    }

    // ---------- Repeating request updates ----------

    private fun applyRepeating() {
        val session = captureSession ?: return
        val builder = previewBuilder ?: return
        try {
            // rebuild common settings each time to keep consistent
            configureCommon(builder)
            session.setRepeatingRequest(builder.build(), null, handler)
        } catch (e: Exception) {
            Log.e(TAG, "applyRepeating failed", e)
        }
    }

    private fun applyZoom() {
        applyRepeating()
    }

    private fun applyZoomTo(builder: CaptureRequest.Builder) {
        val array = activeArray ?: return
        if (zoomMultiplier <= 1.0) {
            builder.set(CaptureRequest.SCALER_CROP_REGION, Rect(array))
            return
        }
        val z = zoomMultiplier.coerceAtMost(maxZoom)
        val cropW = (array.width() / z).toInt().coerceAtLeast(1)
        val cropH = (array.height() / z).toInt().coerceAtLeast(1)
        val left = array.centerX() - cropW / 2
        val top = array.centerY() - cropH / 2
        val right = left + cropW
        val bottom = top + cropH
        builder.set(
            CaptureRequest.SCALER_CROP_REGION,
            Rect(
                left.coerceIn(array.left, array.right - cropW),
                top.coerceIn(array.top, array.bottom - cropH),
                (left.coerceIn(array.left, array.right - cropW) + cropW),
                (top.coerceIn(array.top, array.bottom - cropH) + cropH)
            )
        )
    }

    private fun applyFlash() {
        applyRepeating()
    }

    private fun applyFlashTo(builder: CaptureRequest.Builder, forStill: Boolean = false) {
        when (flashModeName) {
            "torch" -> {
                builder.set(CaptureRequest.FLASH_MODE, CaptureRequest.FLASH_MODE_TORCH)
                builder.set(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.CONTROL_AE_MODE_ON)
            }
            "auto" -> {
                builder.set(CaptureRequest.FLASH_MODE, CaptureRequest.FLASH_MODE_OFF)
                builder.set(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.CONTROL_AE_MODE_ON_AUTO_FLASH)
            }
            "on" -> {
                // Camera2 has no forced-on flash for previews; SINGLE fires when
                // 3A metering decides, OFF+auto-flash AE approximates "on".
                if (forStill) {
                    builder.set(CaptureRequest.FLASH_MODE, CaptureRequest.FLASH_MODE_SINGLE)
                    builder.set(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.CONTROL_AE_MODE_ON)
                } else {
                    builder.set(CaptureRequest.FLASH_MODE, CaptureRequest.FLASH_MODE_OFF)
                    builder.set(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.CONTROL_AE_MODE_ON_AUTO_FLASH)
                }
            }
            else -> {
                builder.set(CaptureRequest.FLASH_MODE, CaptureRequest.FLASH_MODE_OFF)
                builder.set(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.CONTROL_AE_MODE_ON)
            }
        }
    }

    private fun applyExposure() {
        applyRepeating()
    }

    private fun applyExposureTo(builder: CaptureRequest.Builder) {
        if (!manualMode) {
            builder.set(CaptureRequest.CONTROL_AE_EXPOSURE_COMPENSATION, exposureCompensation)
        }
    }

    private fun applyMeteringTo(builder: CaptureRequest.Builder) {
        val rect = meteringRect
        if (rect != null) {
            val region = MeteringRectangle(rect, MeteringRectangle.METERING_WEIGHT_MAX)
            builder.set(CaptureRequest.CONTROL_AF_REGIONS, arrayOf(region))
            builder.set(CaptureRequest.CONTROL_AE_REGIONS, arrayOf(region))
            builder.set(CaptureRequest.CONTROL_AWB_REGIONS, arrayOf(region))
        } else {
            builder.set(CaptureRequest.CONTROL_AF_REGIONS, null)
            builder.set(CaptureRequest.CONTROL_AE_REGIONS, null)
            builder.set(CaptureRequest.CONTROL_AWB_REGIONS, null)
        }
    }

    private fun applyTapFocus(x: Double, y: Double) {
        val array = activeArray ?: return
        // The preview stream is a center-crop of the sensor active array to the
        // preview aspect ratio. Map normalized preview coords into that region.
        var left = array.left
        var top = array.top
        var width = array.width()
        var height = array.height()
        if (previewWidth > 0 && previewHeight > 0 && width > 0 && height > 0) {
            val previewAspect = previewWidth.toDouble() / previewHeight
            val sensorAspect = width.toDouble() / height
            if (sensorAspect > previewAspect) {
                val newW = (height * previewAspect).toInt()
                left = array.centerX() - newW / 2
                width = newW
            } else if (sensorAspect < previewAspect) {
                val newH = (width / previewAspect).toInt()
                top = array.centerY() - newH / 2
                height = newH
            }
        }
        val fx = (x * width).toInt().coerceIn(0, width - 1)
        val fy = (y * height).toInt().coerceIn(0, height - 1)
        val size = (width / 5).coerceIn(100, 400)
        meteringRect = Rect(
            (left + fx - size / 2).coerceIn(array.left, array.right - size),
            (top + fy - size / 2).coerceIn(array.top, array.bottom - size),
            (left + fx + size / 2).coerceIn(array.left + size, array.right),
            (top + fy + size / 2).coerceIn(array.top + size, array.bottom)
        )
        applyRepeating()
    }

    // ---------- Manual control ----------

    private fun applyManual() {
        applyRepeating()
    }

    private fun applyManualTo(builder: CaptureRequest.Builder) {
        if (manualMode) {
            builder.set(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.CONTROL_AE_MODE_OFF)
            if (manualWbKelvin > 0) {
                builder.set(CaptureRequest.CONTROL_AWB_MODE, wbPresetForKelvin(manualWbKelvin))
            } else {
                builder.set(CaptureRequest.CONTROL_AWB_MODE, CaptureRequest.CONTROL_AWB_MODE_OFF)
            }
            builder.set(CaptureRequest.FLASH_MODE, CaptureRequest.FLASH_MODE_OFF)
            if (manualIso > 0) {
                builder.set(CaptureRequest.SENSOR_SENSITIVITY, manualIso * 100)
            }
            if (manualShutterNanos > 0) {
                builder.set(CaptureRequest.SENSOR_EXPOSURE_TIME, manualShutterNanos)
            }
            if (manualFocusDistance >= 0f) {
                builder.set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_OFF)
                builder.set(CaptureRequest.LENS_FOCUS_DISTANCE, manualFocusDistance)
            }
        } else {
            builder.set(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.CONTROL_AE_MODE_ON)
            builder.set(CaptureRequest.CONTROL_AWB_MODE, CaptureRequest.CONTROL_AWB_MODE_AUTO)
            builder.set(CaptureRequest.SENSOR_SENSITIVITY, null)
            builder.set(CaptureRequest.SENSOR_EXPOSURE_TIME, null)
            builder.set(CaptureRequest.LENS_FOCUS_DISTANCE, null)
            builder.set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE)
        }
    }

    private fun wbPresetForKelvin(kelvin: Int): Int {
        return when {
            kelvin < 3200 -> CaptureRequest.CONTROL_AWB_MODE_INCANDESCENT
            kelvin < 3800 -> CaptureRequest.CONTROL_AWB_MODE_FLUORESCENT
            kelvin < 4800 -> CaptureRequest.CONTROL_AWB_MODE_WARM_FLUORESCENT
            kelvin < 6200 -> CaptureRequest.CONTROL_AWB_MODE_DAYLIGHT
            kelvin < 7200 -> CaptureRequest.CONTROL_AWB_MODE_CLOUDY_DAYLIGHT
            else -> CaptureRequest.CONTROL_AWB_MODE_TWILIGHT
        }
    }

    // ---------- Still capture ----------

    private fun capturePhoto(result: Result) {
        val session = captureSession ?: run { result.error("no_session", null, null); return }
        val device = cameraDevice ?: run { result.error("no_device", null, null); return }
        val reader = imageReader ?: run { result.error("no_reader", null, null); return }
        pendingStillResult = result
        try {
            val builder = device.createCaptureRequest(CameraDevice.TEMPLATE_STILL_CAPTURE).apply {
                reader.surface?.let { addTarget(it) }
                previewSurface?.let {
                    // copy zoom/flash/orientation
                }
                configureStill(this)
            }
            session.capture(builder.build(), object : CameraCaptureSession.CaptureCallback() {
                override fun onCaptureCompleted(
                    session: CameraCaptureSession,
                    request: CaptureRequest,
                    result: TotalCaptureResult
                ) {
                    val image = reader.acquireLatestImage() ?: return
                    try {
                        val buffer = image.planes[0].buffer
                        val bytes = ByteArray(buffer.remaining())
                        buffer.get(bytes)
                        val dir = File(appContext.cacheDir, "captures").apply { mkdirs() }
                        val file = File(dir, "img_${System.currentTimeMillis()}.jpg")
                        FileOutputStream(file).use { it.write(bytes) }
                        pendingStillResult?.success(file.absolutePath)
                        pendingStillResult = null
                    } catch (e: Exception) {
                        pendingStillResult?.error("save_failed", e.message, null)
                        pendingStillResult = null
                    } finally {
                        image.close()
                    }
                }

                override fun onCaptureFailed(
                    session: CameraCaptureSession,
                    request: CaptureRequest,
                    failure: android.hardware.camera2.CaptureFailure
                ) {
                    pendingStillResult?.error("capture_failed", "reason ${failure.reason}", null)
                    pendingStillResult = null
                }
            }, handler)
        } catch (e: Exception) {
            Log.e(TAG, "capturePhoto failed", e)
            result.error("capture_failed", e.message, null)
        }
    }

    private fun configureStill(builder: CaptureRequest.Builder) {
        builder.set(CaptureRequest.CONTROL_AF_MODE, CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE)
        builder.set(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.CONTROL_AE_MODE_ON)
        builder.set(CaptureRequest.CONTROL_AWB_MODE, CaptureRequest.CONTROL_AWB_MODE_AUTO)
        builder.set(CaptureRequest.JPEG_ORIENTATION, computeJpegOrientation())
        builder.set(CaptureRequest.JPEG_QUALITY, 95.toByte())
        applyZoomTo(builder)
        applyFlashTo(builder, forStill = true)
        applyMeteringTo(builder)
        if (manualMode) applyManualTo(builder)
    }

    // ---------- Video ----------

    private fun startVideo(result: Result) {
        if (isRecording) {
            result.error("already_recording", null, null)
            return
        }
        handler.post {
            try {
                val dir = File(appContext.cacheDir, "captures").apply { mkdirs() }
                videoFile = File(dir, "vid_${System.currentTimeMillis()}.mp4")
                val recorder = if (Build.VERSION.SDK_INT >= 31) MediaRecorder(appContext) else MediaRecorder()
                mediaRecorder = recorder
                recorder.setAudioSource(MediaRecorder.AudioSource.MIC)
                recorder.setVideoSource(MediaRecorder.VideoSource.SURFACE)
                recorder.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
                recorder.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
                recorder.setVideoEncoder(MediaRecorder.VideoEncoder.H264)
                val size = pickPreviewSize()
                recorder.setVideoSize(size.width, size.height)
                recorder.setVideoFrameRate(if (fpsMode == "slowmo") 60 else 30)
                recorder.setVideoEncodingBitRate(10_000_000)
                recorder.setOrientationHint(computeJpegOrientation())
                recorder.setOutputFile(videoFile!!.absolutePath)
                recorder.prepare()
                recorderSurface = recorder.surface

                // Only one capture session can be active per camera: close the
                // preview session before creating the recording session.
                try {
                    captureSession?.stopRepeating()
                    captureSession?.close()
                } catch (_: Exception) {}
                captureSession = null

                val device = cameraDevice
                if (device == null) {
                    result.error("no_device", null, null)
                    return@post
                }
                device.createCaptureSession(
                    listOf(recorderSurface!!),
                    object : CameraCaptureSession.StateCallback() {
                        override fun onConfigured(session: CameraCaptureSession) {
                            captureSession = session
                            try {
                                val builder = device.createCaptureRequest(CameraDevice.TEMPLATE_RECORD).apply {
                                    addTarget(recorderSurface!!)
                                    configureCommon(this)
                                    set(CaptureRequest.CONTROL_AE_MODE, CaptureRequest.CONTROL_AE_MODE_ON)
                                }
                                session.setRepeatingRequest(builder.build(), null, handler)
                                recorder.start()
                                isRecording = true
                                result.success(videoFile!!.absolutePath)
                            } catch (e: Exception) {
                                Log.e(TAG, "startVideo session failed", e)
                                result.error("record_failed", e.message, null)
                            }
                        }

                        override fun onConfigureFailed(session: CameraCaptureSession) {
                            result.error("record_failed", "configure failed", null)
                        }
                    },
                    handler
                )
            } catch (e: Exception) {
                Log.e(TAG, "startVideo failed", e)
                result.error("record_failed", e.message, null)
            }
        }
    }

    private fun stopVideo(result: Result) {
        handler.post {
            try {
                val session = captureSession
                val recorder = mediaRecorder
                if (session != null) {
                    try { session.stopRepeating() } catch (_: Exception) {}
                }
                if (recorder != null) {
                    try { recorder.stop() } catch (_: Exception) {}
                    recorder.release()
                }
                mediaRecorder = null
                recorderSurface = null
                isRecording = false
                captureSession?.close()
                captureSession = null
                // restore preview session
                createPreviewSession()
                result.success(videoFile?.absolutePath)
                videoFile = null
            } catch (e: Exception) {
                Log.e(TAG, "stopVideo failed", e)
                result.error("stop_failed", e.message, null)
            }
        }
    }

    // ---------- Gallery insert ----------

    private fun insertToGallery(path: String, isVideo: Boolean): String? {
        return try {
            val file = File(path)
            if (!file.exists()) return null
            val mime = if (isVideo) "video/mp4"
            else if (file.extension.equals("png", true)) "image/png" else "image/jpeg"
            if (Build.VERSION.SDK_INT >= 29) {
                val collection = if (isVideo) MediaStore.Video.Media.EXTERNAL_CONTENT_URI
                else MediaStore.Images.Media.EXTERNAL_CONTENT_URI
                val values = ContentValues().apply {
                    put(MediaStore.MediaColumns.DISPLAY_NAME, file.name)
                    put(MediaStore.MediaColumns.MIME_TYPE, mime)
                    put(MediaStore.MediaColumns.RELATIVE_PATH, if (isVideo) "DCIM/ProCamera" else "DCIM/ProCamera")
                    put(MediaStore.MediaColumns.IS_PENDING, 1)
                }
                val uri = appContext.contentResolver.insert(collection, values) ?: return null
                appContext.contentResolver.openOutputStream(uri)?.use { out ->
                    file.inputStream().use { it.copyTo(out) }
                }
                values.clear()
                values.put(MediaStore.MediaColumns.IS_PENDING, 0)
                appContext.contentResolver.update(uri, values, null, null)
                uri.toString()
            } else {
                // legacy: copy path insert
                val collection = if (isVideo) MediaStore.Video.Media.EXTERNAL_CONTENT_URI
                else MediaStore.Images.Media.EXTERNAL_CONTENT_URI
                val values = ContentValues().apply {
                    put(MediaStore.MediaColumns.DATA, file.absolutePath)
                    put(MediaStore.MediaColumns.DISPLAY_NAME, file.name)
                    put(MediaStore.MediaColumns.MIME_TYPE, mime)
                }
                appContext.contentResolver.insert(collection, values)?.toString()
            }
        } catch (e: Exception) {
            Log.e(TAG, "insertToGallery failed", e)
            null
        }
    }

    // ---------- Cleanup ----------

    private fun closeCamera() {
        try {
            captureSession?.close()
        } catch (_: Exception) {}
        captureSession = null
        try {
            cameraDevice?.close()
        } catch (_: Exception) {}
        cameraDevice = null
        try {
            imageReader?.close()
        } catch (_: Exception) {}
        imageReader = null
        try {
            previewSurface?.release()
        } catch (_: Exception) {}
        previewSurface = null
        try {
            textureEntry?.release()
        } catch (_: Exception) {}
        textureEntry = null
        try {
            mediaRecorder?.release()
        } catch (_: Exception) {}
        mediaRecorder = null
        isRecording = false
    }
}

package com.privateagent.private_agent

import android.app.ActivityManager
import android.app.AppOpsManager
import android.app.usage.UsageStatsManager
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.media.AudioManager
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.os.StatFs
import android.provider.MediaStore
import android.provider.Settings
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.util.Base64
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.Calendar
import kotlin.math.roundToInt
import kotlin.math.sqrt

/**
 * Bridges Flutter -> [AgentAccessibilityService] via `com.privateagent/accessibility`
 * and continuous hands-free voice via `com.privateagent/speech`.
 */
class MainActivity : FlutterActivity() {

    private val channelName = "com.privateagent/accessibility"
    private val speechChannelName = "com.privateagent/speech"
    private var accessibilityChannel: MethodChannel? = null
    private var speechChannel: MethodChannel? = null
    private var speechRecognizer: SpeechRecognizer? = null
    private var recognitionIntent: Intent? = null
    private var isContinuousListening = false
    private var isRestartPending = false
    private val mainHandler = Handler(Looper.getMainLooper())

    // Background Media / Music protection (avoids audio-focus theft that pauses YouTube / music players)
    private var mediaSuppressionUntil: Long = 0L

    private fun isMediaPlaybackActive(): Boolean {
        return try {
            val audioManager = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
            val musicActive = audioManager?.isMusicActive ?: false
            val suppressed = System.currentTimeMillis() < mediaSuppressionUntil
            musicActive || suppressed
        } catch (_: Exception) {
            false
        }
    }

    private var mediaPlayer: android.media.MediaPlayer? = null
    private var playResult: MethodChannel.Result? = null

    private val cameraRequestCode = 9102
    private var pendingCameraResult: MethodChannel.Result? = null
    private var currentPhotoPath: String? = null

    // Sentry Tactical Anti-Theft Watchdog
    private var sensorManager: SensorManager? = null
    private var accelerometer: Sensor? = null
    private var isSentryArmed = false
    private var lastAccelMagnitude = 0f
    private var sentryLastTriggerTime = 0L

    // Air Gestures Zero-Touch Proximity Sensor
    private var proximitySensor: Sensor? = null
    private var isAirGesturesArmed = false
    private var proximityNearTime = 0L
    private var lastWaveTime = 0L

    // Charging & Power Telemetry Receiver
    private var powerReceiver: android.content.BroadcastReceiver? = null

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == cameraRequestCode) {
            val result = pendingCameraResult
            pendingCameraResult = null
            if (resultCode == RESULT_OK && currentPhotoPath != null) {
                try {
                    val file = File(currentPhotoPath!!)
                    if (file.exists() && file.length() > 0) {
                        val bytes = file.readBytes()
                        val b64 = Base64.encodeToString(bytes, Base64.NO_WRAP)
                        result?.success(
                            mapOf(
                                "path" to file.absolutePath,
                                "base64" to b64,
                                "size" to bytes.size
                            )
                        )
                        return
                    }
                } catch (e: Exception) {
                    result?.error("CAMERA_ERROR", "Failed to process photo: ${e.message}", null)
                    return
                }
            }
            result?.error("CAMERA_CANCELLED", "User cancelled photo capture", null)
        }
    }

    override fun onDestroy() {
        stopNativeListening()
        try {
            speechRecognizer?.destroy()
            speechRecognizer = null
        } catch (_: Exception) {}
        try {
            mediaPlayer?.let {
                if (it.isPlaying) it.stop()
                it.release()
            }
        } catch (_: Exception) {}
        mediaPlayer = null
        playResult = null
        try {
            sensorManager?.unregisterListener(sentrySensorListener)
        } catch (_: Exception) {}
        try {
            sensorManager?.unregisterListener(airGestureListener)
        } catch (_: Exception) {}
        try {
            if (powerReceiver != null) {
                unregisterReceiver(powerReceiver)
                powerReceiver = null
            }
        } catch (_: Exception) {}
        isSentryArmed = false
        isAirGesturesArmed = false
        super.onDestroy()
    }

    private val sentrySensorListener = object : SensorEventListener {
        override fun onSensorChanged(event: SensorEvent?) {
            if (!isSentryArmed || event == null) return
            val x = event.values[0]
            val y = event.values[1]
            val z = event.values[2]
            val magnitude = sqrt((x * x + y * y + z * z).toDouble()).toFloat()
            if (lastAccelMagnitude == 0f) {
                lastAccelMagnitude = magnitude
                return
            }
            val delta = Math.abs(magnitude - lastAccelMagnitude)
            lastAccelMagnitude = magnitude
            // Sensitivity threshold for pick-up / movement
            if (delta > 2.2f) {
                val now = System.currentTimeMillis()
                if (now - sentryLastTriggerTime > 6000L) { // Debounce 6 seconds
                    sentryLastTriggerTime = now
                    triggerSentryAlarm(delta)
                }
            }
        }
        override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
    }

    /**
     * Phone lifted: capture the front camera first, then the back camera.
     * Both frames are saved to the gallery (Pictures/JARVIS Sentry) and sent to
     * Flutter, which forwards them to Telegram and WhatsApp.
     */
    private fun triggerSentryAlarm(deltaMagnitude: Float) {
        mainHandler.post {
            captureCameraPhotoSilent(CameraCharacteristics.LENS_FACING_FRONT, "front") { frontB64, frontPath ->
                mainHandler.postDelayed({
                    captureCameraPhotoSilent(CameraCharacteristics.LENS_FACING_BACK, "back") { backB64, backPath ->
                        val payload = mapOf(
                            "type" to "sentry_breach",
                            "timestamp" to System.currentTimeMillis(),
                            "delta" to deltaMagnitude.toDouble(),
                            "frontBase64" to (frontB64 ?: ""),
                            "frontPath" to (frontPath ?: ""),
                            "backBase64" to (backB64 ?: ""),
                            "backPath" to (backPath ?: ""),
                            "gallerySaved" to ((frontPath ?: "").isNotEmpty() || (backPath ?: "").isNotEmpty()),
                            // Legacy keys keep old callers working.
                            "base64" to (frontB64 ?: ""),
                            "path" to (frontPath ?: "")
                        )
                        accessibilityChannel?.invokeMethod("onSentryMovementDetected", payload)
                    }
                }, 900L)
            }
        }
    }

    /** Copies a sentry frame into the phone gallery. API 29+ needs no permission. */
    private fun saveSentryImageToGallery(
        bytes: ByteArray,
        displayName: String,
        folder: String = "Pictures/JARVIS Sentry"
    ): Boolean {
        return try {
            val values = ContentValues().apply {
                put(MediaStore.Images.Media.DISPLAY_NAME, displayName)
                put(MediaStore.Images.Media.MIME_TYPE, "image/jpeg")
                put(MediaStore.Images.Media.DATE_ADDED, System.currentTimeMillis() / 1000)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    put(MediaStore.Images.Media.RELATIVE_PATH, folder)
                    put(MediaStore.Images.Media.IS_PENDING, 1)
                }
            }
            val uri = contentResolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
                ?: return false
            contentResolver.openOutputStream(uri)?.use { it.write(bytes) } ?: return false
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                values.clear()
                values.put(MediaStore.Images.Media.IS_PENDING, 0)
                contentResolver.update(uri, values, null, null)
            }
            true
        } catch (e: Exception) {
            android.util.Log.w("SENTRY_WATCHDOG", "Gallery save failed: ${e.message}")
            false
        }
    }

    private fun captureCameraPhotoSilent(
        lensFacing: Int,
        label: String,
        onCaptured: (String?, String?) -> Unit
    ) {
        var finished = false
        fun finish(result: String?, path: String?) {
            if (finished) return
            finished = true
            onCaptured(result, path)
        }
        // A camera that never opens must not stall the alert forever.
        mainHandler.postDelayed({ finish(null, null) }, 7000L)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
                val cm = getSystemService(Context.CAMERA_SERVICE) as? CameraManager
                val cameraId = cm?.cameraIdList?.firstOrNull { id ->
                    val chars = cm?.getCameraCharacteristics(id)
                    chars?.get(CameraCharacteristics.LENS_FACING) == lensFacing
                }

                if (cameraId != null && cm != null) {
                    val photoDir = File(cacheDir, "sentry_snapshots").apply { mkdirs() }
                    val stamp = System.currentTimeMillis()
                    val photoFile = File(photoDir, "sentry_${label}_$stamp.jpg")

                    val reader = android.media.ImageReader.newInstance(640, 480, android.graphics.ImageFormat.JPEG, 2)
                    reader.setOnImageAvailableListener({ ir ->
                        try {
                            val img = ir.acquireLatestImage()
                            if (img != null) {
                                val buffer = img.planes[0].buffer
                                val bytes = ByteArray(buffer.remaining())
                                buffer.get(bytes)
                                img.close()
                                photoFile.writeBytes(bytes)
                                saveSentryImageToGallery(bytes, "jarvis_sentry_${label}_$stamp.jpg")
                                finish(Base64.encodeToString(bytes, Base64.NO_WRAP), photoFile.absolutePath)
                                return@setOnImageAvailableListener
                            }
                        } catch (_: Exception) {}
                        finish(null, null)
                    }, mainHandler)

                    cm.openCamera(cameraId, object : CameraDevice.StateCallback() {
                        override fun onOpened(camera: CameraDevice) {
                            try {
                                val captureBuilder = camera.createCaptureRequest(CameraDevice.TEMPLATE_STILL_CAPTURE)
                                captureBuilder.addTarget(reader.surface)
                                camera.createCaptureSession(listOf(reader.surface), object : android.hardware.camera2.CameraCaptureSession.StateCallback() {
                                    override fun onConfigured(session: android.hardware.camera2.CameraCaptureSession) {
                                        try {
                                            session.capture(captureBuilder.build(), object : android.hardware.camera2.CameraCaptureSession.CaptureCallback() {
                                                override fun onCaptureCompleted(s: android.hardware.camera2.CameraCaptureSession, request: android.hardware.camera2.CaptureRequest, total: android.hardware.camera2.TotalCaptureResult) {
                                                    mainHandler.postDelayed({
                                                        try { camera.close() } catch (_: Exception) {}
                                                    }, 500L)
                                                }
                                            }, mainHandler)
                                        } catch (_: Exception) {
                                            try { camera.close() } catch (_: Exception) {}
                                            finish(null, null)
                                        }
                                    }
                                    override fun onConfigureFailed(session: android.hardware.camera2.CameraCaptureSession) {
                                        try { camera.close() } catch (_: Exception) {}
                                        finish(null, null)
                                    }
                                }, mainHandler)
                            } catch (e: Exception) {
                                try { camera.close() } catch (_: Exception) {}
                                finish(null, null)
                            }
                        }
                        override fun onDisconnected(camera: CameraDevice) {
                            try { camera.close() } catch (_: Exception) {}
                            finish(null, null)
                        }
                        override fun onError(camera: CameraDevice, error: Int) {
                            try { camera.close() } catch (_: Exception) {}
                            finish(null, null)
                        }
                    }, mainHandler)
                    return
                }
            }
        } catch (_: Exception) {}
        finish(null, null)
    }

    // -----------------------------------------------------------------
    // Air Gestures Zero-Touch Proximity Sensor Listener & Dispatcher
    // -----------------------------------------------------------------
    private val airGestureListener = object : SensorEventListener {
        override fun onSensorChanged(event: SensorEvent?) {
            if (!isAirGesturesArmed || event == null) return
            val distance = event.values[0]
            val maxRange = event.sensor.maximumRange
            val isNear = (distance < maxRange && distance <= 4.0f) || distance == 0f

            val now = System.currentTimeMillis()
            if (isNear) {
                if (proximityNearTime == 0L) {
                    proximityNearTime = now
                    android.util.Log.d("JARVIS_GESTURE", "Proximity near started at $now")
                }
            } else {
                if (proximityNearTime > 0L) {
                    val duration = now - proximityNearTime
                    proximityNearTime = 0L
                    android.util.Log.d("JARVIS_GESTURE", "Proximity far: duration=${duration}ms")

                    if (duration in 25..800) {
                        val waveDelta = now - lastWaveTime
                        if (waveDelta in 80..1200) {
                            lastWaveTime = 0L
                            dispatchAirGesture("double_wave", duration)
                        } else {
                            lastWaveTime = now
                            mainHandler.postDelayed({
                                if (lastWaveTime == now) {
                                    dispatchAirGesture("wave", duration)
                                }
                            }, 400L)
                        }
                    } else if (duration in 801..3500) {
                        dispatchAirGesture("palm_hover", duration)
                    }
                }
            }
        }
        override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
    }

    private fun dispatchAirGesture(gesture: String, durationMs: Long) {
        mainHandler.post {
            val payload = mapOf(
                "gesture" to gesture,
                "durationMs" to durationMs,
                "timestamp" to System.currentTimeMillis()
            )
            accessibilityChannel?.invokeMethod("onAirGesture", payload)
        }
    }

    // -----------------------------------------------------------------
    // Arc Reactor Charging & Battery Telemetry Receiver
    // -----------------------------------------------------------------
    private fun setupPowerReceiver() {
        if (powerReceiver != null) return
        val filter = IntentFilter().apply {
            addAction(Intent.ACTION_POWER_CONNECTED)
            addAction(Intent.ACTION_POWER_DISCONNECTED)
        }
        powerReceiver = object : android.content.BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                val action = intent?.action ?: return
                val isConnected = action == Intent.ACTION_POWER_CONNECTED
                val telemetry = getBatteryTelemetryDetails(isConnected)
                mainHandler.post {
                    if (isConnected) {
                        accessibilityChannel?.invokeMethod("onPowerConnected", telemetry)
                    } else {
                        accessibilityChannel?.invokeMethod("onPowerDisconnected", telemetry)
                    }
                }
            }
        }
        try {
            registerReceiver(powerReceiver, filter)
        } catch (_: Exception) {}
    }

    private fun getBatteryTelemetryDetails(forceChargingState: Boolean? = null): Map<String, Any> {
        val bm = getSystemService(Context.BATTERY_SERVICE) as? BatteryManager
        val batteryIntent = registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val level = bm?.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY) ?: -1
        val isCharging = forceChargingState ?: (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) bm?.isCharging ?: false else false)
        val voltageMv = batteryIntent?.getIntExtra(BatteryManager.EXTRA_VOLTAGE, 0) ?: 0
        val tempRaw = batteryIntent?.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, 0) ?: 0
        val tempC = tempRaw / 10.0
        val plugged = batteryIntent?.getIntExtra(BatteryManager.EXTRA_PLUGGED, -1) ?: -1

        val currentUa = bm?.getIntProperty(BatteryManager.BATTERY_PROPERTY_CURRENT_NOW) ?: 0
        val currentMa = Math.abs(currentUa) / 1000

        val chargeType = when (plugged) {
            BatteryManager.BATTERY_PLUGGED_AC -> "AC Turbo / Wall Adapter"
            BatteryManager.BATTERY_PLUGGED_USB -> "USB Bus Terminal"
            BatteryManager.BATTERY_PLUGGED_WIRELESS -> "Wireless Inductive Flux"
            else -> if (isCharging) "Direct Power Line" else "Internal Arc Core"
        }

        val volts = if (voltageMv > 0) voltageMv / 1000.0 else 4.0
        val amps = if (currentMa > 0) currentMa / 1000.0 else if (isCharging) 2.5 else 0.4
        val wattage = volts * amps

        return mapOf(
            "isCharging" to isCharging,
            "batteryLevel" to level,
            "voltageMv" to voltageMv,
            "temperatureC" to tempC,
            "currentMa" to currentMa,
            "chargeType" to chargeType,
            "wattage" to (Math.round(wattage * 10.0) / 10.0),
            "timestamp" to System.currentTimeMillis()
        )
    }

    private fun getTargetFolder(name: String?): File {
        return when (name?.lowercase()?.trim()) {
            "documents", "document", "docs" -> {
                Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOCUMENTS)
            }
            "pictures", "picture", "images", "photos" -> {
                Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES)
            }
            "music", "audio" -> {
                Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_MUSIC)
            }
            "dcim" -> {
                Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DCIM)
            }
            "download", "downloads", null, "" -> {
                Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
            }
            else -> {
                val custom = File(Environment.getExternalStorageDirectory(), name)
                if (custom.exists() || custom.mkdirs()) custom else Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
            }
        }.apply { mkdirs() }
    }

    private fun obtainSpeechRecognizer(): SpeechRecognizer {
        // ALWAYS use standard SpeechRecognizer.createSpeechRecognizer(this),
        // which connects to Google's robust Speech Services (com.google.android.tts).
        // DO NOT use createOnDeviceSpeechRecognizer on Android 12+ / Motorola,
        // because Motorola delegates it to AiAiSpeechRecognitionService (com.google.android.as)
        // which crashes with java.io.InterruptedIOException in PipedOutputStream.
        return SpeechRecognizer.createSpeechRecognizer(this)
    }

    private fun containsWakeWord(text: String): Boolean {
        val lower = text.lowercase()
        return lower.contains("jarvis") ||
               lower.contains("javis") ||
               lower.contains("jervis") ||
               lower.contains("jarves") ||
               lower.contains("jarvice") ||
               lower.contains("charvis") ||
               lower.contains("travis") ||
               lower.contains("service") ||
               lower.contains("davis") ||
               lower.contains("davies") ||
               lower.contains("harvest") ||
               lower.contains("jarvi") ||
               lower.contains("google") ||
               lower.contains("j.a.r.v.i.s")
    }

    private fun safeCancelAndDestroy() {
        try {
            speechRecognizer?.destroy()
        } catch (_: Exception) {}
        speechRecognizer = null
    }

    private val restartRunnable = Runnable {
        isRestartPending = false
        if (!isContinuousListening) return@Runnable

        // If background music or media is actively playing on the phone,
        // DO NOT start SpeechRecognizer. Calling startListening() forces Google Speech Services
        // to request audio focus (AUDIOFOCUS_GAIN_TRANSIENT), which causes active media players
        // (YouTube, Spotify, etc.) to pause and resume in an endless loop.
        if (isMediaPlaybackActive()) {
            android.util.Log.d("JARVIS_VOICE", "Media/Music playback is active on device. Deferring SpeechRecognizer restart.")
            scheduleRestart(1500L)
            return@Runnable
        }

        try {
            safeCancelAndDestroy()
            val recognizer = obtainSpeechRecognizer().apply {
                setRecognitionListener(recognitionListener)
            }
            speechRecognizer = recognizer
            val intent = recognitionIntent ?: buildRecognitionIntent()
            recognizer.startListening(intent)
            android.util.Log.i("JARVIS_VOICE", "restartRunnable: recognizer restarted cleanly")
        } catch (e: Exception) {
            android.util.Log.e("JARVIS_VOICE", "restartRunnable failed: ${e.message}")
            safeCancelAndDestroy()
            scheduleRestart(150L)
        }
    }

    private fun scheduleRestart(delayMillis: Long) {
        if (!isContinuousListening) return
        isRestartPending = true
        mainHandler.removeCallbacks(restartRunnable)
        mainHandler.postDelayed(restartRunnable, delayMillis)
    }

    private val recognitionListener = object : RecognitionListener {
        override fun onReadyForSpeech(params: Bundle?) {
            isRestartPending = false
            mainHandler.post {
                speechChannel?.invokeMethod("onSpeechStatus", "listening")
            }
        }

        override fun onBeginningOfSpeech() {}

        override fun onRmsChanged(rmsdB: Float) {
            mainHandler.post {
                speechChannel?.invokeMethod("onSoundLevel", rmsdB.toDouble())
            }
        }

        override fun onBufferReceived(buffer: ByteArray?) {}

        override fun onEndOfSpeech() {
            mainHandler.post {
                speechChannel?.invokeMethod("onSpeechStatus", "endOfSpeech")
            }
        }

        override fun onError(error: Int) {
            android.util.Log.i("JARVIS_VOICE", "onError: code=$error, isContinuous=$isContinuousListening")
            mainHandler.post {
                speechChannel?.invokeMethod("onSpeechStatus", "error:$error")
            }

            if (!isContinuousListening) {
                mainHandler.post {
                    speechChannel?.invokeMethod("onSpeechStatus", "notListening")
                }
                return
            }

            // Only stop if user explicitly revoked permission
            if (error == SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS) {
                isContinuousListening = false
                safeCancelAndDestroy()
                mainHandler.post {
                    speechChannel?.invokeMethod("onSpeechStatus", "notListening")
                }
                return
            }

            // For all timeouts, silence, client hiccups, busy signals, audio glitches:
            // Destroy and re-arm cleanly so listening never stops!
            safeCancelAndDestroy()
            val delay = when (error) {
                SpeechRecognizer.ERROR_NO_MATCH,
                SpeechRecognizer.ERROR_SPEECH_TIMEOUT -> 50L
                SpeechRecognizer.ERROR_RECOGNIZER_BUSY,
                SpeechRecognizer.ERROR_CLIENT -> 120L
                else -> 250L
            }
            scheduleRestart(delay)
        }

        override fun onResults(results: Bundle?) {
            val matches = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
            val best = matches?.firstOrNull { containsWakeWord(it) } ?: matches?.firstOrNull() ?: ""
            android.util.Log.i("JARVIS_VOICE", "onResults: best='$best', matches=$matches")
            if (best.isNotEmpty()) {
                mainHandler.post {
                    speechChannel?.invokeMethod(
                        "onSpeechResult",
                        mapOf(
                            "text" to best,
                            "isFinal" to true,
                            "candidates" to (matches ?: emptyList<String>())
                        )
                    )
                }
            }

            if (isContinuousListening) {
                scheduleRestart(50L)
            } else {
                mainHandler.post {
                    speechChannel?.invokeMethod("onSpeechStatus", "notListening")
                }
            }
        }

        override fun onPartialResults(partialResults: Bundle?) {
            val matches = partialResults?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
            val best = matches?.firstOrNull { containsWakeWord(it) } ?: matches?.firstOrNull() ?: ""
            if (best.isNotEmpty()) {
                mainHandler.post {
                    speechChannel?.invokeMethod(
                        "onSpeechResult",
                        mapOf(
                            "text" to best,
                            "isFinal" to false,
                            "candidates" to (matches ?: emptyList<String>())
                        )
                    )
                }
            }
        }

        override fun onSegmentResults(segmentResults: Bundle) {
            val matches = segmentResults.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
            val best = matches?.firstOrNull { containsWakeWord(it) } ?: matches?.firstOrNull() ?: ""
            if (best.isNotEmpty()) {
                mainHandler.post {
                    speechChannel?.invokeMethod(
                        "onSpeechResult",
                        mapOf(
                            "text" to best,
                            "isFinal" to false,
                            "candidates" to (matches ?: emptyList<String>())
                        )
                    )
                }
            }
        }

        override fun onEndOfSegmentedSession() {
            if (isContinuousListening) {
                scheduleRestart(50L)
            }
        }

        override fun onEvent(eventType: Int, params: Bundle?) {}
    }

    private fun startNativeListening(continuous: Boolean, manual: Boolean = false) {
        if (manual) {
            // User explicitly initiated voice command (e.g. tap on HUD or mic);
            // clear media suppression so the command is processed immediately.
            mediaSuppressionUntil = 0L
        } else if (isMediaPlaybackActive()) {
            android.util.Log.i("JARVIS_VOICE", "startNativeListening: media is playing and manual=false, deferring speech recognition.")
            isContinuousListening = continuous
            scheduleRestart(1500L)
            return
        }

        if (isContinuousListening && continuous && speechRecognizer != null) {
            android.util.Log.i("JARVIS_VOICE", "startNativeListening: already listening continuously, skipping redundant restart")
            return
        }
        android.util.Log.i("JARVIS_VOICE", "startNativeListening: continuous=$continuous, manual=$manual")
        isContinuousListening = continuous
        mainHandler.removeCallbacks(restartRunnable)
        isRestartPending = false
        mainHandler.post {
            try {
                safeCancelAndDestroy()
                val recognizer = obtainSpeechRecognizer().apply {
                    setRecognitionListener(recognitionListener)
                }
                speechRecognizer = recognizer
                val intent = buildRecognitionIntent()
                recognitionIntent = intent
                recognizer.startListening(intent)
                speechChannel?.invokeMethod("onSpeechStatus", "listening")
            } catch (e: Exception) {
                android.util.Log.e("JARVIS_VOICE", "startNativeListening failed: ${e.message}")
                safeCancelAndDestroy()
                speechChannel?.invokeMethod("onSpeechStatus", "error:${e.message}")
            }
        }
    }

    private fun stopNativeListening() {
        android.util.Log.i("JARVIS_VOICE", "stopNativeListening called")
        isContinuousListening = false
        mainHandler.removeCallbacks(restartRunnable)
        isRestartPending = false
        mainHandler.post {
            safeCancelAndDestroy()
            speechChannel?.invokeMethod("onSpeechStatus", "notListening")
        }
    }

    private fun buildRecognitionIntent(): Intent {
        return Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 5)
            putExtra(RecognizerIntent.EXTRA_CALLING_PACKAGE, packageName)
            putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_COMPLETE_SILENCE_LENGTH_MILLIS, 3000L)
            putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_POSSIBLY_COMPLETE_SILENCE_LENGTH_MILLIS, 2500L)
            putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_MINIMUM_LENGTH_MILLIS, 100L)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // Native Continuous Speech Channel
        val sChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, speechChannelName)
        speechChannel = sChannel
        sChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "startListening" -> {
                    val continuous = call.argument<Boolean>("continuous") ?: true
                    val manual = call.argument<Boolean>("manual") ?: false
                    startNativeListening(continuous, manual)
                    result.success(true)
                }
                "stopListening" -> {
                    stopNativeListening()
                    result.success(true)
                }
                "notifyMediaStarted" -> {
                    val durationMs = (call.argument<Number>("durationMs")?.toLong()) ?: 30000L
                    mediaSuppressionUntil = System.currentTimeMillis() + durationMs
                    android.util.Log.i("JARVIS_VOICE", "notifyMediaStarted: suppressing speech recognition for ${durationMs}ms")
                    safeCancelAndDestroy()
                    scheduleRestart(1500L)
                    result.success(true)
                }
                "isAvailable" -> {
                    val available = SpeechRecognizer.isRecognitionAvailable(this)
                    result.success(available)
                }
                else -> result.notImplemented()
            }
        }

        // Accessibility & System Channel
        val aChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
        accessibilityChannel = aChannel
        setupPowerReceiver()
        aChannel.setMethodCallHandler { call, result ->
                val service = AgentAccessibilityService.instance
                when (call.method) {
                    "isServiceEnabled" -> result.success(
                        AgentAccessibilityService.isConnected
                    )

                    "openAccessibilitySettings" -> {
                        startActivity(
                            Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
                                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        )
                        result.success(true)
                    }

                    "openAppInfoSettings" -> {
                        val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                            data = Uri.fromParts("package", packageName, null)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(true)
                    }

                    "getSmsMessages" -> {
                        val limit = (call.argument<Number>("limit") ?: 20).toInt()
                        try {
                            val messages = mutableListOf<Map<String, Any>>()
                            val cursor = contentResolver.query(
                                Uri.parse("content://sms/inbox"),
                                arrayOf("_id", "address", "body", "date", "read"),
                                null, null, "date DESC LIMIT $limit"
                            )
                            cursor?.use {
                                val addressIdx = it.getColumnIndex("address")
                                val bodyIdx = it.getColumnIndex("body")
                                val dateIdx = it.getColumnIndex("date")
                                val readIdx = it.getColumnIndex("read")
                                val idIdx = it.getColumnIndex("_id")
                                while (it.moveToNext()) {
                                    messages.add(
                                        mapOf(
                                            "id" to if (idIdx >= 0) (it.getString(idIdx) ?: "") else "",
                                            "sender" to if (addressIdx >= 0) (it.getString(addressIdx) ?: "") else "",
                                            "body" to if (bodyIdx >= 0) (it.getString(bodyIdx) ?: "") else "",
                                            "date" to if (dateIdx >= 0) it.getLong(dateIdx) else 0L,
                                            "isRead" to (if (readIdx >= 0) it.getInt(readIdx) == 1 else false)
                                        )
                                    )
                                }
                            }
                            if (messages.isEmpty()) {
                                val notifs = InboxNotificationListenerService.getRecentSms()
                                result.success(notifs)
                            } else {
                                result.success(messages)
                            }
                        } catch (e: Exception) {
                            val fallback = InboxNotificationListenerService.getRecentSms()
                            result.success(fallback)
                        }
                    }

                    "getEmailNotifications" -> {
                        result.success(InboxNotificationListenerService.getRecentEmails())
                    }

                    "isNotificationListenerEnabled" -> {
                        val flat = Settings.Secure.getString(contentResolver, "enabled_notification_listeners")
                        val enabled = flat != null && flat.contains(packageName)
                        result.success(enabled)
                    }

                    "openNotificationListenerSettings" -> {
                        val intent = Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(true)
                    }

                    "openOverlaySettings" -> {
                        val intent = Intent(
                            Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                            Uri.parse("package:$packageName")
                        ).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(true)
                    }

                    "openBatteryOptimizationSettings" -> {
                        val intent = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(true)
                    }

                    "getScreenSize" -> {
                        val metrics = resources.displayMetrics
                        result.success(
                            mapOf(
                                "width" to metrics.widthPixels,
                                "height" to metrics.heightPixels
                            )
                        )
                    }

                    "dumpScreen" -> {
                        if (service == null) {
                            result.error(
                                "SERVICE_OFF",
                                "PrivateAgent accessibility service is not enabled",
                                null
                            )
                        } else {
                            try {
                                result.success(service.dumpScreen())
                            } catch (e: Exception) {
                                result.error("DUMP_FAILED", e.message, null)
                            }
                        }
                    }

                    "takeScreenshot" -> {
                        if (service == null) {
                            result.error(
                                "SERVICE_OFF",
                                "PrivateAgent accessibility service is not enabled",
                                null
                            )
                        } else {
                            service.takeScreenshotBase64(result)
                        }
                    }

                    "clickAt" -> {
                        val x = (call.argument<Number>("x") ?: 0).toFloat()
                        val y = (call.argument<Number>("y") ?: 0).toFloat()
                        if (service == null) {
                            result.error("SERVICE_OFF", "Accessibility service is not enabled", null)
                        } else {
                            service.clickAt(x, y, result)
                        }
                    }

                    "swipe" -> {
                        val sx = (call.argument<Number>("startX") ?: 0).toFloat()
                        val sy = (call.argument<Number>("startY") ?: 0).toFloat()
                        val ex = (call.argument<Number>("endX") ?: 0).toFloat()
                        val ey = (call.argument<Number>("endY") ?: 0).toFloat()
                        val duration = (call.argument<Number>("durationMs") ?: 350).toLong()
                        if (service == null) {
                            result.error("SERVICE_OFF", "Accessibility service is not enabled", null)
                        } else {
                            service.swipe(sx, sy, ex, ey, duration, result)
                        }
                    }

                    "scroll" -> {
                        val direction = call.argument<String>("direction") ?: "down"
                        if (service == null) {
                            result.error("SERVICE_OFF", "Accessibility service is not enabled", null)
                        } else {
                            service.scroll(direction, result)
                        }
                    }

                    "typeText" -> {
                        val text = call.argument<String>("text") ?: ""
                        if (service == null) {
                            result.error("SERVICE_OFF", "Accessibility service is not enabled", null)
                        } else {
                            result.success(service.typeText(text))
                        }
                    }

                    "pasteText" -> {
                        val service = AgentAccessibilityService.instance
                        if (service == null) {
                            result.error("SERVICE_OFF", "Accessibility service is not enabled", null)
                        } else {
                            result.success(service.pasteIntoFocused())
                        }
                    }

                    "pressKey" -> {
                        val key = call.argument<String>("key") ?: ""
                        if (service == null) {
                            result.error("SERVICE_OFF", "Accessibility service is not enabled", null)
                        } else {
                            result.success(service.pressKey(key))
                        }
                    }

                    "getBatteryStatus" -> {
                        try {
                            val bm = getSystemService(android.content.Context.BATTERY_SERVICE) as? android.os.BatteryManager
                            val level = bm?.getIntProperty(android.os.BatteryManager.BATTERY_PROPERTY_CAPACITY) ?: -1
                            val isCharging = if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.M) {
                                bm?.isCharging ?: false
                            } else {
                                false
                            }
                            result.success(mapOf("level" to level, "isCharging" to isCharging))
                        } catch (e: Exception) {
                            result.success(mapOf("level" to -1, "isCharging" to false))
                        }
                    }

                    "setTorch" -> {
                        val enable = call.argument<Boolean>("enable") ?: false
                        try {
                            if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.M) {
                                val cm = getSystemService(android.content.Context.CAMERA_SERVICE) as? android.hardware.camera2.CameraManager
                                val cameraId = cm?.cameraIdList?.firstOrNull()
                                if (cameraId != null) {
                                    cm.setTorchMode(cameraId, enable)
                                    result.success(true)
                                } else {
                                    result.success(false)
                                }
                            } else {
                                result.success(false)
                            }
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }

                    "playAudioFile" -> {
                        val path = call.argument<String>("path")
                        if (path.isNullOrEmpty()) {
                            result.error("INVALID_PATH", "Audio file path is empty", null)
                            return@setMethodCallHandler
                        }
                        try {
                            playResult?.success(false)
                            playResult = result

                            mediaPlayer?.let {
                                if (it.isPlaying) it.stop()
                                it.release()
                            }
                            mediaPlayer = android.media.MediaPlayer().apply {
                                setDataSource(path)
                                setOnPreparedListener { start() }
                                setOnCompletionListener {
                                    release()
                                    mediaPlayer = null
                                    playResult?.success(true)
                                    playResult = null
                                }
                                setOnErrorListener { _, what, extra ->
                                    release()
                                    mediaPlayer = null
                                    playResult?.error("PLAY_ERROR", "MediaPlayer error $what extra $extra", null)
                                    playResult = null
                                    true
                                }
                                prepareAsync()
                            }
                        } catch (e: Exception) {
                            playResult = null
                            result.error("PLAY_FAILED", e.message, null)
                        }
                    }

                    "stopAudio" -> {
                        try {
                            mediaPlayer?.let {
                                if (it.isPlaying) it.stop()
                                it.release()
                            }
                            mediaPlayer = null
                            playResult?.success(false)
                            playResult = null
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }

                    // ---------------------------------------------------------
                    // Jarvis Eye Optical Scanner (Camera Capture)
                    // ---------------------------------------------------------
                    "captureCameraPhoto" -> {
                        try {
                            val photoDir = File(cacheDir, "camera_snapshots").apply { mkdirs() }
                            val photoFile = File(photoDir, "jarvis_eye_${System.currentTimeMillis()}.jpg")
                            currentPhotoPath = photoFile.absolutePath
                            val photoUri = FileProvider.getUriForFile(
                                this,
                                "$packageName.fileprovider",
                                photoFile
                            )
                            val takePictureIntent = Intent(MediaStore.ACTION_IMAGE_CAPTURE).apply {
                                putExtra(MediaStore.EXTRA_OUTPUT, photoUri)
                                addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                            }
                            pendingCameraResult = result
                            startActivityForResult(takePictureIntent, cameraRequestCode)
                        } catch (e: Exception) {
                            pendingCameraResult = null
                            result.error("CAMERA_LAUNCH_FAILED", e.message, null)
                        }
                    }

                    // ---------------------------------------------------------
                    // Autonomous Macro Recorder (Hermes Self-Creating Skills)
                    // ---------------------------------------------------------
                    "startMacroRecording" -> {
                        val s = AgentAccessibilityService.instance
                        if (s == null) {
                            result.error("SERVICE_OFF", "Accessibility service is not enabled", null)
                        } else {
                            s.startMacroRecording()
                            result.success(true)
                        }
                    }

                    "stopMacroRecording" -> {
                        val s = AgentAccessibilityService.instance
                        if (s == null) {
                            result.error("SERVICE_OFF", "Accessibility service is not enabled", null)
                        } else {
                            val events = s.stopMacroRecording()
                            result.success(events)
                        }
                    }

                    "isMacroRecording" -> {
                        val s = AgentAccessibilityService.instance
                        result.success(s?.getMacroRecordingStatus() ?: false)
                    }

                    // ---------------------------------------------------------
                    // 1. Direct Running System Specs Diagnostics (RAM, ROM, Battery, OS)
                    // ---------------------------------------------------------
                    "getSystemDiagnostics" -> {
                        try {
                            val actManager = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
                            val memInfo = ActivityManager.MemoryInfo()
                            actManager.getMemoryInfo(memInfo)
                            val totalRamMb = (memInfo.totalMem / (1024 * 1024)).toInt()
                            val availRamMb = (memInfo.availMem / (1024 * 1024)).toInt()
                            val usedRamMb = totalRamMb - availRamMb

                            val statFs = StatFs(Environment.getDataDirectory().path)
                            val totalRomGb = (statFs.totalBytes.toDouble() / (1024 * 1024 * 1024)).roundToInt()
                            val freeRomGb = (statFs.availableBytes.toDouble() / (1024 * 1024 * 1024)).roundToInt()
                            val usedRomGb = totalRomGb - freeRomGb

                            val bm = getSystemService(Context.BATTERY_SERVICE) as? BatteryManager
                            val batteryLevel = bm?.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY) ?: -1
                            val isCharging = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) bm?.isCharging ?: false else false

                            val batteryIntent = registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
                            val rawTemp = batteryIntent?.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, 0) ?: 0
                            val batteryTempC = rawTemp / 10.0

                            result.success(mapOf(
                                "androidVersion" to "Android ${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT})",
                                "manufacturer" to Build.MANUFACTURER,
                                "model" to Build.MODEL,
                                "device" to Build.DEVICE,
                                "totalRamMb" to totalRamMb,
                                "availRamMb" to availRamMb,
                                "usedRamMb" to usedRamMb,
                                "totalRomGb" to totalRomGb,
                                "freeRomGb" to freeRomGb,
                                "usedRomGb" to usedRomGb,
                                "batteryLevel" to batteryLevel,
                                "isCharging" to isCharging,
                                "batteryTempC" to batteryTempC
                            ))
                        } catch (e: Exception) {
                            result.error("DIAGNOSTICS_FAILED", e.message, null)
                        }
                    }

                    // ---------------------------------------------------------
                    // 2. Direct Top Installed Apps Tool
                    // ---------------------------------------------------------
                    "getInstalledApps" -> {
                        try {
                            val pm = packageManager
                            val intent = Intent(Intent.ACTION_MAIN, null).apply {
                                addCategory(Intent.CATEGORY_LAUNCHER)
                            }
                            val resolveInfos = pm.queryIntentActivities(intent, 0)
                            val apps = resolveInfos.map { ri ->
                                val appName = ri.loadLabel(pm).toString()
                                val pkgName = ri.activityInfo.packageName
                                mapOf(
                                    "name" to appName,
                                    "packageName" to pkgName
                                )
                            }.distinctBy { it["packageName"] }.sortedBy { (it["name"] ?: "").lowercase() }

                            val limit = (call.argument<Number>("limit") ?: 10).toInt()
                            result.success(apps.take(limit))
                        } catch (e: Exception) {
                            result.error("APPS_FAILED", e.message, null)
                        }
                    }

                    // ---------------------------------------------------------
                    // 3. Most Used Apps & Screen Time Tool
                    // ---------------------------------------------------------
                    "getAppUsageStats" -> {
                        try {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP) {
                                val usm = getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
                                val cal = Calendar.getInstance()
                                val endTime = cal.timeInMillis
                                cal.set(Calendar.HOUR_OF_DAY, 0)
                                cal.set(Calendar.MINUTE, 0)
                                cal.set(Calendar.SECOND, 0)
                                val startTime = cal.timeInMillis

                                val stats = usm.queryUsageStats(UsageStatsManager.INTERVAL_DAILY, startTime, endTime)
                                if (stats.isNullOrEmpty()) {
                                    result.success(emptyList<Map<String, Any>>())
                                    return@setMethodCallHandler
                                }

                                val pm = packageManager
                                val list = stats.filter { it.totalTimeInForeground > 60000L }
                                    .sortedByDescending { it.totalTimeInForeground }
                                    .take(10)
                                    .map { stat ->
                                        val appName = try {
                                            val appInfo = pm.getApplicationInfo(stat.packageName, 0)
                                            pm.getApplicationLabel(appInfo).toString()
                                        } catch (_: Exception) {
                                            stat.packageName
                                        }
                                        val minutes = stat.totalTimeInForeground / (1000 * 60)
                                        val hours = minutes / 60
                                        val remMin = minutes % 60
                                        val formatted = if (hours > 0) "${hours}h ${remMin}m" else "${remMin}m"
                                        mapOf(
                                            "name" to appName,
                                            "packageName" to stat.packageName,
                                            "minutes" to minutes,
                                            "formatted" to formatted
                                        )
                                    }
                                result.success(list)
                            } else {
                                result.success(emptyList<Map<String, Any>>())
                            }
                        } catch (e: Exception) {
                            result.error("USAGE_STATS_FAILED", e.message, null)
                        }
                    }

                    "hasUsageStatsPermission" -> {
                        val appOps = getSystemService(Context.APP_OPS_SERVICE) as AppOpsManager
                        val mode = appOps.checkOpNoThrow(
                            AppOpsManager.OPSTR_GET_USAGE_STATS,
                            Process.myUid(),
                            packageName
                        )
                        result.success(mode == AppOpsManager.MODE_ALLOWED)
                    }

                    "openUsageStatsSettings" -> {
                        startActivity(Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                        result.success(true)
                    }

                    // ---------------------------------------------------------
                    // 4. Direct Phone Storage CRUD File Tool
                    // ---------------------------------------------------------
                    "manageStorageFile" -> {
                        val action = (call.argument<String>("action") ?: "read").lowercase()
                        val folderName = call.argument<String>("folder") ?: "Download"
                        val fileName = call.argument<String>("fileName") ?: ""
                        val content = call.argument<String>("content") ?: ""
                        val append = call.argument<Boolean>("append") ?: false

                        try {
                            val targetDir = getTargetFolder(folderName)
                            when (action) {
                                "create", "write" -> {
                                    if (fileName.isEmpty()) {
                                        result.error("INVALID_FILE", "File name cannot be empty", null)
                                        return@setMethodCallHandler
                                    }
                                    val file = File(targetDir, fileName)
                                    if (append && file.exists()) {
                                        file.appendText(content)
                                    } else {
                                        file.writeText(content)
                                    }
                                    val uri = Uri.fromFile(file)
                                    sendBroadcast(Intent(Intent.ACTION_MEDIA_SCANNER_SCAN_FILE, uri))
                                    result.success(mapOf(
                                        "success" to true,
                                        "path" to file.absolutePath,
                                        "size" to file.length(),
                                        "message" to "File $fileName successfully written to $folderName."
                                    ))
                                }
                                "read" -> {
                                    val file = File(targetDir, fileName)
                                    if (!file.exists()) {
                                        result.error("NOT_FOUND", "File $fileName not found in $folderName", null)
                                        return@setMethodCallHandler
                                    }
                                    val text = file.readText()
                                    result.success(mapOf(
                                        "success" to true,
                                        "content" to text,
                                        "path" to file.absolutePath,
                                        "size" to file.length()
                                    ))
                                }
                                "list" -> {
                                    val files = targetDir.listFiles()?.map { f ->
                                        mapOf(
                                            "name" to f.name,
                                            "path" to f.absolutePath,
                                            "isDirectory" to f.isDirectory,
                                            "size" to f.length(),
                                            "lastModified" to f.lastModified()
                                        )
                                    } ?: emptyList<Map<String, Any>>()
                                    result.success(mapOf(
                                        "success" to true,
                                        "folder" to targetDir.absolutePath,
                                        "files" to files
                                    ))
                                }
                                "delete" -> {
                                    val file = File(targetDir, fileName)
                                    val deleted = if (file.exists()) file.delete() else false
                                    result.success(mapOf(
                                        "success" to deleted,
                                        "message" to if (deleted) "File $fileName deleted." else "File $fileName could not be deleted."
                                    ))
                                }
                                else -> result.error("UNKNOWN_ACTION", "Action $action not recognized", null)
                            }
                        } catch (e: Exception) {
                            result.error("STORAGE_ERROR", e.message, null)
                        }
                    }

                    // ---------------------------------------------------------
                    // 5. Tactical Sentry Mode Anti-Theft Watchdog
                    // ---------------------------------------------------------
                    "saveImageToGallery" -> {
                        try {
                            val b64 = call.argument<String>("base64") ?: ""
                            val name = call.argument<String>("name")
                                ?: "jarvis_image_${System.currentTimeMillis()}.jpg"
                            val folder = call.argument<String>("folder")
                                ?: "Pictures/JARVIS AI"
                            if (b64.isEmpty()) {
                                result.error("EMPTY_IMAGE", "No image data received.", null)
                            } else {
                                val bytes = Base64.decode(b64, Base64.DEFAULT)
                                result.success(saveSentryImageToGallery(bytes, name, folder))
                            }
                        } catch (e: Exception) {
                            result.error("GALLERY_SAVE_FAILED", e.message, null)
                        }
                    }

                    "startSentryMode" -> {
                        try {
                            if (sensorManager == null) {
                                sensorManager = getSystemService(Context.SENSOR_SERVICE) as SensorManager
                                accelerometer = sensorManager?.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)
                            }
                            isSentryArmed = true
                            lastAccelMagnitude = 0f
                            sentryLastTriggerTime = 0L
                            sensorManager?.registerListener(sentrySensorListener, accelerometer, SensorManager.SENSOR_DELAY_NORMAL)
                            result.success(true)
                        } catch (e: Exception) {
                            isSentryArmed = false
                            result.error("SENTRY_FAILED", e.message, null)
                        }
                    }

                    "stopSentryMode" -> {
                        isSentryArmed = false
                        try {
                            sensorManager?.unregisterListener(sentrySensorListener)
                        } catch (_: Exception) {}
                        android.util.Log.i("SENTRY_WATCHDOG", "Sentry mode stopped and sensor listener detached.")
                        result.success(true)
                    }

                    "isSentryArmed" -> {
                        result.success(isSentryArmed)
                    }

                    // ---------------------------------------------------------
                    // 6. Iron Man Zero-Touch Air Gestures
                    // ---------------------------------------------------------
                    "startAirGestures" -> {
                        try {
                            if (sensorManager == null) {
                                sensorManager = getSystemService(Context.SENSOR_SERVICE) as SensorManager
                            }
                            proximitySensor = sensorManager?.getDefaultSensor(Sensor.TYPE_PROXIMITY)
                            if (proximitySensor == null) {
                                result.success(false)
                            } else {
                                isAirGesturesArmed = true
                                proximityNearTime = 0L
                                lastWaveTime = 0L
                                sensorManager?.registerListener(airGestureListener, proximitySensor, SensorManager.SENSOR_DELAY_UI)
                                result.success(true)
                            }
                        } catch (e: Exception) {
                            isAirGesturesArmed = false
                            result.error("AIR_GESTURE_ERROR", e.message, null)
                        }
                    }

                    "stopAirGestures" -> {
                        isAirGesturesArmed = false
                        try {
                            sensorManager?.unregisterListener(airGestureListener)
                        } catch (_: Exception) {}
                        result.success(true)
                    }

                    "isAirGesturesArmed" -> {
                        result.success(isAirGesturesArmed)
                    }

                    // ---------------------------------------------------------
                    // 7. Arc Reactor Charging Telemetry
                    // ---------------------------------------------------------
                    "getChargingTelemetry" -> {
                        try {
                            val data = getBatteryTelemetryDetails()
                            result.success(data)
                        } catch (e: Exception) {
                            result.error("BATTERY_ERROR", e.message, null)
                        }
                    }

                    // ---------------------------------------------------------
                    // 8. Network Subnet ARP Table Scanner
                    // ---------------------------------------------------------
                    "getNetworkArpTable" -> {
                        try {
                            val arpList = mutableListOf<Map<String, String>>()
                            val file = File("/proc/net/arp")
                            if (file.exists() && file.canRead()) {
                                file.forEachLine { line ->
                                    val parts = line.trim().split("\\s+".toRegex())
                                    if (parts.size >= 4 && parts[0] != "IP" && parts[3] != "00:00:00:00:00:00") {
                                        arpList.add(mapOf(
                                            "ip" to parts[0],
                                            "mac" to parts[3],
                                            "device" to (if (parts.size > 5) parts[5] else "wlan0")
                                        ))
                                    }
                                }
                            }
                            result.success(arpList)
                        } catch (e: Exception) {
                            result.success(emptyList<Map<String, String>>())
                        }
                    }

                    // ---------------------------------------------------------
                    // 9. JARVIS PHONE ATLAS — settings, device, app and network
                    // ---------------------------------------------------------
                    "openSettingsPage" -> {
                        val page = call.argument<String>("page") ?: "root"
                        val action = when (page) {
                            "wifi" -> Settings.ACTION_WIFI_SETTINGS
                            "bluetooth" -> Settings.ACTION_BLUETOOTH_SETTINGS
                            "mobile_data" -> Settings.ACTION_DATA_ROAMING_SETTINGS
                            "data_usage" -> Settings.ACTION_DATA_USAGE_SETTINGS
                            "hotspot" -> "android.settings.TETHER_SETTINGS"
                            "vpn" -> Settings.ACTION_VPN_SETTINGS
                            "airplane" -> Settings.ACTION_AIRPLANE_MODE_SETTINGS
                            "display" -> Settings.ACTION_DISPLAY_SETTINGS
                            "screen_timeout" -> Settings.ACTION_DISPLAY_SETTINGS
                            "font_size" -> Settings.ACTION_DISPLAY_SETTINGS
                            "auto_rotate" -> Settings.ACTION_DISPLAY_SETTINGS
                            "sound" -> Settings.ACTION_SOUND_SETTINGS
                            "do_not_disturb" -> "android.settings.ZEN_MODE_SETTINGS"
                            "notifications" -> "android.settings.NOTIFICATION_SETTINGS"
                            "app_notifications" -> "android.settings.NOTIFICATION_SETTINGS"
                            "battery" -> "android.intent.action.POWER_USAGE_SUMMARY"
                            "battery_saver" -> Settings.ACTION_BATTERY_SAVER_SETTINGS
                            "storage" -> Settings.ACTION_INTERNAL_STORAGE_SETTINGS
                            "apps" -> Settings.ACTION_APPLICATION_SETTINGS
                            "default_apps" -> Settings.ACTION_MANAGE_DEFAULT_APPS_SETTINGS
                            "usage_access" -> Settings.ACTION_USAGE_ACCESS_SETTINGS
                            "location" -> Settings.ACTION_LOCATION_SOURCE_SETTINGS
                            "privacy" -> "android.settings.PRIVACY_SETTINGS"
                            "permissions" -> "android.settings.PRIVACY_SETTINGS"
                            "security" -> Settings.ACTION_SECURITY_SETTINGS
                            "device_admin" -> "android.settings.DEVICE_ADMIN_SETTINGS"
                            "unknown_sources" -> "android.settings.MANAGE_UNKNOWN_APP_SOURCES"
                            "accessibility" -> Settings.ACTION_ACCESSIBILITY_SETTINGS
                            "captioning" -> Settings.ACTION_CAPTIONING_SETTINGS
                            "overlay" -> Settings.ACTION_MANAGE_OVERLAY_PERMISSION
                            "notification_listener" -> Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS
                            "battery_optimization" -> Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS
                            "language" -> Settings.ACTION_LOCALE_SETTINGS
                            "keyboard" -> Settings.ACTION_INPUT_METHOD_SETTINGS
                            "date_time" -> Settings.ACTION_DATE_SETTINGS
                            "accounts" -> Settings.ACTION_SYNC_SETTINGS
                            "system_update" -> "android.settings.SYSTEM_UPDATE_SETTINGS"
                            "developer" -> Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS
                            "cast" -> "android.settings.CAST_SETTINGS"
                            "nfc" -> Settings.ACTION_NFC_SETTINGS
                            "print" -> Settings.ACTION_PRINT_SETTINGS
                            else -> Settings.ACTION_SETTINGS
                        }
                        try {
                            val intent = Intent(action).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                if (page == "overlay" || page == "unknown_sources") {
                                    data = Uri.parse("package:$packageName")
                                }
                            }
                            startActivity(intent)
                            result.success(true)
                        } catch (e: Exception) {
                            try {
                                startActivity(
                                    Intent(Settings.ACTION_SETTINGS)
                                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                )
                                result.success(true)
                            } catch (e2: Exception) {
                                result.success(false)
                            }
                        }
                    }

                    "openPackageSettings" -> {
                        val pkg = call.argument<String>("package") ?: packageName
                        try {
                            val intent = Intent(
                                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                Uri.fromParts("package", pkg, null)
                            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            startActivity(intent)
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }

                    "getForegroundPackage" -> {
                        try {
                            result.success(
                                AgentAccessibilityService.instance
                                    ?.rootInActiveWindow?.packageName?.toString()
                            )
                        } catch (e: Exception) {
                            result.success(null)
                        }
                    }

                    "getLastKnownLocation" -> {
                        try {
                            val lm = getSystemService(Context.LOCATION_SERVICE)
                                as android.location.LocationManager
                            var best: android.location.Location? = null
                            for (provider in listOf(
                                android.location.LocationManager.GPS_PROVIDER,
                                android.location.LocationManager.NETWORK_PROVIDER,
                                android.location.LocationManager.PASSIVE_PROVIDER
                            )) {
                                val loc = try {
                                    lm.getLastKnownLocation(provider)
                                } catch (e: SecurityException) {
                                    null
                                }
                                if (loc != null && (best == null || loc.time > best.time)) {
                                    best = loc
                                }
                            }
                            if (best == null) {
                                result.success(null)
                            } else {
                                result.success(mapOf(
                                    "lat" to best.latitude,
                                    "lon" to best.longitude,
                                    "accuracy" to best.accuracy.toDouble(),
                                    "ageMs" to (System.currentTimeMillis() - best.time)
                                ))
                            }
                        } catch (e: Exception) {
                            result.success(null)
                        }
                    }

                    "getDeviceProfile" -> {
                        try {
                            val metrics = resources.displayMetrics
                            val bm = getSystemService(Context.BATTERY_SERVICE)
                                as? android.os.BatteryManager
                            val am = getSystemService(Context.ACTIVITY_SERVICE)
                                as android.app.ActivityManager
                            val memory = android.app.ActivityManager.MemoryInfo()
                            am.getMemoryInfo(memory)
                            val stat = android.os.StatFs(filesDir.path)
                            val cm = getSystemService(Context.CONNECTIVITY_SERVICE)
                                as android.net.ConnectivityManager
                            val caps = cm.activeNetwork?.let {
                                cm.getNetworkCapabilities(it)
                            }
                            val sensors = try {
                                (getSystemService(Context.SENSOR_SERVICE)
                                    as android.hardware.SensorManager)
                                    .getSensorList(android.hardware.Sensor.TYPE_ALL).size
                            } catch (e: Exception) { 0 }
                            val bluetoothOn = try {
                                (getSystemService(Context.BLUETOOTH_SERVICE)
                                    as android.bluetooth.BluetoothManager)
                                    .adapter?.isEnabled ?: false
                            } catch (e: Exception) { false }
                            val nfcOn = try {
                                android.nfc.NfcAdapter.getDefaultAdapter(this)
                                    ?.isEnabled ?: false
                            } catch (e: Exception) { false }
                            result.success(mapOf(
                                "manufacturer" to android.os.Build.MANUFACTURER,
                                "model" to android.os.Build.MODEL,
                                "brand" to android.os.Build.BRAND,
                                "device" to android.os.Build.DEVICE,
                                "androidVersion" to android.os.Build.VERSION.RELEASE,
                                "sdkInt" to android.os.Build.VERSION.SDK_INT,
                                "cpuCores" to Runtime.getRuntime().availableProcessors(),
                                "cpuAbi" to android.os.Build.SUPPORTED_ABIS.firstOrNull().orEmpty(),
                                "totalRamMb" to (memory.totalMem / (1024 * 1024)).toInt(),
                                "availRamMb" to (memory.availMem / (1024 * 1024)).toInt(),
                                "totalStorageGb" to String.format(
                                    java.util.Locale.US, "%.1f",
                                    stat.totalBytes / (1024.0 * 1024.0 * 1024.0)
                                ),
                                "freeStorageGb" to String.format(
                                    java.util.Locale.US, "%.1f",
                                    stat.availableBytes / (1024.0 * 1024.0 * 1024.0)
                                ),
                                "screenWidth" to metrics.widthPixels,
                                "screenHeight" to metrics.heightPixels,
                                "densityDpi" to metrics.densityDpi,
                                "batteryPercent" to (bm?.getIntProperty(
                                    android.os.BatteryManager.BATTERY_PROPERTY_CAPACITY
                                ) ?: -1),
                                "charging" to (bm?.isCharging ?: false),
                                "wifi" to (caps?.hasTransport(
                                    android.net.NetworkCapabilities.TRANSPORT_WIFI
                                ) == true),
                                "mobileData" to (caps?.hasTransport(
                                    android.net.NetworkCapabilities.TRANSPORT_CELLULAR
                                ) == true),
                                "bluetooth" to bluetoothOn,
                                "nfc" to nfcOn,
                                "sensors" to sensors,
                                "appsCount" to packageManager.getInstalledPackages(0).size,
                                "scannedAt" to System.currentTimeMillis()
                            ))
                        } catch (e: Exception) {
                            result.error("PROFILE_FAILED", e.message, null)
                        }
                    }

                    "getInstalledPackages" -> {
                        try {
                            val pm = packageManager
                            val apps = pm.getInstalledPackages(0).mapNotNull { info ->
                                val appInfo = info.applicationInfo ?: return@mapNotNull null
                                val label = try {
                                    appInfo.loadLabel(pm).toString()
                                } catch (e: Exception) { info.packageName }
                                mapOf(
                                    "package" to info.packageName,
                                    "label" to label,
                                    "version" to (info.versionName ?: ""),
                                    "versionCode" to (if (android.os.Build.VERSION.SDK_INT >= 28)
                                        info.longVersionCode else info.versionCode.toLong()),
                                    "system" to ((appInfo.flags and
                                        android.content.pm.ApplicationInfo.FLAG_SYSTEM) != 0),
                                    "installedAt" to info.firstInstallTime,
                                    "updatedAt" to info.lastUpdateTime,
                                    "targetSdk" to appInfo.targetSdkVersion
                                )
                            }.sortedBy { (it["label"] as String).lowercase() }
                            result.success(apps)
                        } catch (e: Exception) {
                            result.success(emptyList<Map<String, Any>>())
                        }
                    }

                    "getNetworkProfile" -> {
                        try {
                            val cm = getSystemService(Context.CONNECTIVITY_SERVICE)
                                as android.net.ConnectivityManager
                            val active = cm.activeNetwork
                            val caps = active?.let { cm.getNetworkCapabilities(it) }
                            val link = active?.let { cm.getLinkProperties(it) }
                            val proxy = try {
                                val p = cm.defaultProxy
                                val host = p?.host ?: ""
                                if (p == null || host.isEmpty()) ""
                                else "$host:${p.port}"
                            } catch (e: Exception) { "" }
                            val privateDns = try {
                                Settings.Global.getString(
                                    contentResolver, "private_dns_mode"
                                ) ?: "unknown"
                            } catch (e: Exception) { "unknown" }
                            val wifiManager = applicationContext
                                .getSystemService(Context.WIFI_SERVICE)
                                as? android.net.wifi.WifiManager
                            val wifiInfo = try { wifiManager?.connectionInfo } catch (e: Exception) { null }
                            result.success(mapOf(
                                "connected" to (active != null),
                                "wifi" to (caps?.hasTransport(
                                    android.net.NetworkCapabilities.TRANSPORT_WIFI
                                ) == true),
                                "cellular" to (caps?.hasTransport(
                                    android.net.NetworkCapabilities.TRANSPORT_CELLULAR
                                ) == true),
                                "vpn" to (caps?.hasTransport(
                                    android.net.NetworkCapabilities.TRANSPORT_VPN
                                ) == true),
                                "validated" to (caps?.hasCapability(
                                    android.net.NetworkCapabilities.NET_CAPABILITY_VALIDATED
                                ) == true),
                                "metered" to cm.isActiveNetworkMetered,
                                "proxy" to proxy,
                                "privateDns" to privateDns,
                                "ip" to (link?.linkAddresses
                                    ?.firstOrNull { it.address is java.net.Inet4Address }
                                    ?.address?.hostAddress ?: ""),
                                "dns" to (link?.dnsServers
                                    ?.joinToString(", ") { it.hostAddress ?: "" } ?: ""),
                                "linkSpeedMbps" to (wifiInfo?.linkSpeed ?: 0),
                                "rssi" to (wifiInfo?.rssi ?: 0),
                                "ssid" to (wifiInfo?.ssid
                                    ?.takeIf { it != "<unknown ssid>" } ?: "")
                            ))
                        } catch (e: Exception) {
                            result.success(emptyMap<String, Any>())
                        }
                    }

                    else -> result.notImplemented()
                }
            }
    }
}

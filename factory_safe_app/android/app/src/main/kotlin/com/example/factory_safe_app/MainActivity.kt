package com.example.factory_safe_app

import android.content.Context
import android.media.AudioManager
import android.media.ToneGenerator
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val channelName = "com.example.factory_safe_app/buzzer"
    private var toneGenerator: ToneGenerator? = null
    private val handler = Handler(Looper.getMainLooper())
    private var isBuzzing = false

    private val buzzRunnable = object : Runnable {
        override fun run() {
            if (!isBuzzing) return
            try {
                toneGenerator?.startTone(ToneGenerator.TONE_CDMA_EMERGENCY_RINGBACK, 450)
                triggerShortVibration()
            } catch (_: Exception) {
            }
            handler.postDelayed(this, 650)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "startBuzzer" -> {
                        startBuzzer()
                        result.success(true)
                    }
                    "stopBuzzer" -> {
                        stopBuzzer()
                        result.success(true)
                    }
                    "playChime" -> {
                        playChime()
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun playChime() {
        try {
            if (toneGenerator == null) {
                toneGenerator = ToneGenerator(AudioManager.STREAM_ALARM, 100)
            }
            toneGenerator?.startTone(ToneGenerator.TONE_PROP_BEEP2, 250)
            triggerShortVibration()
        } catch (_: Exception) {
        }
    }

    private fun startBuzzer() {
        if (isBuzzing) return
        isBuzzing = true
        try {
            if (toneGenerator == null) {
                toneGenerator = ToneGenerator(AudioManager.STREAM_ALARM, 100)
            }
        } catch (_: Exception) {
        }
        handler.removeCallbacks(buzzRunnable)
        handler.post(buzzRunnable)
    }

    private fun stopBuzzer() {
        isBuzzing = false
        handler.removeCallbacks(buzzRunnable)
        try {
            toneGenerator?.stopTone()
        } catch (_: Exception) {
        }
        try {
            getVibrator()?.cancel()
        } catch (_: Exception) {
        }
    }

    private fun getVibrator(): Vibrator? {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            val vm = getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as? VibratorManager
            vm?.defaultVibrator
        } else {
            @Suppress("DEPRECATION")
            getSystemService(Context.VIBRATOR_SERVICE) as? Vibrator
        }
    }

    private fun triggerShortVibration() {
        val vibrator = getVibrator() ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            vibrator.vibrate(VibrationEffect.createOneShot(350, VibrationEffect.DEFAULT_AMPLITUDE))
        } else {
            @Suppress("DEPRECATION")
            vibrator.vibrate(350)
        }
    }

    override fun onDestroy() {
        stopBuzzer()
        try {
            toneGenerator?.release()
            toneGenerator = null
        } catch (_: Exception) {
        }
        super.onDestroy()
    }
}

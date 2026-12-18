package com.gegerardo.mobir3_viewer

import android.hardware.display.DisplayManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsController
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var usbHost: Mobir3UsbHost? = null
    private var captureHost: Mobir3CaptureHost? = null
    private var videoHost: Mobir3VideoHost? = null
    private var rotationEvents: EventChannel? = null
    private var viewfinder: MethodChannel? = null
    private var rotationSink: EventChannel.EventSink? = null
    private val displays by lazy { getSystemService(DISPLAY_SERVICE) as DisplayManager }
    private val rotationListener = object : DisplayManager.DisplayListener {
        override fun onDisplayAdded(displayId: Int) = Unit
        override fun onDisplayRemoved(displayId: Int) = Unit
        override fun onDisplayChanged(displayId: Int) = emitRotation()
    }

    @Suppress("DEPRECATION")
    private fun emitRotation() {
        rotationSink?.success(window.decorView.display?.rotation ?: windowManager.defaultDisplay.rotation)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        usbHost = Mobir3UsbHost(this, messenger)
        captureHost = Mobir3CaptureHost(applicationContext, messenger)
        videoHost = Mobir3VideoHost(applicationContext, messenger)
        rotationEvents = EventChannel(messenger, "mobir3_usb/display_rotation").also { channel ->
            channel.setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                    rotationSink = events
                    displays.registerDisplayListener(rotationListener, Handler(Looper.getMainLooper()))
                    emitRotation()
                }

                override fun onCancel(arguments: Any?) = stopRotationEvents()
            })
        }
        viewfinder = MethodChannel(messenger, "mobir3_usb/viewfinder").also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (call.method != "setImmersive") {
                    result.notImplemented()
                } else {
                    setViewfinderImmersive(call.arguments == true)
                    result.success(null)
                }
            }
        }
    }

    private fun stopRotationEvents() {
        if (rotationSink != null) displays.unregisterDisplayListener(rotationListener)
        rotationSink = null
    }

    override fun onStart() {
        super.onStart()
        videoHost?.setForeground(true)
    }

    override fun onStop() {
        videoHost?.setForeground(false)
        super.onStop()
    }

    @Suppress("DEPRECATION")
    private fun setViewfinderImmersive(enabled: Boolean) {
        // Edge-to-edge remains enabled; only the visibility of the bars changes.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            window.insetsController?.let { controller ->
                if (enabled) {
                    controller.systemBarsBehavior = WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
                    controller.hide(WindowInsets.Type.systemBars())
                } else {
                    controller.show(WindowInsets.Type.systemBars())
                }
            }
        } else {
            val bars = View.SYSTEM_UI_FLAG_FULLSCREEN or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION or View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
            val existing = window.decorView.systemUiVisibility
            window.decorView.systemUiVisibility = if (enabled) existing or bars else existing and bars.inv()
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        stopRotationEvents()
        rotationEvents?.setStreamHandler(null)
        viewfinder?.setMethodCallHandler(null)
        setViewfinderImmersive(false)
        usbHost?.dispose()
        usbHost = null
        captureHost?.dispose()
        captureHost = null
        videoHost?.dispose()
        videoHost = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}

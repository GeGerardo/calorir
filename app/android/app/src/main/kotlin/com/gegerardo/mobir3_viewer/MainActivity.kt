package com.gegerardo.mobir3_viewer

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var usbHost: Mobir3UsbHost? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        usbHost = Mobir3UsbHost(this, flutterEngine.dartExecutor.binaryMessenger)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        usbHost?.dispose()
        usbHost = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}

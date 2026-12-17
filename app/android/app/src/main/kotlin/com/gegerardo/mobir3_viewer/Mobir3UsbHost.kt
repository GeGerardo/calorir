package com.gegerardo.mobir3_viewer

import android.app.Activity
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbDeviceConnection
import android.hardware.usb.UsbManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.WindowManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.util.UUID

internal class Mobir3UsbHost(private val activity: Activity, messenger: BinaryMessenger) {
    private val usb = activity.getSystemService(Context.USB_SERVICE) as UsbManager
    private val channel = MethodChannel(messenger, "mobir3_usb/android_usb")
    private val handler = Handler(Looper.getMainLooper())
    private val permissionAction = "${activity.packageName}.USB_PERMISSION"
    private var pending: PermissionRequest? = null
    private var connection: UsbDeviceConnection? = null
    private var connectionId = 0

    private data class PermissionRequest(
        val device: UsbDevice,
        val result: MethodChannel.Result,
        val token: String,
        val intent: PendingIntent,
        val timeout: Runnable,
    )

    private val permissionReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            val request = pending ?: return
            if (intent.action != permissionAction || intent.getStringExtra("token") != request.token) {
                return
            }
            clearPermissionRequest()
            if (!usb.deviceList.values.contains(request.device)) {
                request.result.error("usb_detached", "MobIR 3.0 was unplugged", null)
            } else if (usb.hasPermission(request.device)) {
                open(request.device, request.result)
            } else {
                request.result.error("usb_permission", "USB permission denied", null)
            }
        }
    }

    init {
        val filter = IntentFilter(permissionAction)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            activity.registerReceiver(permissionReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            activity.registerReceiver(permissionReceiver, filter)
        }
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "openDevice" -> findCamera(result)
                "closeDevice" -> {
                    if (call.argument<Int>("id") == connectionId) close()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun findCamera(result: MethodChannel.Result) {
        if (pending != null) {
            result.error("usb_busy", "A USB permission request is already in progress", null)
            return
        }
        if (!activity.packageManager.hasSystemFeature(PackageManager.FEATURE_USB_HOST)) {
            result.error("usb_host", "This Android device does not support USB Host", null)
            return
        }
        val cameras = usb.deviceList.values.filter { it.vendorId == 0x0525 && it.productId == 0xA4A0 }
        when (cameras.size) {
            0 -> result.error("usb_not_found", "MobIR 3.0 (0525:A4A0) not found", null)
            1 -> {
                val camera = cameras.single()
                if (usb.hasPermission(camera)) open(camera, result) else requestPermission(camera, result)
            }
            else -> result.error("usb_multiple", "Connect only one MobIR 3.0 camera", null)
        }
    }

    private fun requestPermission(camera: UsbDevice, result: MethodChannel.Result) {
        val token = UUID.randomUUID().toString()
        val intent = Intent(permissionAction).setPackage(activity.packageName).putExtra("token", token)
        // Check hasPermission on the original device; no mutable result extras are needed.
        val callback = PendingIntent.getBroadcast(
            activity, 0, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_CANCEL_CURRENT,
        )
        val timeout = Runnable {
            clearPermissionRequest()
            result.error("usb_permission_timeout", "USB permission request timed out; try Connect again", null)
        }
        pending = PermissionRequest(camera, result, token, callback, timeout)
        handler.postDelayed(timeout, 60_000)
        try {
            usb.requestPermission(camera, callback)
        } catch (error: RuntimeException) {
            clearPermissionRequest()
            result.error("usb_permission", "Could not request USB permission: ${error.message}", null)
        }
    }

    private fun clearPermissionRequest() {
        val request = pending ?: return
        pending = null
        handler.removeCallbacks(request.timeout)
        request.intent.cancel()
    }

    private fun open(camera: UsbDevice, result: MethodChannel.Result) {
        close()
        try {
            val serial = try {
                camera.serialNumber
            } catch (_: SecurityException) {
                null
            }
            val opened = usb.openDevice(camera) ?: error("UsbManager could not open the camera")
            connection = opened
            val rawFd = opened.fileDescriptor
            check(rawFd >= 0) { "UsbManager returned an invalid file descriptor" }
            activity.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            result.success(mapOf("id" to ++connectionId, "fd" to rawFd, "serial" to serial))
        } catch (error: Exception) {
            close()
            result.error("usb_open", "Could not open MobIR 3.0: ${error.message}", null)
        }
    }

    private fun close() {
        connection?.close()
        connection = null
        activity.window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    }

    fun dispose() {
        val request = pending
        clearPermissionRequest()
        request?.result?.error("usb_closed", "USB permission request cancelled", null)
        close()
        channel.setMethodCallHandler(null)
        activity.unregisterReceiver(permissionReceiver)
    }
}

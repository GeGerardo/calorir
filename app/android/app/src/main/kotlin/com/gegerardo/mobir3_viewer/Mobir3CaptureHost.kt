package com.gegerardo.mobir3_viewer

import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.File

internal class Mobir3CaptureHost(private val context: Context, messenger: BinaryMessenger) {
    private val channel = MethodChannel(
        messenger, "mobir3_usb/capture", StandardMethodCodec.INSTANCE,
        messenger.makeBackgroundTaskQueue(),
    )

    init {
        channel.setMethodCallHandler { call, reply ->
            if (call.method != "savePhoto") {
                reply.notImplemented()
            } else {
                try {
                    val stem = requireNotNull(call.argument<String>("stem"))
                    require(stem.matches(Regex("mobir3_[0-9A-Za-z_]+")))
                    reply.success(savePhoto(
                        stem, requireNotNull(call.argument<ByteArray>("png")),
                        requireNotNull(call.argument<ByteArray>("npy")),
                    ))
                } catch (error: Exception) {
                    reply.error("photo_save", error.message ?: "Could not save the photo pair", null)
                }
            }
        }
    }

    private fun savePhoto(stem: String, png: ByteArray, npy: ByteArray): String {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            val folder = captureFolder(context, Environment.DIRECTORY_PICTURES)
            val files = listOf(File(folder, "$stem.npy") to npy, File(folder, "$stem.png") to png)
            val created = mutableListOf<File>()
            try {
                for ((file, bytes) in files) {
                    check(file.createNewFile()) { "Capture name already exists" }
                    created.add(file)
                    file.writeBytes(bytes)
                }
            } catch (error: Exception) {
                created.forEach { it.delete() }
                throw error
            }
            return "App storage: Pictures/MobIR3 (not in Gallery)"
        }

        val resolver = context.contentResolver
        val pending = mutableListOf<Uri>()
        try {
            val raw = createPendingCapture(context, MediaStore.Downloads.EXTERNAL_CONTENT_URI,
                "$stem.npy", "application/octet-stream", Environment.DIRECTORY_DOWNLOADS)
            pending.add(raw)
            val image = createPendingCapture(context, MediaStore.Images.Media.EXTERNAL_CONTENT_URI,
                "$stem.png", "image/png", Environment.DIRECTORY_PICTURES)
            pending.add(image)
            for ((uri, bytes) in listOf(raw to npy, image to png)) {
                checkNotNull(resolver.openOutputStream(uri)) { "Could not open capture file" }
                    .use { it.write(bytes) }
            }
            pending.forEach { publishCapture(context, it) }
        } catch (error: Exception) {
            pending.forEach { runCatching { resolver.delete(it, null, null) } }
            throw error
        }
        return "Pictures/MobIR3 and Download/MobIR3"
    }

    fun dispose() = channel.setMethodCallHandler(null)
}

internal fun captureFolder(context: Context, type: String): File {
    val root = checkNotNull(context.getExternalFilesDir(type)) { "Capture storage is unavailable" }
    return File(root, "MobIR3").also {
        check(it.mkdirs() || it.isDirectory) { "Could not create the capture folder" }
    }
}

@android.annotation.TargetApi(Build.VERSION_CODES.Q)
internal fun createPendingCapture(context: Context, collection: Uri, name: String, mime: String, folder: String): Uri {
    val resolver = context.contentResolver
    val values = ContentValues().apply {
        put(MediaStore.MediaColumns.DISPLAY_NAME, name)
        put(MediaStore.MediaColumns.MIME_TYPE, mime)
        put(MediaStore.MediaColumns.RELATIVE_PATH, "$folder/MobIR3")
        put(MediaStore.MediaColumns.IS_PENDING, 1)
    }
    val uri = checkNotNull(resolver.insert(collection, values)) { "Could not create $name" }
    try {
        val actualName = resolver.query(uri, arrayOf(MediaStore.MediaColumns.DISPLAY_NAME),
            null, null, null)?.use { if (it.moveToFirst()) it.getString(0) else null }
        check(actualName == name) { "Could not reserve the capture name $name" }
        return uri
    } catch (error: Exception) {
        runCatching { resolver.delete(uri, null, null) }
        throw error
    }
}

@android.annotation.TargetApi(Build.VERSION_CODES.Q)
internal fun publishCapture(context: Context, uri: Uri) {
    val values = ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }
    check(context.contentResolver.update(uri, values, null, null) == 1) { "Could not publish the capture" }
}

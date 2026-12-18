package com.gegerardo.mobir3_viewer

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Paint
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaFormat
import android.media.MediaMuxer
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.ParcelFileDescriptor
import android.provider.MediaStore
import android.view.Surface
import java.io.File
import java.nio.ByteBuffer
import java.util.concurrent.TimeUnit

/** Owned exclusively by the recording worker. */
internal class Mobir3VideoEncoder(
    private val context: Context,
    private val stem: String,
    private val width: Int,
    private val height: Int,
    private val turns: Int,
) {
    private var codec: MediaCodec? = null
    private var surface: Surface? = null
    private var muxer: MediaMuxer? = null
    private var descriptor: ParcelFileDescriptor? = null
    private var uri: Uri? = null
    private var temporaryFile: File? = null
    private var bitmap: Bitmap? = null
    private var scale = 0
    private var track = -1
    private var firstPtsUs: Long? = null
    private var lastPtsUs = -1L
    private val info = MediaCodec.BufferInfo()
    private val paint = Paint(Paint.FILTER_BITMAP_FLAG)

    fun start() {
        val (name, format) = selectEncoder()
        val encoder = MediaCodec.createByCodecName(name).also { codec = it }
        encoder.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        surface = encoder.createInputSurface()
        encoder.start()
        bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val pending = createPendingCapture(context, MediaStore.Video.Media.EXTERNAL_CONTENT_URI,
                "$stem.mp4", "video/mp4", Environment.DIRECTORY_MOVIES)
            uri = pending
            val fd = checkNotNull(context.contentResolver.openFileDescriptor(pending, "rw")) {
                "Could not open the recording file"
            }
            descriptor = fd
            muxer = MediaMuxer(fd.fileDescriptor, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        } else {
            val folder = captureFolder(context, Environment.DIRECTORY_MOVIES)
            val file = File.createTempFile("$stem-", ".part", folder)
            temporaryFile = file
            muxer = MediaMuxer(file.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        }
    }

    private fun selectEncoder(): Pair<String, MediaFormat> {
        val encoders = MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos.filter { info ->
            info.isEncoder && info.supportedTypes.any { it.equals(MediaFormat.MIMETYPE_VIDEO_AVC, true) }
        }
        val w = if (turns % 2 == 0) width else height
        val h = if (turns % 2 == 0) height else width
        // Preserve exact aspect ratio, including on codecs with 16-pixel alignment.
        val scales = if (width == 120) listOf(4, 8, 2) else listOf(3, 2, 4)
        for (factor in scales) {
            val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, w * factor, h * factor).apply {
                setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
                setInteger(MediaFormat.KEY_FRAME_RATE, 30)
                setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
                setInteger(MediaFormat.KEY_BIT_RATE, 4_000_000)
            }
            val encoder = encoders.firstOrNull {
                it.getCapabilitiesForType(MediaFormat.MIMETYPE_VIDEO_AVC).isFormatSupported(format)
            }
            if (encoder != null) {
                scale = factor
                return encoder.name to format
            }
        }
        error("No H.264 encoder supports this recording size and orientation")
    }

    fun writeFrame(rgba: ByteArray) {
        drain(0)
        val image = checkNotNull(bitmap)
        image.copyPixelsFromBuffer(ByteBuffer.wrap(rgba))
        val input = checkNotNull(surface)
        // Use the hardware producer; lockCanvas uses a CPU producer and isn't
        // supported by all encoder surfaces.
        val canvas = input.lockHardwareCanvas()
        try {
            canvas.drawColor(Color.BLACK)
            canvas.translate(canvas.width / 2f, canvas.height / 2f)
            canvas.rotate(turns * 90f)
            canvas.scale(scale.toFloat(), scale.toFloat())
            canvas.drawBitmap(image, -width / 2f, -height / 2f, paint)
        } finally {
            input.unlockCanvasAndPost(canvas)
        }
        drain(0)
    }

    private fun drain(waitUs: Long): Boolean {
        val encoder = checkNotNull(codec)
        val output = checkNotNull(muxer)
        while (true) {
            when (val index = encoder.dequeueOutputBuffer(info, waitUs)) {
                MediaCodec.INFO_TRY_AGAIN_LATER -> return false
                MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                    check(track < 0) { "The video encoder changed format mid-recording" }
                    track = output.addTrack(encoder.outputFormat)
                    output.start()
                }
                MediaCodec.INFO_OUTPUT_BUFFERS_CHANGED -> Unit
                else -> {
                    val eos = info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                    try {
                        if (info.size > 0 && info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0) {
                            val bytes = checkNotNull(encoder.getOutputBuffer(index))
                            val origin = firstPtsUs ?: info.presentationTimeUs.also { firstPtsUs = it }
                            info.presentationTimeUs = maxOf(info.presentationTimeUs - origin, lastPtsUs + 1)
                            output.writeSampleData(track, bytes, info)
                            lastPtsUs = info.presentationTimeUs
                        }
                    } finally {
                        encoder.releaseOutputBuffer(index, false)
                    }
                    if (eos) return true
                }
            }
        }
    }

    fun finish(): String {
        checkNotNull(codec).signalEndOfInputStream()
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
        while (!drain(10_000)) {
            check(System.nanoTime() < deadline) { "The video encoder did not finish in time" }
        }
        check(lastPtsUs >= 0) { "No video frames were recorded" }
        checkNotNull(muxer).stop()
        release()
        val pending = uri
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && pending != null) {
            publishCapture(context, pending)
            uri = null
            return "Movies/MobIR3"
        }
        val file = checkNotNull(temporaryFile)
        val destination = File(file.parentFile, "$stem.mp4")
        check(!destination.exists() && file.renameTo(destination)) { "Could not publish the recording" }
        temporaryFile = null
        return "App storage: Movies/MobIR3 (not in Gallery)"
    }

    fun discard() {
        release()
        uri?.let { runCatching { context.contentResolver.delete(it, null, null) } }
        temporaryFile?.delete()
    }

    private fun release() {
        runCatching { codec?.release() }
        codec = null
        runCatching { surface?.release() }
        surface = null
        runCatching { muxer?.release() }
        muxer = null
        runCatching { descriptor?.close() }
        descriptor = null
        bitmap?.recycle()
        bitmap = null
    }
}

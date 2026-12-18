package com.gegerardo.mobir3_viewer

import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.util.concurrent.Executors

internal class Mobir3VideoHost(private val context: Context, messenger: BinaryMessenger) {
    private val channel = MethodChannel(
        messenger, "mobir3_usb/video", StandardMethodCodec.INSTANCE,
        messenger.makeBackgroundTaskQueue(),
    )
    private val main = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val lock = Any()
    private var foreground = false
    private var closed = false
    private var active: Recording? = null
    private var last: Outcome? = null

    private class Recording(val id: String, val size: Int, val encoder: Mobir3VideoEncoder) {
        var busy = false
        var stopping = false
        val replies = mutableListOf<MethodChannel.Result>()
    }

    private data class Outcome(val id: String, val location: String?, val error: String?) {
        fun message() = mapOf("id" to id, "location" to location, "error" to error)
    }

    init {
        channel.setMethodCallHandler { call, reply ->
            try {
                val id = requireNotNull(call.argument<String>("id"))
                when (call.method) {
                    "start" -> start(id, requireNotNull(call.argument<Int>("width")),
                        requireNotNull(call.argument<Int>("height")),
                        requireNotNull(call.argument<Int>("turns")), reply)
                    "frame" -> submit(id, requireNotNull(call.argument<ByteArray>("rgba")), reply)
                    "stop" -> synchronized(lock) {
                        val recording = active
                        val completed = last
                        when {
                            recording?.id == id -> {
                                recording.replies.add(reply)
                                requestStop(recording)
                            }
                            completed?.id == id -> reply.success(completed.message())
                            else -> reply.error("video_session", "Recording already ended", null)
                        }
                    }
                    else -> reply.notImplemented()
                }
            } catch (error: Exception) {
                reply.error("video_recording", error.message ?: "Recording failed", null)
            }
        }
    }

    private fun start(id: String, width: Int, height: Int, turns: Int, reply: MethodChannel.Result) {
        require(id.matches(Regex("mobir3_[0-9A-Za-z_]+")))
        require((width == 256 && height == 192) || (width == 120 && height == 90))
        require(turns in 0..3)
        synchronized(lock) {
            check(!closed && foreground) { "The viewer is in the background" }
            check(active == null) { "Another recording is still active" }
            val recording = Recording(id, width * height * 4,
                Mobir3VideoEncoder(context, id, width, height, turns))
            active = recording
            worker.execute {
                try {
                    recording.encoder.start()
                    reply.success(null)
                } catch (error: Exception) {
                    fail(recording, error)
                    reply.error("video_start", error.message ?: "Could not start recording", null)
                }
            }
        }
    }

    private fun submit(id: String, rgba: ByteArray, reply: MethodChannel.Result) {
        val accepted = synchronized(lock) {
            val recording = active
            if (recording?.id != id || recording.stopping || recording.busy) {
                false
            } else {
                require(rgba.size == recording.size) { "Invalid recording frame size" }
                recording.busy = true
                worker.execute {
                    try {
                        recording.encoder.writeFrame(rgba)
                    } catch (error: Exception) {
                        fail(recording, error)
                    } finally {
                        synchronized(lock) { recording.busy = false }
                    }
                }
                true
            }
        }
        reply.success(accepted)
    }

    // Call under lock. The encoder worker serializes start, the last accepted
    // frame, and finish even when Android and Flutter request stop together.
    private fun requestStop(recording: Recording) {
        if (recording.stopping) return
        recording.stopping = true
        worker.execute {
            if (synchronized(lock) { active !== recording }) return@execute
            try {
                val location = recording.encoder.finish()
                complete(recording, Outcome(recording.id, location, null))
            } catch (error: Exception) {
                fail(recording, error)
            }
        }
    }

    private fun fail(recording: Recording, error: Exception) {
        recording.encoder.discard()
        complete(recording, Outcome(recording.id, null, error.message ?: "Could not save the recording"))
    }

    private fun complete(recording: Recording, outcome: Outcome) {
        val notify = synchronized(lock) {
            last = outcome
            active = null
            recording.replies.forEach { it.success(outcome.message()) }
            !closed
        }
        if (notify) main.post {
            if (synchronized(lock) { !closed }) channel.invokeMethod("ended", outcome.message())
        }
    }

    fun setForeground(value: Boolean) {
        synchronized(lock) {
            foreground = value
            if (!value) active?.let(::requestStop)
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        synchronized(lock) {
            closed = true
            active?.let(::requestStop)
            worker.shutdown()
        }
    }
}

package com.b1g.b1gtv

import android.content.Context
import android.graphics.SurfaceTexture
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.view.Surface
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import org.videolan.libvlc.LibVLC
import org.videolan.libvlc.Media
import org.videolan.libvlc.MediaPlayer
import org.videolan.libvlc.interfaces.IVLCVout

/**
 * VLC (libVLC) as the third player engine: it only runs when ExoPlayer and MPV both failed on a
 * channel, so streams that are broken in unusual ways still play. Same shape as [ExoEngine]:
 * the picture goes into a Flutter texture and the app's own controls stay on top. The Dart side
 * talks to it over the "b1g/vlc" channel (create / open / play / pause / seek / rate / track /
 * stop / dispose / facts); changes come back as "event" calls with the engine id.
 */
class VlcEngine(
    private val context: Context,
    private val textures: TextureRegistry,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler {

    private val channel = MethodChannel(messenger, "b1g/vlc")
    private val sessions = HashMap<Int, Session>()
    private var nextId = 1
    private val main = Handler(Looper.getMainLooper())
    private val teardown = java.util.concurrent.Executors.newSingleThreadExecutor()

    init {
        channel.setMethodCallHandler(this)
    }

    fun disposeAll() {
        sessions.values.forEach { it.release() }
        sessions.clear()
    }

    private fun send(id: Int, type: String, data: Map<String, Any?> = emptyMap()) {
        val payload = HashMap<String, Any?>(data)
        payload["id"] = id
        payload["type"] = type
        main.post {
            try {
                channel.invokeMethod("event", payload)
            } catch (_: Exception) {
            }
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            if (call.method == "create") {
                val id = nextId++
                val s = Session(
                    id,
                    call.argument<Boolean>("live") ?: true,
                    call.argument<String>("ua") ?: "LitePlayer/1.0 (Android TV)",
                    (call.argument<Number>("cacheMs") ?: 2000).toInt().coerceIn(500, 20000),
                )
                sessions[id] = s
                result.success(mapOf("id" to id, "texture" to s.textureId))
                return
            }
            val id = (call.argument<Number>("id") ?: 0).toInt()
            val s = sessions[id]
            if (s == null) {
                result.success(null)
                return
            }
            when (call.method) {
                "open" -> s.open(call.argument<String>("url") ?: "", (call.argument<Number>("startMs") ?: 0).toLong())
                "play" -> s.player.play()
                "pause" -> s.player.pause()
                "stop" -> s.stop()
                "seek" -> if (!s.live) s.player.time = (call.argument<Number>("ms") ?: 0).toLong()
                "rate" -> s.player.rate = (call.argument<Number>("rate") ?: 1.0).toFloat()
                "track" -> s.selectTrack(call.argument<String>("kind") ?: "", call.argument<String>("track") ?: "")
                "facts" -> {
                    result.success(s.facts())
                    return
                }
                "dispose" -> {
                    s.release()
                    sessions.remove(id)
                }
                else -> {
                    result.notImplemented()
                    return
                }
            }
            result.success(null)
        } catch (e: Exception) {
            result.error("vlc", e.message, null)
        }
    }

    private inner class Session(val id: Int, val live: Boolean, ua: String, cacheMs: Int) {
        private val libVlc: LibVLC
        val player: MediaPlayer
        private val entry: TextureRegistry.SurfaceTextureEntry = textures.createSurfaceTexture()
        private val texture: SurfaceTexture = entry.surfaceTexture()
        private val surface: Surface
        val textureId: Long = entry.id()
        private var released = false
        private var buffering = true
        private var width = 0
        private var height = 0
        private var voutSeen = false

        init {
            val options = arrayListOf(
                "--network-caching=$cacheMs",
                "--live-caching=$cacheMs",
                "--http-user-agent=$ua",
                "--http-reconnect",
                "--no-sub-autodetect-file",
            )
            libVlc = LibVLC(context, options)
            player = MediaPlayer(libVlc)
            texture.setDefaultBufferSize(1920, 1080)
            surface = Surface(texture)
            val vout = player.vlcVout
            vout.setVideoSurface(surface, null)
            vout.setWindowSize(1920, 1080)
            vout.attachViews(object : IVLCVout.OnNewVideoLayoutListener {
                override fun onNewVideoLayout(v: IVLCVout?, w: Int, h: Int, vw: Int, vh: Int, sarNum: Int, sarDen: Int) {
                    val pw = if (vw > 0) vw else w
                    val ph = if (vh > 0) vh else h
                    if (pw > 0 && ph > 0 && (pw != width || ph != height)) {
                        width = pw
                        height = ph
                        main.post { if (!released) try { texture.setDefaultBufferSize(pw, ph) } catch (_: Exception) {} }
                        send(id, "size", mapOf("w" to pw, "h" to ph))
                    }
                }
            })
            player.setEventListener { ev ->
                if (released) return@setEventListener
                when (ev.type) {
                    MediaPlayer.Event.Playing -> {
                        buffering = false
                        state()
                        sendTracks()
                    }
                    MediaPlayer.Event.Paused -> state()
                    MediaPlayer.Event.Buffering -> {
                        val b = ev.buffering < 100f
                        if (b != buffering) {
                            buffering = b
                            state()
                        }
                    }
                    MediaPlayer.Event.TimeChanged, MediaPlayer.Event.LengthChanged -> state()
                    MediaPlayer.Event.Vout -> {
                        if (ev.voutCount > 0 && !voutSeen) {
                            voutSeen = true
                            send(id, "firstframe")
                        }
                    }
                    MediaPlayer.Event.ESAdded, MediaPlayer.Event.ESDeleted -> sendTracks()
                    MediaPlayer.Event.EndReached -> send(id, "ended")
                    MediaPlayer.Event.EncounteredError -> send(id, "error", mapOf("message" to "vlc error"))
                }
            }
        }

        private fun state() {
            send(
                id, "state",
                mapOf(
                    "pos" to player.time.coerceAtLeast(0L),
                    "dur" to player.length.coerceAtLeast(0L),
                    "buffering" to buffering,
                    "playing" to player.isPlaying,
                ),
            )
        }

        private fun sendTracks() {
            val list = ArrayList<Map<String, Any?>>()
            val audioNow = player.audioTrack
            player.audioTracks?.forEach { t ->
                if (t.id >= 0) list.add(mapOf("kind" to "a", "id" to t.id.toString(), "label" to t.name, "language" to null))
            }
            player.spuTracks?.forEach { t ->
                if (t.id >= 0) list.add(mapOf("kind" to "s", "id" to t.id.toString(), "label" to t.name, "language" to null))
            }
            if (list.isNotEmpty() || audioNow >= 0) send(id, "tracks", mapOf("list" to list))
        }

        fun open(url: String, startMs: Long) {
            voutSeen = false
            buffering = true
            val media = Media(libVlc, Uri.parse(url))
            media.setHWDecoderEnabled(true, false)
            if (!live && startMs > 0) media.addOption(":start-time=${startMs / 1000.0}")
            player.media = media
            media.release()
            player.play()
        }

        fun stop() {
            teardown.execute { try { player.stop() } catch (_: Throwable) {} }
        }

        fun selectTrack(kind: String, track: String) {
            val n = track.toIntOrNull() ?: return
            when (kind) {
                "a" -> player.audioTrack = n
                "s" -> player.spuTrack = n
            }
        }

        fun facts(): Map<String, Any?> = mapOf(
            "w" to width, "h" to height, "playing" to player.isPlaying,
        )

        fun release() {
            if (released) return
            released = true
            try {
                player.setEventListener(null)
            } catch (_: Exception) {
            }
            // The native teardown runs in order on one background thread (stop, detach, release);
            // the surface and the Flutter texture are only given back after it, never while VLC
            // can still draw into them. Teardowns of different sessions also never overlap.
            teardown.execute {
                try { player.stop() } catch (_: Throwable) {}
                try { player.vlcVout.detachViews() } catch (_: Throwable) {}
                try { player.release() } catch (_: Throwable) {}
                try { libVlc.release() } catch (_: Throwable) {}
                main.post {
                    try { surface.release() } catch (_: Exception) {}
                    try { entry.release() } catch (_: Exception) {}
                }
            }
        }
    }
}

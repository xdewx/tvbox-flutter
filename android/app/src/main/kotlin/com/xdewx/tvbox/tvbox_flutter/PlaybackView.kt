package com.xdewx.tvbox.tvbox_flutter

import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.view.SurfaceView
import android.view.View
import android.widget.FrameLayout
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import androidx.media3.common.VideoSize
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.FileDataSource
import androidx.media3.datasource.ResolvingDataSource
import androidx.media3.datasource.okhttp.OkHttpDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.ui.AspectRatioFrameLayout
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import java.io.File
import java.io.IOException

class PlaybackViewFactory(private val messenger: BinaryMessenger) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    companion object { const val TYPE = "tvbox/playback" }
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val params = args as Map<*, *>
        val uri = Uri.parse(params["uri"] as String)
        val headers = (params["headers"] as Map<*, *>).entries.associate {
            (name, value) -> (name as String) to (value as String)
        }
        return PlaybackView(context, MethodChannel(messenger, "$TYPE/$viewId"), uri, headers)
    }
}

private fun mediaDataSource(uri: Uri, headers: Map<String, String>): DataSource.Factory {
    if (uri.scheme == "file") {
        val folder = File(requireNotNull(uri.path)).canonicalFile.parentFile ?: throw IOException("Missing media directory")
        return ResolvingDataSource.Factory(FileDataSource.Factory()) { spec ->
            val path = spec.uri.path ?: throw IOException("Missing media path")
            if (spec.uri.scheme != "file" || !spec.uri.authority.isNullOrEmpty() ||
                !File(path).canonicalPath.startsWith(folder.path + File.separator)) throw IOException("Invalid offline media reference")
            spec
        }
    }
    require(uri.scheme == "https")
    val origin = uri.toString().toHttpUrl()
    val client = OkHttpClient.Builder().followSslRedirects(false).addNetworkInterceptor { chain ->
        val input = chain.request()
        if (!input.url.isHttps || input.url.username.isNotEmpty() || input.url.password.isNotEmpty()) {
            throw IOException("Invalid media redirect")
        }
        val request = input.newBuilder()
        // Each hop, including requests for HLS keys and segments, has its own destination.
        if (input.url.host == origin.host && input.url.port == origin.port && input.url.isHttps) {
            headers.forEach { (name, value) -> request.header(name, value) }
        }
        chain.proceed(request.build())
    }.build()
    return ResolvingDataSource.Factory(OkHttpDataSource.Factory(client)) { spec ->
        if (spec.uri.scheme != "https" || spec.uri.userInfo != null) throw IOException("HTTPS media required")
        spec
    }
}

private class PlaybackView(
    context: Context,
    private val channel: MethodChannel,
    private val uri: Uri,
    headers: Map<String,String>,
) : PlatformView, Player.Listener {
    private val output = SurfaceView(context)
    private val frame = AspectRatioFrameLayout(context)
    private val container = FrameLayout(context).apply {
        setBackgroundColor(android.graphics.Color.BLACK)
        addView(frame, FrameLayout.LayoutParams(-1, -1, android.view.Gravity.CENTER))
        frame.addView(output, FrameLayout.LayoutParams(-1, -1))
    }
    private val player = ExoPlayer.Builder(context)
        .setMediaSourceFactory(DefaultMediaSourceFactory(mediaDataSource(uri, headers))).build()
    private val main = Handler(Looper.getMainLooper())
    private var firstFrame = false
    private val tick = object : Runnable {
        override fun run() {
            publish()
            if (player.isPlaying) main.postDelayed(this, 250)
        }
    }
    private val canSeek get() = !player.isCurrentMediaItemLive && player.isCurrentMediaItemSeekable &&
        player.duration > 0 && player.isCommandAvailable(Player.COMMAND_SEEK_IN_CURRENT_MEDIA_ITEM)

    init {
        player.setVideoSurfaceView(output)
        player.addListener(this)
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    player.setMediaItem(MediaItem.fromUri(uri))
                    player.prepare()
                    player.play()
                }
                "seek" -> if (canSeek) player.seekTo((call.arguments as Number).toLong().coerceIn(0L, player.duration))
                "pause" -> player.pause()
                "toggle" -> if (player.playWhenReady && player.playbackState != Player.STATE_ENDED) player.pause() else {
                    if (player.playbackState == Player.STATE_ENDED) player.seekToDefaultPosition()
                    player.play()
                }
                else -> { result.notImplemented(); return@setMethodCallHandler }
            }
            result.success(null)
        }
    }

    private fun publish() {
        channel.invokeMethod("state", mapOf(
            "position" to player.currentPosition.coerceAtLeast(0),
            "duration" to player.duration.takeUnless { it == C.TIME_UNSET },
            "playing" to (player.playWhenReady && player.playbackState != Player.STATE_ENDED),
            "seekable" to canSeek,
            "firstFrame" to firstFrame,
            "failed" to (player.playerError != null)
        ))
    }

    override fun onEvents(player: Player, events: Player.Events) {
        main.removeCallbacks(tick)
        tick.run()
    }
    override fun onRenderedFirstFrame() { firstFrame = true; publish() }
    override fun onVideoSizeChanged(size: VideoSize) {
        if (size.height > 0) frame.setAspectRatio(size.width * size.pixelWidthHeightRatio / size.height)
    }
    override fun getView(): View = container
    override fun dispose() {
        channel.setMethodCallHandler(null)
        main.removeCallbacks(tick)
        player.removeListener(this)
        player.clearVideoSurfaceView(output)
        player.release()
    }
}

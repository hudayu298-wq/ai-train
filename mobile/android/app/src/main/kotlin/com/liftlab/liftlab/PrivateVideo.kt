package com.liftlab.liftlab

import android.content.Context
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import android.graphics.Color
import android.graphics.SurfaceTexture
import android.media.MediaDataSource
import android.media.MediaPlayer
import android.view.Gravity
import android.view.Surface
import android.view.TextureView
import android.view.View
import android.widget.Button
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.SeekBar
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

class PrivateVideoFactory(private val messenger: BinaryMessenger) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    override fun create(context: Context, viewId: Int, args: Any?): PlatformView =
        PrivateVideo(context, messenger, args as Map<*, *>)
}

// Only bytes from the authenticated Flutter request enter the decoder. No URI,
// session token, shared file, or persistent media cache is needed.
private class PrivateVideo(context: Context, messenger: BinaryMessenger, args: Map<*, *>) :
    PlatformView, TextureView.SurfaceTextureListener {
    private val channel = MethodChannel(messenger, args["channel"] as String)
    private val length = (args["length"] as Number).toLong()
    private val root = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        setBackgroundColor(Color.BLACK)
    }
    private val frame = FrameLayout(context)
    private val screen = TextureView(context)
    private val button = Button(context).apply {
        text = "准备中"
        isEnabled = false
    }
    private val seek = SeekBar(context).apply { isEnabled = false }
    @Volatile private var player: MediaPlayer? = null
    private var surface: Surface? = null
    @Volatile private var disposed = false
    private val tick = object : Runnable {
        override fun run() {
            val active = player ?: return
            if (!seek.isPressed) seek.progress = active.currentPosition
            if (active.isPlaying) root.postDelayed(this, 300)
        }
    }

    init {
        frame.addView(screen)
        root.addView(frame, LinearLayout.LayoutParams(-1, 0, 1f))
        val controls = LinearLayout(context).apply { gravity = Gravity.CENTER_VERTICAL }
        controls.addView(button)
        controls.addView(seek, LinearLayout.LayoutParams(0, -2, 1f))
        root.addView(controls, LinearLayout.LayoutParams(-1, -2))
        screen.surfaceTextureListener = this
        button.setOnClickListener {
            val active = player ?: return@setOnClickListener
            root.removeCallbacks(tick)
            if (active.isPlaying) {
                active.pause()
                button.text = "播放"
            } else {
                active.start()
                button.text = "暂停"
                root.post(tick)
            }
        }
        seek.setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
            override fun onStartTrackingTouch(bar: SeekBar) {}
            override fun onProgressChanged(bar: SeekBar, progress: Int, fromUser: Boolean) {}
            override fun onStopTrackingTouch(bar: SeekBar) { player?.seekTo(bar.progress) }
        })
        frame.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ ->
            if (button.isEnabled) fitVideo()
        }
    }

    private fun fitVideo() {
        val active = player ?: return
        val w = active.videoWidth
        val h = active.videoHeight
        if (w <= 0 || h <= 0 || frame.width == 0 || frame.height == 0) return
        val scale = minOf(frame.width.toFloat() / w, frame.height.toFloat() / h)
        screen.layoutParams = FrameLayout.LayoutParams(
            (w * scale).toInt(), (h * scale).toInt(), Gravity.CENTER
        )
    }

    override fun onSurfaceTextureAvailable(texture: SurfaceTexture, width: Int, height: Int) {
        if (disposed) return
        try {
            surface = Surface(texture)
            val active = MediaPlayer()
            player = active
            active.setSurface(surface)
            val source = object : MediaDataSource() {
                private var base = -1L
                private var chunk = ByteArray(0)
                @Volatile private var closed = false
                override fun getSize() = length
                override fun close() { closed = true }
                private fun fetch(start: Long): ByteArray {
                    if (active !== player || disposed || closed || Looper.myLooper() == Looper.getMainLooper()) throw IOException()
                    val signal = CountDownLatch(1)
                    var data: ByteArray? = null
                    Handler(Looper.getMainLooper()).post {
                        if (active !== player || closed || disposed) signal.countDown()
                        else channel.invokeMethod("chunk", start, object : MethodChannel.Result {
                            override fun success(result: Any?) {
                                data = result as? ByteArray
                                signal.countDown()
                            }
                            override fun error(code: String, message: String?, details: Any?) = signal.countDown()
                            override fun notImplemented() = signal.countDown()
                        })
                    }
                    for (i in 1..300) {
                        if (active !== player || disposed || closed) throw IOException()
                        if (signal.await(50, TimeUnit.MILLISECONDS)) return data ?: throw IOException()
                    }
                    throw IOException()
                }
                @Synchronized override fun readAt(position: Long, buffer: ByteArray, offset: Int, size: Int): Int {
                    if (closed || disposed || position < 0 || position >= length) return -1
                    val start = position / 1048576 * 1048576
                    if (start != base) {
                        chunk = fetch(start)
                        base = start
                    }
                    val index = (position - base).toInt()
                    val count = minOf(size, chunk.size - index)
                    if (count <= 0) return -1
                    chunk.copyInto(buffer, offset, index, index + count)
                    return count
                }
            }
            active.setOnPreparedListener {
                if (it !== player) return@setOnPreparedListener
                fitVideo()
                seek.max = it.duration.coerceAtLeast(1)
                seek.isEnabled = true
                button.isEnabled = true
                button.text = "播放"
                it.seekTo(0)
            }
            active.setOnCompletionListener {
                root.removeCallbacks(tick)
                button.text = "重播"
                seek.progress = seek.max
            }
            active.setOnErrorListener { _, _, _ -> failed(); true }
            // Source probing may synchronously request bytes via the main looper.
            Thread {
                try {
                    synchronized(active) {
                        if (active === player && !disposed) {
                            active.setDataSource(source)
                            if (active === player && !disposed) active.prepareAsync()
                        }
                    }
                } catch (_: Exception) {
                    root.post { if (active === player) failed() }
                }
            }.start()
        } catch (_: Exception) {
            failed()
        }
    }

    private fun failed() {
        releasePlayer()
        button.text = "无法播放，请保存查看"
    }

    private fun releasePlayer() {
        root.removeCallbacks(tick)
        button.isEnabled = false
        seek.isEnabled = false
        val previous = player
        previous?.setOnErrorListener(null)
        previous?.setOnPreparedListener(null)
        previous?.setOnCompletionListener(null)
        player = null
        if (previous != null) Thread { synchronized(previous) { previous.release() } }.start()
        surface?.release()
        surface = null
    }

    override fun getView(): View = root
    override fun onSurfaceTextureSizeChanged(texture: SurfaceTexture, width: Int, height: Int) {}
    override fun onSurfaceTextureUpdated(texture: SurfaceTexture) {}
    override fun onSurfaceTextureDestroyed(texture: SurfaceTexture): Boolean {
        releasePlayer()
        return true
    }

    override fun dispose() {
        disposed = true
        releasePlayer()

    }
}

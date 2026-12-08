package com.asterlink.app

import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.MethodChannel

interface PlaybackServiceOwner { val playbackBackground: PlaybackBackground }

/** Owns one playback page; stale notification actions cannot control a new one. */
class PlaybackBackground(private val context: Context,
    private val action: (String, String) -> Unit,
    private val report: (Throwable) -> Unit = {}) {
    private val main = Handler(Looper.getMainLooper())
    private var service: PlaybackService? = null
    private var pending: MethodChannel.Result? = null
    private val timeout = Runnable { failed(IllegalStateException("后台播放服务启动超时")) }
    internal var session: String? = null
        private set
    internal var playing = false
        private set
    internal var title = ""
        private set

    fun update(token: String, enabled: Boolean, active: Boolean, name: String,
        result: MethodChannel.Result) {
        if (!enabled) { stop(); result.success(null); return }
        if (session != token) stop()
        session = token
        playing = active
        title = name.take(256)
        val current = service
        try {
            if (current != null) {
                current.show()
                result.success(null)
            } else if (!active) {
                // A paused page needs no service until the user requests play.
                result.success(null)
            } else {
                pending?.error("playback", "播放会话已更新", null)
                pending = result
                main.removeCallbacks(timeout)
                main.postDelayed(timeout, 8000)
                ContextCompat.startForegroundService(context, Intent(context, PlaybackService::class.java))
            }
        } catch (error: Exception) {
            if (pending === result) failed(error)
            else { result.error("playback", "无法启用后台播放，请返回应用后重试", null); failed(error) }
        }
    }

    fun started(current: PlaybackService): Boolean {
        if (session == null) return false
        return try {
            service = current
            current.show()
            main.removeCallbacks(timeout)
            pending?.success(null); pending = null
            true
        } catch (error: Exception) { failed(error); false }
    }

    fun command(token: String?, command: String) {
        if (token == null || token != session) return
        if (command !in setOf("play", "pause", "toggle", "rewind", "forward", "stop")) return
        action(token, if (command == "stop") "pause" else command)
        if (command == "stop") stop()
    }

    fun destroyed(current: PlaybackService) {
        if (service !== current) return
        service = null
        val token = session
        stop()
        if (token != null) action(token, "pause")
    }

    fun stop() {
        session = null; playing = false
        main.removeCallbacks(timeout)
        pending?.error("playback", "后台播放已取消", null); pending = null
        val current = service
        service = null
        current?.finish()
        context.stopService(Intent(context, PlaybackService::class.java))
    }

    private fun failed(error: Throwable) {
        val token = session
        pending?.error("playback", "无法保持后台播放，请返回应用后重试", null); pending = null
        stop()
        report(error)
        if (token != null) action(token, "backgroundFailed")
    }
}

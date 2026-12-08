package com.asterlink.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat

/** Keeps the existing Flutter engine and libmpv audio alive with the display off. */
class PlaybackService : Service() {
    private val keeper get() = (application as PlaybackServiceOwner).playbackBackground
    private val main = Handler(Looper.getMainLooper())
    private var media: MediaSession? = null
    private var wake: PowerManager.WakeLock? = null
    private var wifi: WifiManager.WifiLock? = null
    private var focusRequest: AudioFocusRequest? = null
    private var hasFocus = false
    private var foreground = false
    private val audio get() = getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val idleStop = Runnable { keeper.command(keeper.session, "stop") }
    private val focus = AudioManager.OnAudioFocusChangeListener { change ->
        if (change != AudioManager.AUDIOFOCUS_GAIN) {
            // Never auto-resume a user's pause after a call or another player.
            keeper.command(keeper.session, "pause")
        }
    }
    private val noisy = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY)
                keeper.command(keeper.session, "pause")
        }
    }

    override fun onCreate() {
        super.onCreate()
        media = MediaSession(this, "AsterLinkPlayback").apply {
            setCallback(object : MediaSession.Callback() {
                override fun onPlay() = keeper.command(keeper.session, "play")
                override fun onPause() = keeper.command(keeper.session, "pause")
                override fun onStop() = keeper.command(keeper.session, "stop")
                override fun onRewind() = keeper.command(keeper.session, "rewind")
                override fun onFastForward() = keeper.command(keeper.session, "forward")
            }, main)
            isActive = true
        }
        ContextCompat.registerReceiver(this, noisy,
            IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY), ContextCompat.RECEIVER_NOT_EXPORTED)
    }

    override fun onBind(intent: Intent?): IBinder? = null
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (!keeper.started(this)) finish()
        return START_NOT_STICKY // A dead Dart decoder must not leave a phantom player.
    }

    @Suppress("DEPRECATION")
    internal fun show() {
        val token = keeper.session ?: return
        val active = keeper.playing
        if (Build.VERSION.SDK_INT >= 26) {
            getSystemService(NotificationManager::class.java).createNotificationChannel(
                NotificationChannel(CHANNEL, "后台播放", NotificationManager.IMPORTANCE_LOW).apply {
                    setShowBadge(false); setSound(null, null); enableVibration(false)
                })
        }
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, CHANNEL) else Notification.Builder(this)
        val notification = builder.setSmallIcon(R.drawable.ic_launcher_monochrome)
            .setContentTitle(keeper.title).setContentText(if (active) "后台播放中" else "已暂停")
            .setContentIntent(open).setOngoing(active).setShowWhen(false)
            .setVisibility(Notification.VISIBILITY_PUBLIC).setCategory(Notification.CATEGORY_TRANSPORT)
            .setDeleteIntent(pending(token, "stop"))
            .addAction(android.R.drawable.ic_media_rew, "后退 15 秒", pending(token, "rewind"))
            .addAction(if (active) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play,
                if (active) "暂停" else "播放", pending(token, if (active) "pause" else "play"))
            .addAction(android.R.drawable.ic_media_ff, "前进 15 秒", pending(token, "forward"))
            .addAction(android.R.drawable.ic_menu_close_clear_cancel, "停止", pending(token, "stop"))
            .setStyle(Notification.MediaStyle().setMediaSession(media!!.sessionToken).setShowActionsInCompactView(0, 1, 2))
            .build()
        // Promote before requesting focus: Android 15 requires top-app or media FGS.
        ServiceCompat.startForeground(this, NOTIFICATION, notification,
            if (Build.VERSION.SDK_INT >= 29) ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK else 0)
        foreground = true
        media?.setMetadata(MediaMetadata.Builder().putString(MediaMetadata.METADATA_KEY_TITLE, keeper.title).build())
        media?.setPlaybackState(PlaybackState.Builder()
            .setActions(PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or PlaybackState.ACTION_PLAY_PAUSE or
                PlaybackState.ACTION_STOP or PlaybackState.ACTION_REWIND or PlaybackState.ACTION_FAST_FORWARD)
            .setState(if (active) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED,
                PlaybackState.PLAYBACK_POSITION_UNKNOWN, if (active) 1f else 0f).build())
        main.removeCallbacks(idleStop)
        if (active) {
            check(acquireFocus()) { "Audio focus was denied" }
            if (wake == null) wake = (getSystemService(Context.POWER_SERVICE) as PowerManager)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "AsterLink:Playback").apply { setReferenceCounted(false); acquire() }
            if (wifi == null) wifi = (applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager)
                ?.createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "AsterLink:Playback")
                ?.apply { setReferenceCounted(false); acquire() }
        } else {
            releasePower()
            abandonFocus()
            // Keep transport controls available briefly, with no CPU/network locks.
            main.postDelayed(idleStop, 5 * 60 * 1000L)
        }
    }

    private fun pending(token: String, action: String): PendingIntent = PendingIntent.getBroadcast(this, 0,
        Intent(this, PlaybackActionReceiver::class.java).setData(Uri.parse("asterlink://playback/$token/$action"))
            .putExtra("session", token).putExtra("action", action),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)

    @Suppress("DEPRECATION")
    private fun acquireFocus(): Boolean {
        if (hasFocus) return true
        val status = if (Build.VERSION.SDK_INT >= 26) {
            val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE).build())
                .setWillPauseWhenDucked(true).setOnAudioFocusChangeListener(focus, main).build()
            focusRequest = request
            audio.requestAudioFocus(request)
        } else audio.requestAudioFocus(focus, AudioManager.STREAM_MUSIC, AudioManager.AUDIOFOCUS_GAIN)
        hasFocus = status == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        return hasFocus
    }

    @Suppress("DEPRECATION")
    private fun abandonFocus() {
        if (Build.VERSION.SDK_INT >= 26) focusRequest?.let { audio.abandonAudioFocusRequest(it) }
        else if (hasFocus) audio.abandonAudioFocus(focus)
        hasFocus = false; focusRequest = null
    }
    private fun releasePower() {
        wake?.let { if (it.isHeld) it.release() }; wake = null
        wifi?.let { if (it.isHeld) it.release() }; wifi = null
    }
    private fun release() {
        main.removeCallbacks(idleStop)
        releasePower(); abandonFocus()
        if (foreground) ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
        foreground = false
    }
    fun finish() { release(); stopSelf() }
    override fun onTaskRemoved(rootIntent: Intent?) { keeper.command(keeper.session, "stop") }
    override fun onTimeout(startId: Int, fgsType: Int) { keeper.command(keeper.session, "stop") }
    override fun onDestroy() {
        release()
        unregisterReceiver(noisy)
        media?.release(); media = null
        keeper.destroyed(this)
        super.onDestroy()
    }
    companion object {
        private const val CHANNEL = "asterlink.playback"
        private const val NOTIFICATION = 410
    }
}

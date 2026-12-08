package com.asterlink.app

import android.app.Application
import android.app.Notification
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Looper
import io.flutter.plugin.common.MethodChannel
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.android.controller.ServiceController
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowPowerManager
import java.time.Duration

class PlaybackTestApplication : Application(), PlaybackServiceOwner {
    override lateinit var playbackBackground: PlaybackBackground
}

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], manifest = Config.NONE, application = PlaybackTestApplication::class)
class PlaybackServiceTest {
    private lateinit var app: PlaybackTestApplication
    private val commands = mutableListOf<Pair<String, String>>()
    private val services = mutableListOf<ServiceController<PlaybackService>>()
    private val keeper get() = app.playbackBackground
    private class Reply : MethodChannel.Result {
        var successes = 0
        var errors = 0
        override fun success(result: Any?) { successes++ }
        override fun error(code: String, message: String?, details: Any?) { errors++ }
        override fun notImplemented() { fail("not implemented") }
    }
    private fun update(playing: Boolean, enabled: Boolean = true, token: String = "video") = Reply().also {
        keeper.update(token, enabled, playing, "视频标题", it)
    }
    private fun service() = Robolectric.buildService(PlaybackService::class.java).also {
        services.add(it); it.create()
    }.get()
    @Before fun setup() {
        app = RuntimeEnvironment.getApplication() as PlaybackTestApplication
        // Config.NONE omits the signature permission merged by AndroidX Core.
        shadowOf(app).grantPermissions("${app.packageName}.DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION")
        app.playbackBackground = PlaybackBackground(app, { token, action -> commands.add(token to action) })
    }
    @After fun cleanup() {
        keeper.stop()
        services.forEach { it.destroy() }
        shadowOf(Looper.getMainLooper()).idle()
    }

    @Test fun acknowledgesAfterMediaNotificationAndReleasesPowerOnPauseAndStop() {
        val reply = update(true)
        assertEquals(0, reply.successes)
        val service = service()
        assertEquals(Service.START_NOT_STICKY, service.onStartCommand(Intent(), 0, 1))
        assertEquals(1, reply.successes)
        assertEquals(0, reply.errors)
        val wake = ShadowPowerManager.getLatestWakeLock()
        assertTrue(wake.isHeld)
        val notification = shadowOf(service).lastForegroundNotification
        assertEquals("视频标题", notification.extras.getString(Notification.EXTRA_TITLE))
        assertEquals(Notification.CATEGORY_TRANSPORT, notification.category)
        assertNotNull(notification.extras.getParcelable<android.media.session.MediaSession.Token>(Notification.EXTRA_MEDIA_SESSION))
        assertEquals(4, notification.actions.size)
        if (Build.VERSION.SDK_INT >= 29)
            assertEquals(ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK, service.foregroundServiceType)
        update(false)
        assertFalse(wake.isHeld)
        update(true)
        val secondWake = ShadowPowerManager.getLatestWakeLock()
        assertTrue(secondWake.isHeld)
        keeper.command("old-video", "pause")
        assertTrue(commands.isEmpty())
        keeper.command("video", "pause")
        assertEquals("video" to "pause", commands.last())
        keeper.command("video", "stop")
        assertFalse(secondWake.isHeld)
        assertNull(keeper.session)
    }

    @Test fun cancellationAndTimeoutCannotLeaveAnOrphanService() {
        val cancelled = update(true)
        update(false, enabled = false)
        assertFalse(keeper.started(service()))
        assertEquals(1, cancelled.errors)
        assertNull(ShadowPowerManager.getLatestWakeLock())
        val timeout = update(true)
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofSeconds(9))
        assertEquals(1, timeout.errors)
        assertNull(keeper.session)
        assertEquals("video" to "backgroundFailed", commands.last())
    }

    @Test fun pausedSessionExpiresAndTaskRemovalStopsAudio() {
        update(true)
        val service = service()
        keeper.started(service)
        update(false)
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMinutes(5))
        assertNull(keeper.session)
        assertEquals("video" to "pause", commands.last())
        update(true, token = "next")
        keeper.started(service)
        service.onTaskRemoved(Intent())
        assertNull(keeper.session)
        assertEquals("next" to "pause", commands.last())
    }
}

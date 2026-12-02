package com.weeklytask.weekly_task_assist

import android.Manifest
import android.app.Activity
import android.app.Notification
import android.app.NotificationManager
import android.provider.Settings
import io.flutter.plugin.common.MethodCall
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33])
class ArrivalTest {
    private fun arrival(activity: Activity, hash: String, total: Int = 6) {
        Arrivals.receive(activity, activity, MethodCall("arrival", mapOf(
            "account" to "test", "week" to 49, "digest" to hash,
            "total" to total, "pending" to 4
        )))
    }

    @Test fun firstParseAsksOnceAndSettingsRemainsAvailableAfterDenial() {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        shadowOf(activity.application).denyPermissions(Manifest.permission.POST_NOTIFICATIONS)
        Arrivals.flush(activity, activity)
        assertNull(shadowOf(activity).lastRequestedPermission)
        arrival(activity, "first")
        val first = shadowOf(activity).lastRequestedPermission
        assertArrayEquals(arrayOf(Manifest.permission.POST_NOTIFICATIONS), first.requestedPermissions)
        Arrivals.requesting = false
        Arrivals.flush(activity, null)
        arrival(activity, "second")
        assertSame(first, shadowOf(activity).lastRequestedPermission)
        assertTrue(shadowOf(activity.getSystemService(NotificationManager::class.java)).allNotifications.isEmpty())
        Arrivals.settings(activity)
        assertEquals(Settings.ACTION_APP_NOTIFICATION_SETTINGS, shadowOf(activity).nextStartedActivity.action)
    }

    @Test fun grantPostsCountsOnceAndTapCarriesAccountAndWeek() {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        shadowOf(activity.application).grantPermissions(Manifest.permission.POST_NOTIFICATIONS)
        arrival(activity, "empty", 0)
        val manager = shadowOf(activity.getSystemService(NotificationManager::class.java))
        assertTrue(manager.allNotifications.isEmpty())
        arrival(activity, "same")
        arrival(activity, "same")
        val notification = manager.allNotifications.single()
        assertEquals("第49周任务表已到", notification.extras.getString(Notification.EXTRA_TITLE))
        assertEquals("你有 4 条待答复任务（共 6 条）", notification.extras.getString(Notification.EXTRA_TEXT))
        val intent = shadowOf(notification.contentIntent).savedIntent
        assertEquals(Arrivals.OPEN, intent.action)
        assertEquals(49, intent.getIntExtra("week", 0))
        assertEquals("test", intent.getStringExtra("account"))
    }
}

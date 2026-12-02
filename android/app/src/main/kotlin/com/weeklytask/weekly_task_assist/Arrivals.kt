package com.weeklytask.weekly_task_assist

import android.Manifest
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import io.flutter.plugin.common.MethodCall
import org.json.JSONObject

object Arrivals {
    const val CHANNEL = "weekly_task/arrivals"
    const val OPEN = "com.weeklytask.OPEN_WEEK"
    const val PERMISSION = 4911
    private const val ID = "weekly_workbook_arrivals"

    fun receive(ctx:Context,activity:Activity?,call:MethodCall) {
        val prefs=ctx.getSharedPreferences(ID,Context.MODE_PRIVATE)
        val week=call.argument<Int>("week") ?: return
        val data=JSONObject().put("week",week).put("account",call.argument<String>("account"))
            .put("pending",call.argument<Int>("pending")).put("total",call.argument<Int>("total"))
        val digest=call.argument<String>("digest") ?: return
        val key="arrival:"+data.getString("account")+":"+week+":"+digest
        if(prefs.contains("handled:"+key)) return
        prefs.edit().putString(key,data.toString()).commit()
        flush(ctx,activity)
    }

    fun flush(ctx:Context,activity:Activity?) {
        val prefs=ctx.getSharedPreferences(ID,Context.MODE_PRIVATE)
        val entries=prefs.all.filterKeys { it.startsWith("arrival:") }
        if(entries.isEmpty()) return
        val manager=ctx.getSystemService(NotificationManager::class.java)
        if(Build.VERSION.SDK_INT>=33 && ctx.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)!=PackageManager.PERMISSION_GRANTED) {
            if(!prefs.getBoolean("asked",false)) {
                if(activity != null) {
                    prefs.edit().putBoolean("asked",true).apply()
                    requesting=true
                    activity.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS),PERMISSION)
                }
                return
            }
            // A permission dialog may still be outstanding in the foreground activity.
            if(requesting) return
            for(key in entries.keys) prefs.edit().putBoolean("handled:"+key,true).remove(key).apply()
            return
        }
        if(Build.VERSION.SDK_INT>=26) manager.createNotificationChannel(NotificationChannel(ID,"周表采集",NotificationManager.IMPORTANCE_DEFAULT))
        for((key,value) in entries) {
            val item=JSONObject(value as String)
            val week=item.getInt("week")
            if(item.getInt("total")>0 && manager.areNotificationsEnabled()) {
                val account=item.getString("account")
                val intent=Intent(ctx,MainActivity::class.java).setAction(OPEN).putExtra("week",week).putExtra("account",account)
                    .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                val pi=PendingIntent.getActivity(ctx,31*account.hashCode()+week,intent,PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
                @Suppress("DEPRECATION")
                val builder=if(Build.VERSION.SDK_INT>=26) Notification.Builder(ctx,ID) else Notification.Builder(ctx)
                manager.notify(key,week,builder.setSmallIcon(R.drawable.ic_weekly)
                    .setContentTitle("第${week}周任务表已到")
                    .setContentText("你有 ${item.getInt("pending")} 条待答复任务（共 ${item.getInt("total")} 条）")
                    .setOnlyAlertOnce(true).setContentIntent(pi).setAutoCancel(true).build())
            }
            prefs.edit().putBoolean("handled:"+key,true).remove(key).apply()
        }
    }
    var requesting=false
    fun settings(activity:Activity) {
        val intent=if(Build.VERSION.SDK_INT>=26) Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE,activity.packageName)
            else Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,Uri.parse("package:"+activity.packageName))
        activity.startActivity(intent)
    }
}

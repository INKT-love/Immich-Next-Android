package app.alextran.immich.background

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import app.alextran.immich.MainActivity
import app.alextran.immich.R
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

object SyncProgressNotification {
  const val CHANNEL_ID = "immich::background_worker::notif"
  const val NOTIFICATION_ID = 100
  private const val METHOD_CHANNEL = "app.immich/sync_progress_notification"
  private const val COMPLETION_DISPLAY_MILLIS = 8_000L

  private val handler = Handler(Looper.getMainLooper())
  private var dismissRunnable: Runnable? = null
  private var lastTitle: String? = null
  private var lastBody: String? = null

  fun register(context: Context, messenger: BinaryMessenger) {
    val appContext = context.applicationContext
    MethodChannel(messenger, METHOD_CHANNEL).setMethodCallHandler { call, result ->
      when (call.method) {
        "update" -> {
          val title = call.argument<String>("title")
          val body = call.argument<String>("body")
          if (title == null || body == null) {
            result.error("invalid_notification", "Title and body are required", null)
          } else {
            val progress = call.argument<Number>("progress")?.toInt()
            show(appContext, title, body, progress)
            result.success(null)
          }
        }
        "complete" -> {
          complete(
            appContext,
            call.argument<String>("title"),
            call.argument<String>("body"),
          )
          result.success(null)
        }
        "cancel" -> {
          cancel(appContext)
          result.success(null)
        }
        else -> result.notImplemented()
      }
    }
  }

  fun build(
    context: Context,
    title: String,
    body: String,
    progress: Int? = null,
    ongoing: Boolean = true,
  ): Notification {
    val appContext = context.applicationContext
    ensureChannel(appContext)
    cancelDismissal()
    lastTitle = title
    lastBody = body

    val intent = Intent(appContext, MainActivity::class.java).apply {
      flags = Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
    }
    val pendingIntent = PendingIntent.getActivity(
      appContext,
      NOTIFICATION_ID,
      intent,
      PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )
    val builder = NotificationCompat.Builder(appContext, CHANNEL_ID)
      .setSmallIcon(R.drawable.notification_icon)
      .setOnlyAlertOnce(true)
      .setOngoing(ongoing)
      .setAutoCancel(!ongoing)
      .setCategory(NotificationCompat.CATEGORY_PROGRESS)
      .setContentIntent(pendingIntent)
      .setContentTitle(title)
      .setContentText(body)

    if (ongoing && progress == null) {
      builder.setProgress(0, 0, true)
    } else if (ongoing && progress != null) {
      builder.setProgress(100, progress.coerceIn(0, 100), false)
    } else {
      builder.setProgress(0, 0, false)
    }

    return builder.build()
  }

  fun show(context: Context, title: String, body: String, progress: Int? = null) {
    val notification = build(context, title, body, progress, ongoing = true)
    post(context, notification)
  }

  fun post(context: Context, notification: Notification) {
    if (NotificationManagerCompat.from(context).areNotificationsEnabled()) {
      NotificationManagerCompat.from(context).notify(NOTIFICATION_ID, notification)
    }
  }

  fun complete(context: Context, title: String? = null, body: String? = null) {
    val resolvedTitle = title ?: lastTitle ?: "同步完成"
    val resolvedBody = body ?: lastBody ?: "本轮照片同步已结束"
    val notification = build(context, resolvedTitle, resolvedBody, ongoing = false)
    post(context, notification)

    val appContext = context.applicationContext
    val task = Runnable {
      NotificationManagerCompat.from(appContext).cancel(NOTIFICATION_ID)
      dismissRunnable = null
      lastTitle = null
      lastBody = null
    }
    dismissRunnable = task
    handler.postDelayed(task, COMPLETION_DISPLAY_MILLIS)
  }

  fun cancel(context: Context) {
    cancelDismissal()
    NotificationManagerCompat.from(context.applicationContext).cancel(NOTIFICATION_ID)
    lastTitle = null
    lastBody = null
  }

  private fun ensureChannel(context: Context) {
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
      val channel = NotificationChannel(
        CHANNEL_ID,
        context.getString(R.string.background_worker_notification_channel_name),
        NotificationManager.IMPORTANCE_LOW,
      )
      val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
      manager.createNotificationChannel(channel)
    }
  }

  private fun cancelDismissal() {
    dismissRunnable?.let(handler::removeCallbacks)
    dismissRunnable = null
  }
}

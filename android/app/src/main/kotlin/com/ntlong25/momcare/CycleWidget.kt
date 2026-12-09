package com.ntlong25.momcare

import android.app.AlarmManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.view.View
import android.widget.RemoteViews
import org.json.JSONObject
import java.time.LocalDate
import java.time.ZoneId

/// Home-screen cycle widgets. The app precomputes the day states of the
/// fertile-notification horizon (`CycleWidgetPlan` in Dart) and sends them
/// here; the widgets only pick today's entry: at local midnight, after a
/// reboot or an update, on a clock change and whenever the app sends a new
/// plan. No Dart runs in the background. The plan holds only what the
/// widgets show, in app-private preferences; nothing is logged.
///
/// No plan (pregnancy mode, no consent, after delete-all): 'MomCare+' only.
/// No entry for today (late, stale, past the horizon, no cycles): 'Mở
/// MomCare+ để cập nhật'. Kín đáo plans carry no level and no mark labels.
object CycleWidgets {
    const val ACTION_MIDNIGHT = "com.ntlong25.momcare.CYCLE_WIDGET_MIDNIGHT"
    private const val PREFS = "cycle_widget"
    private const val KEY_PLAN = "plan"
    private const val STRIP_DAYS = 7
    private const val TAP_REQUEST = 3201
    private const val MIDNIGHT_REQUEST = 3202

    // Android 12+ never uses a shorter window for an inexact alarm.
    private const val MIDNIGHT_WINDOW_MILLIS = 10 * 60 * 1000L

    private fun prefs(context: Context) =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun save(context: Context, plan: String) {
        prefs(context).edit().putString(KEY_PLAN, plan).apply()
        refresh(context)
    }

    fun clear(context: Context) {
        prefs(context).edit().clear().apply()
        refresh(context)
    }

    /// Redraws every placed cycle widget for today.
    fun refresh(context: Context) {
        val manager = AppWidgetManager.getInstance(context)
        val large = manager.getAppWidgetIds(
            ComponentName(context, CycleWidgetLarge::class.java),
        )
        val small = manager.getAppWidgetIds(
            ComponentName(context, CycleWidgetSmall::class.java),
        )
        val today = LocalDate.now()
        val plan = loadPlan(context, today)
        if (large.isNotEmpty()) {
            manager.updateAppWidget(large, render(context, plan, today, large = true))
        }
        if (small.isNotEmpty()) {
            manager.updateAppWidget(small, render(context, plan, today, large = false))
        }
        if (large.isEmpty() && small.isEmpty()) {
            cancelMidnight(context)
        } else {
            armMidnight(context, today)
        }
    }

    /// The stored plan without the days before [today]. Only the in-memory copy
    /// is trimmed: if the clock moves back across midnight, the stored days
    /// are still there to show.
    private fun loadPlan(context: Context, today: LocalDate): JSONObject? {
        val raw = prefs(context).getString(KEY_PLAN, null) ?: return null
        val plan = runCatching { JSONObject(raw) }.getOrNull() ?: return null
        for (name in listOf("days", "marks")) {
            val byDay = plan.optJSONObject(name) ?: continue
            for (key in byDay.keys().asSequence().toList()) {
                val day = runCatching { LocalDate.parse(key) }.getOrNull()
                if (day == null || day.isBefore(today)) byDay.remove(key)
            }
        }
        return plan
    }

    private fun render(
        context: Context,
        plan: JSONObject?,
        today: LocalDate,
        large: Boolean,
    ): RemoteViews {
        val views = RemoteViews(
            context.packageName,
            if (large) R.layout.cycle_widget_large else R.layout.cycle_widget_small,
        )
        views.setOnClickPendingIntent(android.R.id.background, openCycle(context))
        if (plan == null) {
            return message(views, context.getString(R.string.cycle_widget_brand))
        }
        val day = plan.optJSONObject("days")?.optJSONObject(today.toString())
            ?: return message(views, context.getString(R.string.cycle_widget_update))

        val marks = plan.optJSONObject("marks")
        val labels = plan.optJSONObject("markLabels")
        views.setViewVisibility(R.id.cycle_widget_message, View.GONE)
        views.setViewVisibility(R.id.cycle_widget_content, View.VISIBLE)
        if (large) {
            views.setTextViewText(R.id.cycle_widget_title, day.optString("title"))
            showText(views, R.id.cycle_widget_line, day.optString("line"))
            views.removeAllViews(R.id.cycle_widget_strip)
            for (offset in 0 until STRIP_DAYS) {
                val date = today.plusDays(offset.toLong())
                views.addView(
                    R.id.cycle_widget_strip,
                    dayCell(context, date, offset == 0, marks, labels),
                )
            }
        } else {
            val level = day.optString("level")
            if (level.isEmpty()) {
                // Kín đáo: the cycle day and the mark only.
                showText(views, R.id.cycle_widget_label, "")
                views.setTextViewText(R.id.cycle_widget_value, day.optString("title"))
            } else {
                showText(views, R.id.cycle_widget_label, plan.optString("levelTitle"))
                views.setTextViewText(R.id.cycle_widget_value, level)
            }
            showMark(views, R.id.cycle_widget_mark, marks?.optString(today.toString()).orEmpty())
        }
        return views
    }

    private fun message(views: RemoteViews, text: String): RemoteViews {
        views.setViewVisibility(R.id.cycle_widget_content, View.GONE)
        views.setViewVisibility(R.id.cycle_widget_message, View.VISIBLE)
        views.setTextViewText(R.id.cycle_widget_message, text)
        return views
    }

    private fun showText(views: RemoteViews, id: Int, text: String) {
        views.setTextViewText(id, text)
        views.setViewVisibility(id, if (text.isEmpty()) View.GONE else View.VISIBLE)
    }

    /// One day of the strip; today's number sits on the calendar's today circle.
    private fun dayCell(
        context: Context,
        date: LocalDate,
        isToday: Boolean,
        marks: JSONObject?,
        labels: JSONObject?,
    ): RemoteViews {
        val cell = RemoteViews(context.packageName, R.layout.cycle_widget_day)
        val weekday = context.resources
            .getStringArray(R.array.cycle_widget_weekdays)[date.dayOfWeek.value - 1]
        val number = date.dayOfMonth.toString()
        cell.setTextViewText(R.id.cycle_widget_day_weekday, weekday)
        val numberId = if (isToday) {
            R.id.cycle_widget_day_number_today
        } else {
            R.id.cycle_widget_day_number
        }
        cell.setViewVisibility(R.id.cycle_widget_day_number, View.GONE)
        cell.setViewVisibility(numberId, View.VISIBLE)
        cell.setTextViewText(numberId, number)
        val kind = marks?.optString(date.toString()).orEmpty()
        showMark(cell, R.id.cycle_widget_day_mark, kind)
        // Kín đáo plans have no labels, so the mark is not read out either.
        val label = labels?.optString(kind).orEmpty()
        cell.setContentDescription(
            R.id.cycle_widget_day,
            listOf(weekday, number, label).filter { it.isNotEmpty() }.joinToString(", "),
        )
        return cell
    }

    /// The app's CycleMarker shapes and colours.
    private fun showMark(views: RemoteViews, id: Int, kind: String) {
        val drawable = when (kind) {
            "period" -> R.drawable.cycle_mark_period
            "ovulation" -> R.drawable.cycle_mark_ovulation
            "fertile" -> R.drawable.cycle_mark_fertile
            "predictedPeriod" -> R.drawable.cycle_mark_predicted_period
            else -> 0
        }
        if (drawable == 0) {
            views.setViewVisibility(id, View.INVISIBLE)
            return
        }
        views.setImageViewResource(id, drawable)
        views.setViewVisibility(id, View.VISIBLE)
    }

    private fun openCycle(context: Context): PendingIntent =
        PendingIntent.getActivity(
            context,
            TAP_REQUEST,
            CalendarReminders.openCycleIntent(context),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

    private fun midnightIntent(context: Context): PendingIntent {
        val intent = Intent(context, CalendarReminderReceiver::class.java)
            .setAction(ACTION_MIDNIGHT)
        return PendingIntent.getBroadcast(
            context,
            MIDNIGHT_REQUEST,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    /// Inexact and not waking the phone, so no exact-alarm permission: a
    /// sleeping phone gets the new day when it wakes.
    private fun armMidnight(context: Context, today: LocalDate) {
        val midnight = today.plusDays(1)
            .atStartOfDay(ZoneId.systemDefault())
            .toInstant()
            .toEpochMilli()
        context.getSystemService(AlarmManager::class.java).setWindow(
            AlarmManager.RTC,
            midnight,
            MIDNIGHT_WINDOW_MILLIS,
            midnightIntent(context),
        )
    }

    private fun cancelMidnight(context: Context) {
        context.getSystemService(AlarmManager::class.java)
            .cancel(midnightIntent(context))
    }
}

/// About 4x2: today's line and the 7-day strip.
class CycleWidgetLarge : AppWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        CycleWidgets.refresh(context)
    }

    override fun onDisabled(context: Context) {
        CycleWidgets.refresh(context)
    }
}

/// About 2x2: today's level only (Kín đáo: the cycle day and the mark).
class CycleWidgetSmall : AppWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        CycleWidgets.refresh(context)
    }

    override fun onDisabled(context: Context) {
        CycleWidgets.refresh(context)
    }
}

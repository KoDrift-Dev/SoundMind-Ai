package com.example.soundmindai

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.view.View
import android.widget.RemoteViews
import org.json.JSONArray

/**
 * Smart home-screen widget: current track + prev/play-pause/next
 * controls + up to 4 suggested songs (offline + online interleaved
 * by Flutter). Control/suggestion taps are broadcast actions handled
 * by Flutter over the method channel MainActivity registered, so
 * they work WITHOUT opening the app UI while the process is alive.
 * Only a cold start (process dead) launches MainActivity with the
 * action attached; Flutter runs it after restoring the queue.
 * Data: FlutterSharedPreferences flutter.sm_widget_* (suggestions JSON).
 */
class SoundMindWidgetProvider : AppWidgetProvider() {

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray
    ) {
        for (id in appWidgetIds) updateWidget(context, appWidgetManager, id)
    }

    override fun onReceive(context: Context, intent: Intent) {
        super.onReceive(context, intent)
        if (intent.action != ACTION_WIDGET) return
        val action = intent.getStringExtra(EXTRA_ACTION) ?: return
        val index = intent.getIntExtra(EXTRA_INDEX, -1)

        applyOptimisticState(context, action, index)
        refreshAll(context)

        val channel = MainActivity.widgetChannel
        if (channel != null) {
            Handler(Looper.getMainLooper()).post {
                channel.invokeMethod(
                    "widgetAction",
                    mapOf("action" to action, "index" to index)
                )
            }
        } else {
            val launch = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP
                putExtra(EXTRA_ACTION, action)
                putExtra(EXTRA_INDEX, index)
            }
            context.startActivity(launch)
        }
    }

    private fun applyOptimisticState(context: Context, action: String, index: Int) {
        val prefs = context.getSharedPreferences(
            "FlutterSharedPreferences", Context.MODE_PRIVATE
        )
        val editor = prefs.edit()
        when (action) {
            "toggle" -> if (prefs.getBoolean("flutter.sm_widget_has_track", false)) {
                editor.putBoolean(
                    "flutter.sm_widget_playing",
                    !prefs.getBoolean("flutter.sm_widget_playing", false)
                )
            }
            "suggestion" -> {
                val entry = suggestionAt(prefs.getString(KEY_SUGGESTIONS, null), index)
                if (entry != null) {
                    editor.putString("flutter.sm_widget_title", entry.first)
                    editor.putString("flutter.sm_widget_artist", entry.second)
                    editor.putBoolean("flutter.sm_widget_playing", true)
                    editor.putBoolean("flutter.sm_widget_has_track", true)
                }
            }
            "next", "prev" -> editor.putBoolean("flutter.sm_widget_playing", true)
        }
        editor.apply()
    }

    private fun suggestionAt(json: String?, index: Int): Pair<String, String>? {
        if (json.isNullOrEmpty() || index < 0) return null
        return try {
            val array = JSONArray(json)
            if (index >= array.length()) return null
            val obj = array.getJSONObject(index)
            obj.optString("title") to obj.optString("artist")
        } catch (_: Exception) {
            null
        }
    }

    companion object {
        const val ACTION_WIDGET = "com.example.soundmindai.WIDGET_ACTION"
        const val EXTRA_ACTION = "widget_action"
        const val EXTRA_INDEX = "widget_index"
        private const val KEY_SUGGESTIONS = "flutter.sm_widget_suggestions"
        private const val MAX_SUGGESTIONS = 4

        fun refreshAll(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            val ids = manager.getAppWidgetIds(
                ComponentName(context, SoundMindWidgetProvider::class.java)
            )
            for (id in ids) updateWidget(context, manager, id)
        }

        private fun actionIntent(
            context: Context, action: String, index: Int, requestCode: Int
        ): PendingIntent {
            val intent = Intent(context, SoundMindWidgetProvider::class.java).apply {
                this.action = ACTION_WIDGET
                data = Uri.parse("soundmind://widget/$action/$index")
                putExtra(EXTRA_ACTION, action)
                putExtra(EXTRA_INDEX, index)
            }
            return PendingIntent.getBroadcast(
                context, requestCode, intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
        }

        private fun updateWidget(context: Context, manager: AppWidgetManager, widgetId: Int) {
            val prefs = context.getSharedPreferences(
                "FlutterSharedPreferences", Context.MODE_PRIVATE
            )
            val playing = prefs.getBoolean("flutter.sm_widget_playing", false)
            val hasTrack = prefs.getBoolean("flutter.sm_widget_has_track", false)

            val views = RemoteViews(context.packageName, R.layout.soundmind_widget)
            views.setTextViewText(
                R.id.widget_title,
                prefs.getString("flutter.sm_widget_title", "SoundMind")
            )
            views.setTextViewText(
                R.id.widget_artist,
                prefs.getString("flutter.sm_widget_artist", "Pick a suggestion below")
            )
            views.setTextViewText(
                R.id.widget_state,
                when {
                    playing -> "▶ Now playing"
                    hasTrack -> "❚❚ Paused"
                    else -> "For you"
                }
            )
            views.setImageViewResource(
                R.id.widget_toggle,
                if (playing) R.drawable.ic_widget_pause else R.drawable.ic_widget_play
            )
            views.setOnClickPendingIntent(
                R.id.widget_prev, actionIntent(context, "prev", -1, 101)
            )
            views.setOnClickPendingIntent(
                R.id.widget_toggle, actionIntent(context, "toggle", -1, 102)
            )
            views.setOnClickPendingIntent(
                R.id.widget_next, actionIntent(context, "next", -1, 103)
            )

            val rowIds = intArrayOf(
                R.id.sugg_row_0, R.id.sugg_row_1, R.id.sugg_row_2, R.id.sugg_row_3
            )
            val titleIds = intArrayOf(
                R.id.sugg_title_0, R.id.sugg_title_1, R.id.sugg_title_2, R.id.sugg_title_3
            )
            val artistIds = intArrayOf(
                R.id.sugg_artist_0, R.id.sugg_artist_1, R.id.sugg_artist_2, R.id.sugg_artist_3
            )
            val badgeIds = intArrayOf(
                R.id.sugg_badge_0, R.id.sugg_badge_1, R.id.sugg_badge_2, R.id.sugg_badge_3
            )
            val suggestions = try {
                JSONArray(prefs.getString(KEY_SUGGESTIONS, "[]") ?: "[]")
            } catch (_: Exception) {
                JSONArray()
            }
            for (i in 0 until MAX_SUGGESTIONS) {
                if (i < suggestions.length()) {
                    val obj = suggestions.optJSONObject(i)
                    views.setViewVisibility(rowIds[i], View.VISIBLE)
                    views.setTextViewText(titleIds[i], obj?.optString("title") ?: "")
                    views.setTextViewText(artistIds[i], obj?.optString("artist") ?: "")
                    views.setTextViewText(
                        badgeIds[i],
                        if (obj?.optBoolean("online", false) == true) "ONLINE" else "OFFLINE"
                    )
                    views.setOnClickPendingIntent(
                        rowIds[i], actionIntent(context, "suggestion", i, 200 + i)
                    )
                } else {
                    views.setViewVisibility(rowIds[i], View.GONE)
                }
            }

            val openIntent = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            views.setOnClickPendingIntent(
                R.id.widget_root,
                PendingIntent.getActivity(
                    context, 0, openIntent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                )
            )
            manager.updateAppWidget(widgetId, views)
        }
    }
}

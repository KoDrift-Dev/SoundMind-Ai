package com.example.soundmindai

import android.content.Intent
import android.os.Bundle
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : AudioServiceActivity() {
    private var equalizerPlugin: EqualizerPlugin? = null

    companion object {
        /**
         * Live channel to Flutter while the process is alive. The
         * home-screen widget uses it to control playback / play a
         * suggestion WITHOUT bringing the app UI to the front.
         * Null when the process was dead; the widget then cold-starts
         * this activity with the action in the intent instead.
         */
        var widgetChannel: MethodChannel? = null

        /** Widget action that cold-started the app, awaiting Flutter. */
        var pendingWidgetAction: Map<String, Any>? = null
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        captureWidgetAction(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val action = intent.getStringExtra(SoundMindWidgetProvider.EXTRA_ACTION)
            ?: return
        val index = intent.getIntExtra(SoundMindWidgetProvider.EXTRA_INDEX, -1)
        val channel = widgetChannel
        if (channel != null) {
            channel.invokeMethod(
                "widgetAction", mapOf("action" to action, "index" to index)
            )
        } else {
            pendingWidgetAction = mapOf("action" to action, "index" to index)
        }
    }

    private fun captureWidgetAction(intent: Intent?) {
        val action = intent?.getStringExtra(SoundMindWidgetProvider.EXTRA_ACTION)
            ?: return
        val index = intent.getIntExtra(SoundMindWidgetProvider.EXTRA_INDEX, -1)
        pendingWidgetAction = mapOf("action" to action, "index" to index)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        equalizerPlugin = EqualizerPlugin(this, flutterEngine.dartExecutor.binaryMessenger)
        val channel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger, "soundmind/widget"
        )
        widgetChannel = channel
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "updateWidget" -> {
                    SoundMindWidgetProvider.refreshAll(this)
                    result.success(null)
                }
                "getInitialWidgetAction" -> {
                    val pending = pendingWidgetAction
                    pendingWidgetAction = null
                    result.success(pending)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onDestroy() {
        equalizerPlugin?.release()
        equalizerPlugin = null
        // Drop the channel so widget taps cold-start the app instead
        // of invoking a dead engine and doing nothing.
        widgetChannel = null
        super.onDestroy()
    }
}

package com.example.soundmindai

import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : AudioServiceActivity() {
    private var equalizerPlugin: EqualizerPlugin? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        equalizerPlugin = EqualizerPlugin(this, flutterEngine.dartExecutor.binaryMessenger)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "soundmind/widget")
            .setMethodCallHandler { call, result ->
                if (call.method == "updateWidget") {
                    SoundMindWidgetProvider.refreshAll(this)
                    result.success(null)
                } else {
                    result.notImplemented()
                }
            }
    }

    override fun onDestroy() {
        equalizerPlugin?.release()
        equalizerPlugin = null
        super.onDestroy()
    }
}
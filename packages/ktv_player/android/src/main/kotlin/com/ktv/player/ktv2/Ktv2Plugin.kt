package com.ktv.player.ktv2

import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding

class Ktv2Plugin : FlutterPlugin, ActivityAware {
    private var nativePlayerHost: NativeKtvPlayerHost? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        nativePlayerHost =
            NativeKtvPlayerHost(
                binding.applicationContext,
                binding.binaryMessenger,
                binding.textureRegistry,
            )
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        nativePlayerHost?.dispose()
        nativePlayerHost = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        nativePlayerHost?.attachActivity(binding.activity)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        nativePlayerHost?.detachActivity()
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        nativePlayerHost?.attachActivity(binding.activity)
    }

    override fun onDetachedFromActivity() {
        nativePlayerHost?.detachActivity()
    }
}

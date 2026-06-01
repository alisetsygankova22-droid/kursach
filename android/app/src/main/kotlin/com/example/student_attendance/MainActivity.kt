package com.example.student_attendance

import android.content.Context
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val channelName = "student_attendance/local_store"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        val prefs = getSharedPreferences("student_attendance_local_store", Context.MODE_PRIVATE)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "setString" -> {
                        val key = call.argument<String>("key")
                        val value = call.argument<String>("value")

                        if (key == null || value == null) {
                            result.error("INVALID_ARGUMENTS", "key and value are required", null)
                            return@setMethodCallHandler
                        }

                        prefs.edit().putString(key, value).apply()
                        result.success(null)
                    }

                    "getString" -> {
                        val key = call.argument<String>("key")

                        if (key == null) {
                            result.error("INVALID_ARGUMENTS", "key is required", null)
                            return@setMethodCallHandler
                        }

                        result.success(prefs.getString(key, null))
                    }

                    else -> result.notImplemented()
                }
            }
    }
}

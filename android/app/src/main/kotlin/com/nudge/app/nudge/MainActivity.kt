package com.nudge.app.nudge

import android.os.Bundle
import android.view.WindowManager
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// FlutterFragmentActivity: la huella/rostro (local_auth) necesita un FragmentActivity.
class MainActivity : FlutterFragmentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        // Antes de dibujar nada: sin capturas ni vista previa en "recientes".
        applySecure(prefs().getBoolean(KEY_BLOCK, true))
        super.onCreate(savedInstanceState)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "nudge/tor")
            .setMethodCallHandler { call, result -> TorBridge.handle(this, call, result) }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "nudge/secure")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getBlockScreenshots" -> result.success(prefs().getBoolean(KEY_BLOCK, true))
                    "setBlockScreenshots" -> {
                        val on = call.arguments as? Boolean ?: true
                        prefs().edit().putBoolean(KEY_BLOCK, on).commit()
                        applySecure(on || forced)
                        result.success(null)
                    }
                    // Mientras se ve una foto temporal o protegida, sin capturas
                    // aunque el usuario las haya permitido en Seguridad.
                    "forceSecure" -> {
                        forced = call.arguments as? Boolean ?: false
                        applySecure(forced || prefs().getBoolean(KEY_BLOCK, true))
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private var forced = false

    private fun prefs() = getSharedPreferences("nudge_security", MODE_PRIVATE)

    private fun applySecure(on: Boolean) {
        if (on) {
            window.setFlags(WindowManager.LayoutParams.FLAG_SECURE, WindowManager.LayoutParams.FLAG_SECURE)
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
        }
    }

    private companion object {
        const val KEY_BLOCK = "block_screenshots"
    }
}

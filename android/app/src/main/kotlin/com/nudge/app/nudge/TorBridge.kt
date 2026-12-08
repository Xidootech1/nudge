package com.nudge.app.nudge

import android.app.Activity
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.ServiceConnection
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import androidx.localbroadcastmanager.content.LocalBroadcastManager
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import IPtProxy.Controller
import IPtProxy.IPtProxy as Ipt
import IPtProxy.OnTransportEvents
import org.torproject.jni.TorService
import java.io.File
import java.util.concurrent.Executors

/**
 * Tor dentro de la app para el "modo protegido" (ver lib/services/tor_connection.dart).
 *
 * tor-android (Guardian Project, el mismo Tor que usa Orbot) corre como
 * servicio local y abre un puerto SOCKS en 127.0.0.1. Donde Tor está
 * bloqueado, IPtProxy disfraza la conexión: Snowflake (parece una
 * videollamada WebRTC), obfs4 o WebTunnel (parece HTTPS normal).
 *
 * El estado vive aquí y no en la Activity: Tor sigue aunque Android recree
 * la pantalla.
 */
object TorBridge {
    // Puentes Snowflake incluidos en Tor Browser y Orbot.
    private const val SNOWFLAKE_BROKER = "https://1098762253.rsc.cdn77.org/"
    private const val SNOWFLAKE_FRONTS = "app.datapacket.com,www.datapacket.com"
    private const val SNOWFLAKE_ICE =
        "stun:stun.epygi.com:3478,stun:stun.uls.co.za:3478,stun:stun.voipgate.com:3478," +
            "stun:stun.mixvoip.com:3478,stun:stun.telnyx.com:3478,stun:stun.hot-chilli.net:3478," +
            "stun:stun.fitauto.ru:3478,stun:stun.m-online.net:3478"
    private val SNOWFLAKE_BRIDGES = listOf(
        "snowflake 192.0.2.4:80 8838024498816A039FCBBAB14E6F40A0843051FA " +
            "fingerprint=8838024498816A039FCBBAB14E6F40A0843051FA url=$SNOWFLAKE_BROKER " +
            "fronts=$SNOWFLAKE_FRONTS ice=$SNOWFLAKE_ICE utls-imitate=hellorandomizedalpn",
        "snowflake 192.0.2.3:80 2B280B23E1107BB62ABFC40DDCC8824814F80A72 " +
            "fingerprint=2B280B23E1107BB62ABFC40DDCC8824814F80A72 url=$SNOWFLAKE_BROKER " +
            "fronts=$SNOWFLAKE_FRONTS ice=$SNOWFLAKE_ICE utls-imitate=hellorandomizedalpn",
    )
    private val TRANSPORTS = setOf(Ipt.Snowflake, Ipt.Obfs4, Ipt.Webtunnel, Ipt.MeekLite)

    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())

    @Volatile private var service: TorService? = null
    @Volatile private var error: String? = null
    private var bound = false
    private var controller: Controller? = null
    private val started = mutableSetOf<String>()

    private val connection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, binder: IBinder?) {
            service = (binder as? TorService.LocalBinder)?.service
        }

        override fun onServiceDisconnected(name: ComponentName?) {
            service = null
        }
    }

    private val errors = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            error = intent?.getStringExtra(Intent.EXTRA_TEXT) ?: "Tor se detuvo."
        }
    }

    fun handle(activity: Activity, call: MethodCall, result: MethodChannel.Result) {
        val app = activity.applicationContext
        when (call.method) {
            "start" -> run(result) {
                start(
                    app,
                    call.argument<String>("mode") ?: "direct",
                    call.argument<List<String>>("bridges") ?: emptyList(),
                    call.argument<Boolean>("fresh") ?: false,
                )
                null
            }
            "status" -> run(result) { status() }
            "stop" -> run(result) { stop(app); null }
            "restartApp" -> {
                val launch = app.packageManager.getLaunchIntentForPackage(app.packageName)!!
                activity.startActivity(Intent.makeRestartActivityTask(launch.component))
                Runtime.getRuntime().exit(0)
            }
            else -> result.notImplemented()
        }
    }

    /** Todo lo de Tor fuera del hilo principal; la respuesta vuelve a él. */
    private fun run(result: MethodChannel.Result, block: () -> Any?) {
        worker.execute {
            try {
                val value = block()
                main.post { result.success(value) }
            } catch (e: Exception) {
                main.post { result.error("tor", e.message ?: e.toString(), null) }
            }
        }
    }

    private fun start(app: Context, mode: String, custom: List<String>, fresh: Boolean) {
        if (bound && !fresh) return // ya arrancó (por ejemplo, tras un reinicio en caliente)
        stop(app)
        error = null

        val bridges = when (mode) {
            "snowflake" -> SNOWFLAKE_BRIDGES
            "custom" -> custom.ifEmpty { throw IllegalArgumentException("No hay puentes guardados.") }
            else -> emptyList()
        }

        val torrc = StringBuilder()
            .appendLine("ClientOnly 1")
            .appendLine("AvoidDiskWrites 1")
            // Rechaza pedidos SOCKS que ya traen una IP: así una consulta DNS
            // hecha fuera de Tor falla en vez de delatar al usuario.
            .appendLine("SafeSocks 1")
        if (bridges.isNotEmpty()) {
            val ipt = controller ?: Ipt.newController(
                File(app.cacheDir, "ipt").apply { mkdirs() }.absolutePath,
                false, false, "ERROR", Events,
            ).also {
                it.snowflakeBrokerUrl = SNOWFLAKE_BROKER
                it.snowflakeFrontDomains = SNOWFLAKE_FRONTS
                it.snowflakeIceServers = SNOWFLAKE_ICE
                controller = it
            }
            torrc.appendLine("UseBridges 1")
            for (transport in bridges.map { it.substringBefore(' ') }.filter { it in TRANSPORTS }.toSet()) {
                ipt.start(transport, "")
                started += transport
                torrc.appendLine("ClientTransportPlugin $transport socks5 127.0.0.1:${ipt.port(transport)}")
            }
            bridges.forEach { torrc.appendLine("Bridge $it") }
        }
        TorService.getTorrc(app).writeText(torrc.toString())

        LocalBroadcastManager.getInstance(app)
            .registerReceiver(errors, IntentFilter(TorService.ACTION_ERROR))
        main.post { app.bindService(Intent(app, TorService::class.java), connection, Context.BIND_AUTO_CREATE) }
        bound = true
    }

    private fun status(): Map<String, Any?> {
        val tor = service
        val phase = tor?.getInfo("status/bootstrap-phase") ?: ""
        val progress = Regex("PROGRESS=(\\d+)").find(phase)?.groupValues?.get(1)?.toInt() ?: 0
        val port = if (progress >= 100) tor?.socksPort ?: 0 else 0
        return mapOf("progress" to progress, "socksPort" to port, "error" to error)
    }

    private fun stop(app: Context) {
        if (bound) {
            main.post { runCatching { app.unbindService(connection) } }
            LocalBroadcastManager.getInstance(app).unregisterReceiver(errors)
            bound = false
        }
        service = null
        started.forEach { controller?.stop(it) }
        started.clear()
    }

    private object Events : OnTransportEvents {
        override fun connected(name: String?) {}
        override fun error(name: String?, error: Exception?) {} // Snowflake reintenta solo
        override fun stopped(name: String?, error: Exception?) {
            if (error != null) TorBridge.error = "$name: ${error.message}"
        }
    }
}

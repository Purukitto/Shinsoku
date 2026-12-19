package xyz.purukitto.shinsoku

import android.app.Application
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import xyz.purukitto.shinsoku.browser.Browser

/**
 * Starts Flutter with the process instead of with the window. Dart, and the
 * Rust engine it holds, then keep running after the activity closes, for as
 * long as [DownloadService] keeps the process in the foreground.
 */
class ShinsokuApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        val engine = FlutterEngine(this)
        val messenger = engine.dartExecutor.binaryMessenger

        MethodChannel(messenger, "shinsoku/storage").setMethodCallHandler { call, result ->
            when (call.method) {
                // The shared Download folder people see in their file manager.
                // The engine writes by path, and this is the only API that
                // returns it as one; since Android 11 the app may create files
                // there without a storage permission.
                "downloadsDir" -> result.success(Storage.downloadsDir().absolutePath)
                "hiddenDir" -> result.success(Storage.hiddenDir(this).absolutePath)
                "granted" -> result.success(Storage.granted(this, call.arguments as String))
                "release" -> {
                    Storage.release(this, call.arguments as String)
                    result.success(null)
                }
                "exists" -> result.success(Storage.exists(this, call.arguments as String))
                "open" -> result.success(
                    Storage.open(this, call.argument<String>("path")!!, call.argument<String>("name")!!),
                )
                // copying a large file takes a while: off the main thread
                "moveInto" -> background(result) {
                    Storage.moveInto(this, call.argument("src")!!, call.argument("tree")!!, call.argument("rel") ?: "")
                }
                "moveTo" -> background(result) {
                    Storage.moveTo(this, call.argument("src")!!, call.argument("dir")!!)
                }
                else -> result.notImplemented()
            }
        }
        val network = MethodChannel(messenger, "shinsoku/network")
        val watch = NetworkWatch(this, network)
        network.setMethodCallHandler { call, result ->
            when (call.method) {
                "state" -> result.success(watch.state())
                else -> result.notImplemented()
            }
        }
        MethodChannel(messenger, "shinsoku/downloads").setMethodCallHandler { call, result ->
            DownloadService.handle(this, call, result)
        }

        Browser.init(this, engine)

        engine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
        FlutterEngineCache.getInstance().put(ENGINE_ID, engine)
    }

    private val main = Handler(Looper.getMainLooper())

    /** Runs [work] on a thread of its own and answers [result] with what it returns. */
    private fun background(result: MethodChannel.Result, work: () -> Any?) {
        Thread {
            try {
                val value = work()
                main.post { result.success(value) }
            } catch (e: Exception) {
                main.post { result.error("failed", e.message ?: e.toString(), null) }
            }
        }.start()
    }

    companion object {
        const val ENGINE_ID = "main"
    }
}

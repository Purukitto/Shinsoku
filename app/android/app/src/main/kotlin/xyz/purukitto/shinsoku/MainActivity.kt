package xyz.purukitto.shinsoku

import android.Manifest
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.view.textclassifier.TextClassifier
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    // The engine ShinsokuApplication started; it outlives this activity.
    override fun getCachedEngineId(): String = ShinsokuApplication.ENGINE_ID

    private var links: MethodChannel? = null

    // A link another app sent, until Dart takes it.
    private var pendingLink: String? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        // Asking needs a window, so this channel lives only as long as one.
        MethodChannel(messenger, PERMISSIONS).setMethodCallHandler { call, result ->
            when (call.method) {
                "notifications" -> {
                    askForNotifications()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        // Installing an update opens Android's installer over this window.
        MethodChannel(messenger, UPDATE).setMethodCallHandler { call, result ->
            when (call.method) {
                "abi" -> result.success(Build.SUPPORTED_ABIS.firstOrNull { it in RELEASED_ABIS })
                "install" -> result.success(install(call.arguments as String))
                else -> result.notImplemented()
            }
        }
        // Links arrive with this activity, and the clipboard can be read only
        // while it has focus.
        links = MethodChannel(messenger, LINKS).apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "take" -> {
                        result.success(pendingLink)
                        pendingLink = null
                    }
                    "clip" -> result.success(clipInfo())
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, PERMISSIONS).setMethodCallHandler(null)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, UPDATE).setMethodCallHandler(null)
        links?.setMethodCallHandler(null)
        links = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Recreated after the process was killed, it would offer the same link again.
        if (savedInstanceState == null) receive(intent)
    }

    // singleTask: a link shared while Shinsoku is open comes to the running activity.
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        receive(intent)
    }

    private fun receive(intent: Intent?) {
        if (intent == null) return
        // reopened from Recents, which hands back the intent that first started it
        if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return
        val text = when (intent.action) {
            Intent.ACTION_SEND -> intent.getCharSequenceExtra(Intent.EXTRA_TEXT)?.toString()
            Intent.ACTION_VIEW -> intent.dataString
            else -> null
        }
        if (text.isNullOrBlank()) return
        pendingLink = text
        links?.invokeMethod("ready", null)
    }

    // Describes the clip without reading it, which would show Android's
    // "pasted from your clipboard" notice for every check.
    private fun clipInfo(): Map<String, Any>? {
        val clip = getSystemService(ClipboardManager::class.java).primaryClipDescription ?: return null
        val noLink = Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
            clip.classificationStatus == ClipDescription.CLASSIFICATION_COMPLETE &&
            clip.getConfidenceScore(TextClassifier.TYPE_URL) == 0f
        return mapOf(
            "stamp" to clip.timestamp,
            "text" to clip.hasMimeType("text/*"),
            "noLink" to noLink,
        )
    }

    // Android 13 and later ask before an app may post notifications. Without
    // it downloads still run in the background; only the progress is hidden.
    private fun askForNotifications() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        if (checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) return
        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 0)
    }

    // Hands a downloaded and checked update to Android's installer, which
    // asks before it installs. Shinsoku first needs leave to install apps (the
    // foss build asks for it; Play updates its own build): the first time,
    // Android's page for that opens instead, and Install is tapped again after.
    private fun install(path: String): String {
        if (!packageManager.canRequestPackageInstalls()) {
            startActivity(
                Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName")),
            )
            return "permission"
        }
        val uri = FileProvider.getUriForFile(this, "$packageName.files", File(path))
        startActivity(
            Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, "application/vnd.android.package-archive")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION),
        )
        return "started"
    }

    private companion object {
        const val PERMISSIONS = "shinsoku/permissions"
        const val LINKS = "shinsoku/links"
        const val UPDATE = "shinsoku/update"

        // the ABIs each release has an APK for (release.yml, --split-per-abi)
        val RELEASED_ABIS = setOf("arm64-v8a", "armeabi-v7a", "x86_64")
    }
}

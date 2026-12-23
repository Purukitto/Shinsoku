package xyz.purukitto.shinsoku

import android.Manifest
import android.app.KeyguardManager
import android.content.ActivityNotFoundException
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.DocumentsContract
import android.provider.Settings
import android.view.textclassifier.TextClassifier
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import xyz.purukitto.shinsoku.browser.Browser

class MainActivity : FlutterActivity() {
    // The engine ShinsokuApplication started; it outlives this activity.
    override fun getCachedEngineId(): String = ShinsokuApplication.ENGINE_ID

    private var links: MethodChannel? = null

    // A link another app sent, until Dart takes it.
    private var pendingLink: String? = null

    // Waiting for the folder picker, or for the lock screen to confirm it's
    // the phone's owner.
    private var pendingFolder: MethodChannel.Result? = null
    private var pendingConfirm: MethodChannel.Result? = null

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
        // Android's folder picker, and the lock screen, open over this window.
        MethodChannel(messenger, FOLDERS).setMethodCallHandler { call, result ->
            when (call.method) {
                "pick" -> pickFolder(call.arguments as String?, result)
                "confirm" -> confirmOwner(call.arguments as String?, result)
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
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, FOLDERS).setMethodCallHandler(null)
        links?.setMethodCallHandler(null)
        links = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // the browser's tabs show their dialogs and pickers over this window
        Browser.attach(this)
        // Recreated after the process was killed, it would offer the same link again.
        if (savedInstanceState == null) receive(intent)
    }

    override fun onStart() {
        super.onStart()
        Browser.visible(true)
    }

    // a page doesn't play on once the app is out of sight
    override fun onStop() {
        Browser.visible(false)
        super.onStop()
    }

    override fun onDestroy() {
        Browser.detach(this)
        super.onDestroy()
    }

    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        // a video full screen in the browser closes first
        if (Browser.inFullscreen) Browser.leaveFullscreen() else super.onBackPressed()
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

    private fun pickFolder(initial: String?, result: MethodChannel.Result) {
        pendingFolder?.success(null)
        pendingFolder = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).addFlags(
            Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION,
        )
        initial?.let { intent.putExtra(DocumentsContract.EXTRA_INITIAL_URI, Uri.parse(it)) }
        try {
            startActivityForResult(intent, PICK_FOLDER)
        } catch (e: ActivityNotFoundException) {
            pendingFolder = null
            result.error("unavailable", "No folder picker on this phone", null)
        }
    }

    // Asks for the screen lock (PIN, pattern or fingerprint) before showing a
    // saved password. A phone with no screen lock has nothing to ask for.
    private fun confirmOwner(reason: String?, result: MethodChannel.Result) {
        val keyguard = getSystemService(KeyguardManager::class.java)
        if (!keyguard.isDeviceSecure) {
            result.success(true)
            return
        }
        pendingConfirm?.success(false)
        pendingConfirm = result
        @Suppress("DEPRECATION")
        val intent = keyguard.createConfirmDeviceCredentialIntent("Shinsoku", reason)
        if (intent == null) {
            pendingConfirm = null
            result.success(true)
        } else {
            startActivityForResult(intent, CONFIRM_OWNER)
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        when (requestCode) {
            PICK_FOLDER -> {
                val result = pendingFolder ?: return
                pendingFolder = null
                val tree = data?.data
                if (resultCode != RESULT_OK || tree == null) {
                    result.success(null)
                    return
                }
                try {
                    result.success(Storage.adopt(this, tree))
                } catch (e: Exception) {
                    result.error("failed", e.message, null)
                }
            }
            Browser.FILES -> Browser.filesChosen(resultCode, data)
            CONFIRM_OWNER -> {
                pendingConfirm?.success(resultCode == RESULT_OK)
                pendingConfirm = null
            }
        }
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
        const val FOLDERS = "shinsoku/folders"
        const val PICK_FOLDER = 41
        const val CONFIRM_OWNER = 42

        // the ABIs each release has an APK for (release.yml, --split-per-abi)
        val RELEASED_ABIS = setOf("arm64-v8a", "armeabi-v7a", "x86_64")
    }
}

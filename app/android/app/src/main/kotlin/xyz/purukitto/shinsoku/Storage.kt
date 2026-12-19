package xyz.purukitto.shinsoku

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Environment
import android.os.storage.StorageManager
import android.provider.DocumentsContract
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import java.io.File
import java.security.MessageDigest

/**
 * Where downloads are saved on Android.
 *
 * The engine writes files by path. Since Android 11 an app may create files by
 * path in the shared Download and Documents folders (and media in the media
 * folders) without a storage permission, but anywhere else, and anywhere on a
 * memory card, only through the folder picker, which hands back a content
 * link rather than a path. So a picked folder is used one of two ways:
 *
 * - **direct**: it maps to a path the app may write, and the engine saves
 *   there as on desktop;
 * - **moved**: the engine saves into a staging folder of the app's own, on the
 *   same storage, and the finished file is moved in through the picker's grant
 *   ([moveInto]).
 */
object Storage {
    /** The shared Download folder people see in their file manager. */
    @Suppress("DEPRECATION")
    fun downloadsDir(): File = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)

    /**
     * Shinsoku's own storage, which no other app may read and which the
     * gallery skips: the hidden download folder. It goes with the app.
     */
    fun hiddenDir(context: Context): File {
        val dir = File(context.getExternalFilesDir(null) ?: context.filesDir, "Hidden")
        dir.mkdirs()
        File(dir, ".nomedia").takeIf { !it.exists() }?.createNewFile()
        return dir
    }

    /** Takes lasting access to a folder the picker returned and says how to use it. */
    fun adopt(context: Context, tree: Uri): Map<String, Any?> {
        val flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
        context.contentResolver.takePersistableUriPermission(tree, flags)
        val path = pathOf(context, tree)
        val direct = path != null && writable(File(path))
        return mapOf(
            "tree" to tree.toString(),
            "path" to if (direct) path else staging(context, tree).absolutePath,
            "direct" to direct,
            "label" to (path ?: label(tree)),
        )
    }

    /** Lets go of a folder no longer used, so the grant doesn't linger. */
    fun release(context: Context, tree: String) {
        try {
            val flags = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
            context.contentResolver.releasePersistableUriPermission(Uri.parse(tree), flags)
        } catch (e: SecurityException) {
            // already gone
        }
    }

    /** Whether the grant for [tree] is still held (a reinstall drops it). */
    fun granted(context: Context, tree: String): Boolean =
        context.contentResolver.persistedUriPermissions.any { it.uri.toString() == tree && it.isWritePermission }

    /**
     * The file path a picked folder stands for, on the phone's own storage or
     * a memory card; null for folders of other apps' providers.
     */
    fun pathOf(context: Context, tree: Uri): String? {
        val id = try {
            DocumentsContract.getTreeDocumentId(tree)
        } catch (e: IllegalArgumentException) {
            return null
        }
        return when (tree.authority) {
            "com.android.externalstorage.documents" -> {
                val volume = id.substringBefore(':')
                val rel = id.substringAfter(':', "")
                val root = if (volume.equals("primary", ignoreCase = true)) {
                    @Suppress("DEPRECATION")
                    Environment.getExternalStorageDirectory()
                } else {
                    context.getSystemService(StorageManager::class.java).storageVolumes
                        .firstOrNull { it.uuid.equals(volume, ignoreCase = true) }
                        ?.directory
                } ?: return null
                if (rel.isEmpty()) root.absolutePath else File(root, rel).absolutePath
            }
            "com.android.providers.downloads.documents" -> when {
                id == "downloads" -> downloadsDir().absolutePath
                id.startsWith("raw:") -> id.removePrefix("raw:")
                else -> null
            }
            else -> null
        }
    }

    /** A short name for a folder with no path: its last part. */
    private fun label(tree: Uri): String {
        val id = try {
            DocumentsContract.getTreeDocumentId(tree)
        } catch (e: IllegalArgumentException) {
            return tree.toString()
        }
        return id.substringAfter(':').ifEmpty { id }
    }

    /** Whether the app may create files in [dir] by path. */
    private fun writable(dir: File): Boolean = try {
        dir.mkdirs()
        val probe = File(dir, ".shinsoku-${System.nanoTime()}")
        probe.createNewFile().also { probe.delete() }
    } catch (e: Exception) {
        false
    }

    /** The app's own folder a moved folder's downloads are saved in first. */
    private fun staging(context: Context, tree: Uri): File {
        val digest = MessageDigest.getInstance("SHA-1").digest(tree.toString().toByteArray())
        val name = digest.take(6).joinToString("") { "%02x".format(it) }
        val base = context.getExternalFilesDir("staging") ?: File(context.filesDir, "staging")
        return File(base, name).apply { mkdirs() }
    }

    /**
     * Moves finished file [src] into picked folder [tree], under [relDir] (a
     * category subfolder, or ""). A plain rename when Android allows it, else
     * a copy through the picker's grant. A name already there gets ` (1)`.
     * Returns the file's new path or content link, the folder to show for it,
     * and its name there.
     */
    fun moveInto(context: Context, src: String, tree: String, relDir: String): Map<String, String> {
        val from = File(src)
        require(from.isFile) { "The finished file is gone" }
        val treeUri = Uri.parse(tree)
        val folderPath = pathOf(context, treeUri)?.let { if (relDir.isEmpty()) it else File(it, relDir).absolutePath }

        // same storage and allowed by path (media into a media folder): no copy
        if (folderPath != null) {
            val dir = File(folderPath)
            dir.mkdirs()
            val to = freeFile(dir, from.name)
            if (from.renameTo(to)) {
                MediaScannerConnection.scanFile(context, arrayOf(to.absolutePath), null, null)
                return mapOf("path" to to.absolutePath, "dir" to dir.absolutePath, "name" to to.name)
            }
        }

        val resolver = context.contentResolver
        var parent = DocumentsContract.buildDocumentUriUsingTree(treeUri, DocumentsContract.getTreeDocumentId(treeUri))
        for (part in relDir.split('/').filter { it.isNotEmpty() }) {
            parent = childDir(context, treeUri, parent, part)
        }
        val doc = DocumentsContract.createDocument(resolver, parent, mimeOf(from.name), from.name)
            ?: error("Can’t create the file in that folder")
        try {
            resolver.openOutputStream(doc, "w").use { out ->
                requireNotNull(out) { "Can’t write in that folder" }
                from.inputStream().use { it.copyTo(out, 1 shl 20) }
            }
        } catch (e: Exception) {
            DocumentsContract.deleteDocument(resolver, doc)
            throw e
        }
        from.delete()
        val name = displayName(context, doc) ?: from.name
        return mapOf("path" to doc.toString(), "dir" to (folderPath ?: label(treeUri)), "name" to name)
    }

    /** Moves finished file [src] into folder [dir] by path, as out of the hidden folder. */
    fun moveTo(context: Context, src: String, dir: String): Map<String, String> {
        val from = File(src)
        require(from.isFile) { "The finished file is gone" }
        val folder = File(dir).apply { mkdirs() }
        val to = freeFile(folder, from.name)
        if (!from.renameTo(to)) {
            from.copyTo(to)
            from.delete()
        }
        MediaScannerConnection.scanFile(context, arrayOf(to.absolutePath), null, null)
        return mapOf("path" to to.absolutePath, "dir" to folder.absolutePath, "name" to to.name)
    }

    private fun childDir(context: Context, tree: Uri, parent: Uri, name: String): Uri {
        val resolver = context.contentResolver
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, DocumentsContract.getDocumentId(parent))
        resolver.query(
            children,
            arrayOf(
                DocumentsContract.Document.COLUMN_DOCUMENT_ID,
                DocumentsContract.Document.COLUMN_DISPLAY_NAME,
                DocumentsContract.Document.COLUMN_MIME_TYPE,
            ),
            null,
            null,
            null,
        )?.use { c ->
            while (c.moveToNext()) {
                if (c.getString(1) == name && c.getString(2) == DocumentsContract.Document.MIME_TYPE_DIR) {
                    return DocumentsContract.buildDocumentUriUsingTree(tree, c.getString(0))
                }
            }
        }
        return DocumentsContract.createDocument(resolver, parent, DocumentsContract.Document.MIME_TYPE_DIR, name)
            ?: error("Can’t make folder $name")
    }

    private fun displayName(context: Context, doc: Uri): String? =
        context.contentResolver.query(doc, arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME), null, null, null)
            ?.use { if (it.moveToFirst()) it.getString(0) else null }

    /** [name] in [dir], or `name (1).ext` and so on when it's taken. */
    private fun freeFile(dir: File, name: String): File {
        var file = File(dir, name)
        val stem = name.substringBeforeLast('.', name)
        val ext = if (name.contains('.')) "." + name.substringAfterLast('.') else ""
        var n = 1
        while (file.exists()) file = File(dir, "$stem ($n)$ext").also { n++ }
        return file
    }

    fun mimeOf(name: String): String =
        MimeTypeMap.getSingleton().getMimeTypeFromExtension(name.substringAfterLast('.', "").lowercase())
            ?: "application/octet-stream"

    /** A link other apps may open [path] by: a file, or a content link as is. */
    fun shareable(context: Context, path: String): Uri? =
        if (path.startsWith("content://")) {
            Uri.parse(path)
        } else {
            try {
                FileProvider.getUriForFile(context, "${context.packageName}.files", File(path))
            } catch (e: IllegalArgumentException) {
                null // outside the folders the provider shares
            }
        }

    /** Opens a finished download in the app for its type; false when none takes it. */
    fun open(context: Context, path: String, name: String): Boolean {
        val uri = shareable(context, path) ?: return false
        val intent = Intent(Intent.ACTION_VIEW)
            .setDataAndType(uri, mimeOf(name))
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        return try {
            context.startActivity(Intent.createChooser(intent, null).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            true
        } catch (e: ActivityNotFoundException) {
            false
        }
    }

    /** Whether a finished download is still where it was saved. */
    fun exists(context: Context, path: String): Boolean =
        if (path.startsWith("content://")) {
            try {
                context.contentResolver.query(Uri.parse(path), arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID), null, null, null)
                    ?.use { it.count > 0 } ?: false
            } catch (e: Exception) {
                false
            }
        } else {
            File(path).exists()
        }
}

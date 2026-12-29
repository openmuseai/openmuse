package com.openmuseai.mobile

import android.app.Activity
import android.content.ClipData
import android.content.Intent
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.Locale
import java.util.concurrent.Executors

/** System capture and scoped selection only. No library scan or persistent grant. */
internal class TurnMediaPicker(private val activity: Activity) {
    private val worker = Executors.newSingleThreadExecutor()
    private val root = File(activity.cacheDir, "om-inputs").apply { mkdirs() }
    private var callback: MethodChannel.Result? = null
    private var camera: File? = null
    private var limit = 1
    private val code = 58304

    fun register(engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, "io.openmuse/turn_media")
            .setMethodCallHandler { call, result ->
                if (call.method == "historyDirectory") {
                    return@setMethodCallHandler result.success(File(activity.noBackupFilesDir, "turns-v1").path)
                }
                if (callback != null) return@setMethodCallHandler result.error("BUSY", null, null)
                if (call.method !in listOf("camera", "media")) return@setMethodCallHandler result.notImplemented()
                callback = result
                limit = (call.arguments as? Int ?: 1).coerceIn(1, 10)
                try {
                    val intent = if (call.method == "camera") {
                        val file = File.createTempFile("capture-", ".jpg", root)
                        camera = file
                        val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.fileprovider", file)
                        Intent(MediaStore.ACTION_IMAGE_CAPTURE).apply {
                            putExtra(MediaStore.EXTRA_OUTPUT, uri)
                            clipData = ClipData.newRawUri("image", uri)
                            addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION or Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                    } else if (Build.VERSION.SDK_INT >= 33) {
                        Intent(MediaStore.ACTION_PICK_IMAGES).apply {
                            if (limit > 1) putExtra(MediaStore.EXTRA_PICK_IMAGES_MAX, limit)
                        }
                    } else {
                        Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            type = "*/*"
                            addCategory(Intent.CATEGORY_OPENABLE)
                            putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("image/*", "video/*"))
                            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, limit > 1)
                        }
                    }
                    activity.startActivityForResult(intent, code)
                } catch (_: Exception) {
                    camera?.delete(); camera = null; callback = null
                    result.error("UNAVAILABLE", null, null)
                }
            }
    }

    fun receive(request: Int, result: Int, data: Intent?): Boolean {
        if (request != code) return false
        val cb = callback ?: return true
        val capture = camera
        camera = null
        if (result != Activity.RESULT_OK) {
            capture?.delete(); callback = null; cb.success(null); return true
        }
        val uris = data?.clipData?.let { clip ->
            List(clip.itemCount) { clip.getItemAt(it).uri }
        } ?: listOfNotNull(data?.data)
        worker.execute {
            val created = mutableListOf<File>()
            try {
                val rows = if (capture != null) {
                    created.add(capture)
                    require(capture.length() in 1L..(64L shl 20))
                    listOf(mapOf("path" to capture.path))
                } else uris.distinct().take(limit).map { copy(it, created) }
                activity.runOnUiThread {
                    if (callback === cb) { callback = null; cb.success(rows) }
                    else created.forEach { it.delete() }
                }
            } catch (_: Exception) {
                created.forEach { it.delete() }
                activity.runOnUiThread {
                    if (callback === cb) { callback = null; cb.error("UNAVAILABLE", null, null) }
                }
            }
        }
        return true
    }

    private fun copy(uri: Uri, created: MutableList<File>): Map<String,String> {
        require(uri.scheme == "content" && uri.authority != "${activity.packageName}.fileprovider")
        val resolver = activity.contentResolver
        val type = requireNotNull(resolver.getType(uri))
        require(type.startsWith("image/") || type.startsWith("video/"))
        val ext = requireNotNull(MimeTypeMap.getSingleton().getExtensionFromMimeType(type))
        val file = File.createTempFile("selected-", ".$ext", root)
        created.add(file)
        val previous = created.sumOf { it.length() }
        requireNotNull(resolver.openInputStream(uri)).use { source ->
            file.outputStream().use { out ->
                val bytes = ByteArray(65536)
                var size = 0L
                while (true) {
                    val n = source.read(bytes)
                    if (n < 0) break
                    size += n
                    require(size <= (64L shl 20) && previous + size <= (128L shl 20))
                    out.write(bytes, 0, n)
                }
                require(size > 0)
            }
        }
        val row = mutableMapOf("path" to file.path, "id" to uri.toString())
        if (type.startsWith("video/")) {
            val reader = MediaMetadataRetriever()
            try {
                reader.setDataSource(file.path)
                val seconds = (reader.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull() ?: 0L)/1000
                row["duration"] = String.format(Locale.ROOT, "%d:%02d", seconds/60, seconds%60)
                val preview = if (Build.VERSION.SDK_INT >= 27) reader.getScaledFrameAtTime(0, MediaMetadataRetriever.OPTION_CLOSEST_SYNC, 240, 240) else reader.frameAtTime
                preview?.let {
                    val thumb = File.createTempFile("preview-", ".jpg", root)
                    created.add(thumb)
                    thumb.outputStream().use { out -> it.compress(android.graphics.Bitmap.CompressFormat.JPEG, 85, out) }
                    it.recycle()
                    row["thumbnail"] = thumb.path
                }
            } finally { reader.release() }
        }
        return row
    }
    fun close() {
        camera?.delete(); callback?.success(null); callback = null; worker.shutdown()
    }
}

package dev.selfhold.shard

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import android.webkit.MimeTypeMap
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContract
import androidx.fragment.app.FragmentActivity
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

/**
 * "Save as" on Android: the system picker (Storage Access Framework) gives a
 * document to write; the file, already downloaded into the app's cache, is
 * copied there. Big files never pass through Dart.
 *
 * Methods: pick(name) -> uri or null; write(uri, path); discard(uri).
 */
class SaveFile(private val activity: FragmentActivity) : MethodChannel.MethodCallHandler {
    private val worker = Executors.newSingleThreadExecutor()
    private var pending: MethodChannel.Result? = null

    // Registered while the activity is created, as the result API requires.
    private val launcher: ActivityResultLauncher<String> = activity.registerForActivityResult(CreateDocument()) { uri ->
        pending?.success(uri?.toString())
        pending = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "pick" -> {
                pending?.success(null) // a picker left open: that one is cancelled
                pending = result
                try {
                    launcher.launch(call.argument<String>("name") ?: "file")
                } catch (t: Throwable) {
                    pending = null
                    result.error("save", t.message, null)
                }
            }
            "write" -> {
                val uri = Uri.parse(call.argument<String>("uri"))
                val path = call.argument<String>("path") ?: ""
                worker.execute {
                    try {
                        val out = activity.contentResolver.openOutputStream(uri, "wt") ?: error("cannot write there")
                        out.use { o -> File(path).inputStream().use { it.copyTo(o, 1 shl 16) } }
                        activity.runOnUiThread { result.success(null) }
                    } catch (t: Throwable) {
                        activity.runOnUiThread { result.error("save", t.message, null) }
                    }
                }
            }
            "discard" -> {
                val uri = Uri.parse(call.argument<String>("uri"))
                worker.execute {
                    runCatching { DocumentsContract.deleteDocument(activity.contentResolver, uri) }
                    activity.runOnUiThread { result.success(null) }
                }
            }
            else -> result.notImplemented()
        }
    }

    /** ACTION_CREATE_DOCUMENT with the MIME type taken from the name. */
    private class CreateDocument : ActivityResultContract<String, Uri?>() {
        override fun createIntent(context: Context, input: String): Intent {
            val ext = input.substringAfterLast('.', "").lowercase()
            val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext) ?: "application/octet-stream"
            return Intent(Intent.ACTION_CREATE_DOCUMENT)
                .addCategory(Intent.CATEGORY_OPENABLE)
                .setType(mime)
                .putExtra(Intent.EXTRA_TITLE, input)
        }

        override fun parseResult(resultCode: Int, intent: Intent?): Uri? =
            if (resultCode == android.app.Activity.RESULT_OK) intent?.data else null
    }
}

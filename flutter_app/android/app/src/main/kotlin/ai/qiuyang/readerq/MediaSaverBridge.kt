package ai.qiuyang.readerq

import android.content.ContentValues
import android.content.Context
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

/**
 * Saves generated PNG visual diagrams directly into the Android system gallery
 * (`Pictures/ReaderQ`) via MediaStore with zero dangerous storage permissions on API 29+.
 */
object MediaSaverBridge {
    private const val CHANNEL_NAME = "ai.qiuyang.readerq/media_saver"

    private val executor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var channel: MethodChannel? = null

    fun configure(context: Context, messenger: BinaryMessenger) {
        val appContext = context.applicationContext
        val ch = MethodChannel(messenger, CHANNEL_NAME)
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "saveImageToPhotos" -> {
                    val args = call.arguments as? Map<*, *>
                    val path = (args?.get("path") as? String)?.trim().orEmpty()
                    val fileName = (args?.get("fileName") as? String)?.trim().orEmpty()
                    saveImage(appContext, path, fileName, result)
                }
                else -> result.notImplemented()
            }
        }
        channel = ch
    }

    fun detach() {
        channel?.setMethodCallHandler(null)
        channel = null
    }

    private fun saveImage(
        context: Context,
        path: String,
        requestedFileName: String,
        result: MethodChannel.Result,
    ) {
        if (path.isEmpty()) {
            result.success(mapOf("ok" to false, "error" to "图片路径为空"))
            return
        }
        val source = File(path)
        if (!source.exists() || !source.isFile) {
            result.success(mapOf("ok" to false, "error" to "找不到本地图片文件"))
            return
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            result.success(mapOf("ok" to false, "error" to "当前系统版本请通过系统文件选择器保存"))
            return
        }

        val safeName = sanitizeFileName(
            requestedFileName.ifEmpty { "ReaderQ_${System.currentTimeMillis()}.png" }
        )

        executor.execute {
            val resolver = context.contentResolver
            var insertedUri: android.net.Uri? = null
            try {
                val values = ContentValues().apply {
                    put(MediaStore.Images.Media.DISPLAY_NAME, safeName)
                    put(MediaStore.Images.Media.MIME_TYPE, "image/png")
                    put(
                        MediaStore.Images.Media.RELATIVE_PATH,
                        "${Environment.DIRECTORY_PICTURES}/ReaderQ",
                    )
                    put(MediaStore.Images.Media.IS_PENDING, 1)
                }
                val uri = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
                    ?: throw IllegalStateException("MediaStore 未返回目标 URI")
                insertedUri = uri

                val out = resolver.openOutputStream(uri)
                    ?: throw IllegalStateException("无法打开相册写入流")
                out.use { outputStream ->
                    source.inputStream().use { inputStream ->
                        inputStream.copyTo(outputStream)
                    }
                }

                val finalizeValues = ContentValues().apply {
                    put(MediaStore.Images.Media.IS_PENDING, 0)
                }
                resolver.update(uri, finalizeValues, null, null)

                mainHandler.post {
                    result.success(mapOf("ok" to true, "uri" to uri.toString()))
                }
            } catch (e: Exception) {
                if (insertedUri != null) {
                    try {
                        resolver.delete(insertedUri, null, null)
                    } catch (_: Exception) {
                    }
                }
                mainHandler.post {
                    result.success(mapOf("ok" to false, "error" to (e.message ?: "保存失败")))
                }
            }
        }
    }

    private fun sanitizeFileName(raw: String): String {
        val cleaned = raw.replace(Regex("[\\\\/:*?\"<>|\\s]+"), "_").trim('_')
        val base = cleaned.ifEmpty { "ReaderQ_${System.currentTimeMillis()}" }
        return if (base.lowercase().endsWith(".png")) base else "$base.png"
    }
}

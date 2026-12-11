package pdfnoapp.ocr

import android.graphics.BitmapFactory
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.japanese.JapaneseTextRecognizerOptions
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

internal fun registerOcr(messenger: BinaryMessenger): MethodChannel {
    val channel = MethodChannel(
        messenger,
        "pdfnoapp/ocr",
        io.flutter.plugin.common.StandardMethodCodec.INSTANCE,
        messenger.makeBackgroundTaskQueue(),
    )
    channel.setMethodCallHandler { call, result ->
        when (call.method) {
            "isAvailable" -> result.success(true)
            "recognize" -> {
                val path = call.argument<String>("imagePath")
                if (path.isNullOrBlank()) {
                    result.error("invalid_image", "画像のファイルパスが必要です。", null)
                    return@setMethodCallHandler
                }
                try {
                    result.success(recognize(path))
                } catch (_: InterruptedException) {
                    Thread.currentThread().interrupt()
                    result.error("ocr_failed", "日本語 OCR が中断されました。", null)
                } catch (_: Exception) {
                    result.error("ocr_failed", "画像を読み込めないか、日本語 OCR に失敗しました。", null)
                }
            }
            else -> result.notImplemented()
        }
    }
    return channel
}

private fun recognize(path: String): Map<String, Any> {
    // Decode in stored pixel orientation, the same coordinate basis as Vision.
    val bitmap = BitmapFactory.decodeFile(path) ?: throw IllegalArgumentException()
    try {
        val recognizer = TextRecognition.getClient(JapaneseTextRecognizerOptions.Builder().build())
        try {
            val text = Tasks.await(recognizer.process(InputImage.fromBitmap(bitmap, 0)))
            val blocks = text.textBlocks.flatMap { block ->
                block.lines.mapNotNull { line ->
                    val corners = line.cornerPoints ?: return@mapNotNull null
                    if (corners.size != 4) return@mapNotNull null
                    mapOf(
                        "text" to line.text,
                        "corners" to corners.map { listOf(it.x, it.y) },
                        "confidence" to line.confidence.toDouble(),
                        "direction" to "unknown",
                    )
                }
            }
            return mapOf("blocks" to blocks)
        } finally {
            recognizer.close()
        }
    } finally {
        bitmap.recycle()
    }
}

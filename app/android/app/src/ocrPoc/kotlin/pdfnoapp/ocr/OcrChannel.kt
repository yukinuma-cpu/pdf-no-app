package pdfnoapp.ocr

import android.content.Context
import android.graphics.BitmapFactory
import android.net.ConnectivityManager
import android.os.Handler
import android.os.Looper
import com.google.android.gms.common.ConnectionResult
import com.google.android.gms.common.GoogleApiAvailability
import com.google.android.gms.common.moduleinstall.InstallStatusListener
import com.google.android.gms.common.moduleinstall.ModuleInstall
import com.google.android.gms.common.moduleinstall.ModuleInstallRequest
import com.google.android.gms.common.moduleinstall.ModuleInstallResponse
import com.google.android.gms.common.moduleinstall.ModuleInstallStatusUpdate.InstallState
import com.google.android.gms.common.moduleinstall.ModuleInstallStatusUpdate.ProgressInfo
import com.google.android.gms.tasks.Task
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.TextRecognizer
import com.google.mlkit.vision.text.japanese.JapaneseTextRecognizerOptions
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

internal fun registerOcr(context: Context, messenger: BinaryMessenger): () -> Unit {
    val model = OcrModel(context)
    val events = EventChannel(messenger, "pdfnoapp/ocr/model")
    events.setStreamHandler(model)
    val worker = Executors.newSingleThreadExecutor()
    val channel = MethodChannel(messenger, "pdfnoapp/ocr")
    channel.setMethodCallHandler { call, result ->
        when (call.method) {
            "availability" -> model.availability(result::success)
            "recognize" -> {
                val path = call.argument<String>("imagePath")
                if (path.isNullOrBlank()) {
                    result.error("invalid_image", "画像のファイルパスが必要です。", null)
                } else {
                    model.availability { state ->
                        if (state["state"] != "ready") {
                            result.error("unavailable", "OCR を利用できません。", state)
                        } else if (!worker.isShutdown) {
                            worker.execute {
                                try {
                                    result.success(recognize(path))
                                } catch (_: InterruptedException) {
                                    Thread.currentThread().interrupt()
                                    result.error("ocr_failed", "日本語 OCR が中断されました。", null)
                                } catch (_: Exception) {
                                    result.error("ocr_failed", "画像を読み込めないか、日本語 OCR に失敗しました。", null)
                                }
                            }
                        }
                    }
                }
            }
            else -> result.notImplemented()
        }
    }
    return {
        channel.setMethodCallHandler(null)
        events.setStreamHandler(null)
        model.onCancel(null)
        worker.shutdown()
    }
}

private fun newRecognizer() =
    TextRecognition.getClient(JapaneseTextRecognizerOptions.Builder().build())

private fun state(name: String, reason: String? = null): Map<String, Any?> =
    mapOf("state" to name, "reason" to reason)

private class OcrModel(private val context: Context) : EventChannel.StreamHandler {
    private val client by lazy { ModuleInstall.getClient(context) }
    private val main = Handler(Looper.getMainLooper())
    private var active: Install? = null
    private var cancelling = false

    private fun hasPlayServices() =
        GoogleApiAvailability.getInstance().isGooglePlayServicesAvailable(context) == ConnectionResult.SUCCESS

    private fun online() =
        context.getSystemService(ConnectivityManager::class.java)?.activeNetwork != null

    fun availability(reply: (Map<String, Any?>) -> Unit) {
        val running = active
        if (running != null) {
            reply(running.latest)
        } else {
            checkModules(reply)
        }
    }

    private fun checkModules(reply: (Map<String, Any?>) -> Unit) {
        if (!hasPlayServices()) {
            reply(state("unavailable", "noPlayServices"))
            return
        }
        val recognizer = newRecognizer()
        client.areModulesAvailable(recognizer).addOnCompleteListener { task ->
            recognizer.close()
            reply(
                when {
                    !task.isSuccessful -> failure()
                    task.result.areModulesAvailable() -> state("ready")
                    online() -> state("notDownloaded")
                    else -> state("notDownloaded", "offline")
                },
            )
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        if (cancelling) {
            events.success(state("notDownloaded"))
            events.endOfStream()
            return
        }
        val install = Install(events)
        active = install
        main.postDelayed(install.timeout, 300_000L)
        checkModules { current ->
            if (active === install) {
                if (current["state"] == "notDownloaded" && online()) {
                    install.start()
                } else {
                    install.finish(current)
                }
            }
        }
    }

    override fun onCancel(arguments: Any?) {
        active?.cancel()
    }

    private fun failure() =
        if (online()) state("unavailable", "downloadFailed") else state("notDownloaded", "offline")

    private inner class Install(private val events: EventChannel.EventSink) {
        var latest = state("downloading")
            private set
        private var recognizer: TextRecognizer? = null
        private var request: Task<ModuleInstallResponse>? = null
        val timeout = Runnable {
            if (active === this) {
                cancel()
                events.success(failure())
                events.endOfStream()
            }
        }
        private val listener = InstallStatusListener { update ->
            if (active === this) {
                when (update.installState) {
                    InstallState.STATE_COMPLETED -> {
                        publishProgress(update.progressInfo)
                        finish(state("ready"))
                    }
                    InstallState.STATE_FAILED -> finish(failure())
                    InstallState.STATE_CANCELED -> finish(state("notDownloaded"))
                    else -> publishProgress(update.progressInfo)
                }
            }
        }

        private fun publishProgress(progress: ProgressInfo?) {
            if (progress != null) {
                latest = latest + mapOf(
                    "bytesDownloaded" to progress.bytesDownloaded,
                    "totalBytes" to progress.totalBytesToDownload,
                )
                events.success(latest)
            }
        }

        fun start() {
            val api = newRecognizer()
            recognizer = api
            events.success(latest)
            request = client.installModules(
                ModuleInstallRequest.newBuilder().addApi(api).setListener(listener).build(),
            ).addOnCompleteListener { task ->
                if (active === this) {
                    if (!task.isSuccessful) {
                        finish(failure())
                    } else if (task.result.areModulesAlreadyInstalled()) {
                        finish(state("ready"))
                    }
                }
            }
        }

        fun finish(value: Map<String, Any?>) {
            active = null
            main.removeCallbacks(timeout)
            recognizer?.let {
                client.unregisterListener(listener)
                it.close()
            }
            events.success(value)
            events.endOfStream()
        }

        fun cancel() {
            active = null
            main.removeCallbacks(timeout)
            val api = recognizer ?: return
            cancelling = true
            request?.addOnCompleteListener { task ->
                client.unregisterListener(listener)
                // Release only a requested, pending module. Google Play services
                // may finish installing it before the release is processed.
                if (task.isSuccessful && !task.result.areModulesAlreadyInstalled()) {
                    client.releaseModules(api).addOnCompleteListener {
                        api.close()
                        cancelling = false
                    }
                } else {
                    api.close()
                    cancelling = false
                }
            }
        }
    }
}

private fun recognize(path: String): Map<String, Any> {
    // Decode in stored pixel orientation, the same coordinate basis as Vision.
    val bitmap = BitmapFactory.decodeFile(path) ?: throw IllegalArgumentException()
    try {
        val recognizer = newRecognizer()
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

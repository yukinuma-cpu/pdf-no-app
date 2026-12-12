package jp.pdfnoapp.app

import android.content.Context
import android.graphics.BitmapFactory
import android.net.ConnectivityManager
import android.os.Handler
import android.os.Looper
import android.util.Log
import com.google.android.gms.common.ConnectionResult
import com.google.android.gms.common.GoogleApiAvailability
import com.google.android.gms.common.api.ApiException
import com.google.android.gms.common.moduleinstall.InstallStatusListener
import com.google.android.gms.common.moduleinstall.ModuleInstall
import com.google.android.gms.common.moduleinstall.ModuleInstallRequest
import com.google.android.gms.common.moduleinstall.ModuleInstallResponse
import com.google.android.gms.common.moduleinstall.ModuleInstallStatusUpdate.InstallState
import com.google.android.gms.common.moduleinstall.ModuleInstallStatusUpdate.ProgressInfo
import com.google.android.gms.tasks.Task
import com.google.android.gms.tasks.Tasks
import com.google.mlkit.common.MlKitException
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.TextRecognizer
import com.google.mlkit.vision.text.japanese.JapaneseTextRecognizerOptions
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ExecutionException
import java.util.concurrent.Executors

internal fun registerOcr(context: Context, messenger: BinaryMessenger): () -> Unit {
    val model = OcrModel(context)
    val events = EventChannel(messenger, "pdfnoapp/ocr/model")
    events.setStreamHandler(model)
    val worker = Executors.newSingleThreadExecutor()
    val channel = MethodChannel(messenger, "pdfnoapp/ocr")
    channel.setMethodCallHandler { call, result ->
        when (call.method) {
            "availability" -> result.success(model.availability())
            "recognize" -> {
                val png = call.arguments as? ByteArray
                if (png == null || png.isEmpty()) {
                    result.error("invalid_image", "ページ画像が必要です。", null)
                } else {
                    worker.execute {
                        // MethodChannel.Result must be answered on the main thread.
                        val reply = MainThreadResult(result)
                        val current = model.availability()
                        if (current["state"] != "ready") {
                            reply.error("unavailable", "OCR を利用できません。", current)
                            return@execute
                        }
                        try {
                            reply.success(recognize(png))
                        } catch (_: InterruptedException) {
                            Thread.currentThread().interrupt()
                            reply.error("ocr_failed", "日本語 OCR が中断されました。", null)
                        } catch (error: Exception) {
                            val cause = if (error is ExecutionException) error.cause else error
                            if (cause is MlKitException && isModelFailure(cause.errorCode)) {
                                model.invalidate()
                                reply.error(
                                    "model_download_required",
                                    "文字認識データを再ダウンロードしてください。",
                                    state("notDownloaded", errorCode = cause.errorCode),
                                )
                            } else {
                                reply.error("ocr_failed", "画像を読み込めないか、日本語 OCR に失敗しました。", null)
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

private fun state(name: String, reason: String? = null, errorCode: Int? = null): Map<String, Any?> =
    mapOf("state" to name, "reason" to reason, "errorCode" to errorCode)

private fun logInstallFailure(
    operation: String,
    exception: Exception? = null,
    installState: Int? = null,
    moduleErrorCode: Int? = null,
    message: String = exception?.message ?: "No exception details",
): Int? {
    val statusCode = (exception as? ApiException)?.statusCode
    val errorCode = moduleErrorCode ?: statusCode
    Log.w(
        "PdfNoAppOcr",
        "$operation: errorCode=$errorCode installState=$installState " +
            "ApiException.statusCode=$statusCode message=$message",
        exception,
    )
    return errorCode
}

private class OcrModel(private val context: Context) : EventChannel.StreamHandler {
    private val preferences = context.getSharedPreferences("ocr_model", Context.MODE_PRIVATE)
    private val client by lazy { ModuleInstall.getClient(context) }
    private val main = Handler(Looper.getMainLooper())
    @Volatile
    private var active: Install? = null
    private var cancelling = false

    private fun hasPlayServices() =
        GoogleApiAvailability.getInstance().isGooglePlayServicesAvailable(context) == ConnectionResult.SUCCESS

    private fun online() =
        context.getSystemService(ConnectivityManager::class.java)?.activeNetwork != null

    fun availability(): Map<String, Any?> {
        if (!hasPlayServices()) return state("unavailable", "noPlayServices")
        // A model installed by another app is shown as notDownloaded until
        // the user taps Download and this app confirms that the model is ready.
        return active?.latest ?: when {
            preferences.getBoolean("ready", false) -> state("ready")
            online() -> state("notDownloaded")
            else -> state("notDownloaded", "offline")
        }
    }

    fun invalidate() {
        preferences.edit().remove("ready").apply()
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        if (cancelling) {
            events.success(state("notDownloaded"))
            events.endOfStream()
            return
        }
        val current = availability()
        if (current["state"] != "notDownloaded") {
            events.success(current)
            events.endOfStream()
            return
        }
        val install = Install(events)
        active = install
        events.success(install.latest)
        main.postDelayed(install.timeout, 300_000L)
        install.check()
    }

    override fun onCancel(arguments: Any?) {
        active?.cancel()
    }

    private fun failure(errorCode: Int?) =
        if (online()) state("unavailable", "downloadFailed", errorCode)
        else state("notDownloaded", "offline", errorCode)

    private inner class Install(private val events: EventChannel.EventSink) {
        @Volatile
        var latest = state("downloading")
            private set
        private var recognizer: TextRecognizer? = null
        private var request: Task<ModuleInstallResponse>? = null
        private var lastInstallState: Int? = null
        val timeout = Runnable {
            if (active === this) {
                val code = logInstallFailure(
                    "model setup", installState = lastInstallState, message = "Timed out waiting for the model",
                )
                cancel()
                events.success(failure(code))
                events.endOfStream()
            }
        }
        private val listener = InstallStatusListener { update ->
            val installState = update.installState
            val errorCode = when (installState) {
                InstallState.STATE_FAILED, InstallState.STATE_CANCELED -> logInstallFailure(
                    "InstallStatusListener",
                    installState = installState,
                    moduleErrorCode = update.errorCode,
                    message = if (installState == InstallState.STATE_FAILED) "STATE_FAILED" else "STATE_CANCELED",
                )
                else -> null
            }
            if (active === this) {
                lastInstallState = installState
                when (installState) {
                    InstallState.STATE_COMPLETED -> {
                        publishProgress(update.progressInfo)
                        finish(state("ready"))
                    }
                    InstallState.STATE_FAILED -> finish(failure(errorCode))
                    InstallState.STATE_CANCELED -> finish(state("notDownloaded", errorCode = errorCode))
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

        fun check() {
            // getClient can enqueue delivery even offline. This runs only for an
            // explicit request, so Play services can complete it after reconnecting.
            val check = try {
                val api = newRecognizer()
                recognizer = api
                client.areModulesAvailable(api)
            } catch (error: Exception) {
                finish(failure(logInstallFailure("areModulesAvailable", error)))
                return
            }
            check.addOnCompleteListener { task ->
                if (active === this) {
                    when {
                        !task.isSuccessful ->
                            finish(failure(logInstallFailure("areModulesAvailable", task.exception)))
                        task.result.areModulesAvailable() -> finish(state("ready"))
                        online() -> start()
                        else -> finish(state("notDownloaded", "offline"))
                    }
                }
            }
        }

        private fun start() {
            val api = checkNotNull(recognizer)
            val installation = try {
                client.installModules(
                    ModuleInstallRequest.newBuilder().addApi(api).setListener(listener).build(),
                )
            } catch (error: Exception) {
                finish(failure(logInstallFailure("installModules", error, lastInstallState)))
                return
            }
            request = installation
            installation.addOnCompleteListener { task ->
                if (!task.isSuccessful) {
                    val code = logInstallFailure("installModules", task.exception, lastInstallState)
                    if (active === this) finish(failure(code))
                } else if (active === this && task.result.areModulesAlreadyInstalled()) {
                    finish(state("ready"))
                }
            }
        }

        fun finish(value: Map<String, Any?>) {
            if (value["state"] == "ready") {
                preferences.edit().putBoolean("ready", true).apply()
            }
            active = null
            main.removeCallbacks(timeout)
            if (request != null) client.unregisterListener(listener)
            recognizer?.close()
            events.success(value)
            events.endOfStream()
        }

        fun cancel() {
            active = null
            main.removeCallbacks(timeout)
            val api = recognizer ?: return
            val installation = request
            if (installation == null) {
                api.close()
                return
            }
            cancelling = true
            installation.addOnCompleteListener { task ->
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

private fun isModelFailure(code: Int) = when (code) {
    MlKitException.UNAVAILABLE,
    MlKitException.NOT_FOUND,
    MlKitException.INTERNAL,
    MlKitException.DATA_LOSS,
    MlKitException.MODEL_HASH_MISMATCH,
    MlKitException.MODEL_INCOMPATIBLE_WITH_TFLITE -> true
    else -> false
}

private fun recognize(png: ByteArray): Map<String, Any> {
    // Decode in stored pixel orientation, the same coordinate basis as Vision.
    val bitmap = BitmapFactory.decodeByteArray(png, 0, png.size) ?: throw IllegalArgumentException()
    try {
        val recognizer = newRecognizer()
        try {
            val text = Tasks.await(recognizer.process(InputImage.fromBitmap(bitmap, 0)))
            val blocks = text.textBlocks.flatMap { block ->
                block.lines.map { line ->
                    val corners = line.cornerPoints.orEmpty()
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

private class MainThreadResult(private val inner: MethodChannel.Result) : MethodChannel.Result {
    private val main = Handler(Looper.getMainLooper())

    override fun success(result: Any?) {
        main.post { inner.success(result) }
    }

    override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
        main.post { inner.error(errorCode, errorMessage, errorDetails) }
    }

    override fun notImplemented() {
        main.post { inner.notImplemented() }
    }
}

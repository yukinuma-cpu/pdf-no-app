package jp.pdfnoapp.app

import android.app.Activity
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.os.Build
import android.os.CancellationSignal
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.os.StatFs
import android.provider.DocumentsContract.Document
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import android.util.Log
import com.google.android.gms.common.ConnectionResult
import com.google.android.gms.common.GoogleApiAvailability
import com.google.mlkit.common.MlKitException
import com.google.mlkit.vision.documentscanner.GmsDocumentScannerOptions
import com.google.mlkit.vision.documentscanner.GmsDocumentScanning
import com.google.mlkit.vision.documentscanner.GmsDocumentScanningResult
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONException
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.ByteBuffer
import java.io.FileInputStream
import java.io.FileNotFoundException
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.SynchronousQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

internal class FileAccessChannel(
    private val activity: Activity,
    messenger: BinaryMessenger,
) {
    companion object {
        const val PICK_REQUEST = 0x5041
        const val EXPORT_REQUEST = 0x5042
        const val SCAN_REQUEST = 0x5043
        private const val SCAN_PAGE_LIMIT = 20
        const val MAX_INCOMING_DOCUMENTS = 20
        private const val INCOMING_PROVIDER_TIMEOUT_SECONDS = 300L
        private const val SHARED_CACHE_MAX_AGE_MS = 7L * 24 * 60 * 60 * 1000
        private const val OPEN_COPY_MAX_AGE_MS = 24L * 60 * 60 * 1000
        private const val OPEN_COPY_DIRECTORY = "open-copies"
        private const val TAG = "FileAccess"
        private const val READ = Intent.FLAG_GRANT_READ_URI_PERMISSION
        private const val WRITE = Intent.FLAG_GRANT_WRITE_URI_PERMISSION

        // Serialize access even across activity/engine recreation.
        private val io = Executors.newSingleThreadExecutor()
        private val incomingProviders = providerWorkers()
        private val readProviders = providerWorkers()

        internal fun providerWorkers() = ThreadPoolExecutor(
            2, 2, 0, TimeUnit.SECONDS, SynchronousQueue(),
        )
        private val incomingTimeouts: ScheduledExecutorService =
            Executors.newSingleThreadScheduledExecutor()

        private fun imageTooLarge() = AccessError("image_too_large", "画像が大きすぎます。")

        private fun checkImageDimensions(width: Int, height: Int) {
            if (width <= 0 || height <= 0) throw AccessError("image_decode", "画像を読み込めませんでした。")
            if (width.toLong() * height > 12_582_912) throw imageTooLarge()
        }

        internal fun normalizeImage(bytes: ByteArray): ByteArray {
            if (bytes.size >= 2 && bytes[0] == 0xff.toByte() && bytes[1] == 0xd8.toByte()) return bytes
            val png = byteArrayOf(0x89.toByte(), 80, 78, 71, 13, 10, 26, 10)
            if (bytes.size >= png.size && png.indices.all { bytes[it] == png[it] }) return bytes
            val bitmap = if (Build.VERSION.SDK_INT >= 28) {
                ImageDecoder.decodeBitmap(ImageDecoder.createSource(ByteBuffer.wrap(bytes))) { decoder, info, _ ->
                    checkImageDimensions(info.size.width, info.size.height)
                    decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                }
            } else {
                val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
                checkImageDimensions(bounds.outWidth, bounds.outHeight)
                BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
            } ?: throw AccessError("image_decode", "画像を読み込めませんでした。")
            try {
                val output = ByteArrayOutputStream()
                if (!bitmap.compress(Bitmap.CompressFormat.JPEG, 92, output)) {
                    throw AccessError("image_decode", "画像をJPEGに変換できませんでした。")
                }
                return output.toByteArray()
            } finally {
                bitmap.recycle()
            }
        }
    }

    private data class Fingerprint(val size: Long, val digest: String)
    private data class Journal(
        val original: Fingerprint,
        val candidate: Fingerprint,
        val state: WriteState,
    )
    private class PendingWrite(val journal: File) {
        val backup = File(journal.path + ".original")
        val candidate = File(journal.path + ".candidate")
    }

    private val context = activity.applicationContext
    private val resolver = context.contentResolver
    private val main = Handler(Looper.getMainLooper())
    private val channel = MethodChannel(messenger, "pdfnoapp/file_access")
    private val incomingChannel = MethodChannel(messenger, "pdfnoapp/incoming")
    private val pendingIncoming = mutableListOf<Map<String, Any?>>()
    private var incomingListening = false
    // Open read handles: a provider descriptor (zero-copy) or a private copy.
    private val descriptors = ConcurrentHashMap<String, java.io.Closeable>()
    private val disposed = AtomicBoolean(false)
    private var pendingPicker: MethodChannel.Result? = null
    private var pendingScan: MethodChannel.Result? = null
    private var pickingImages = false
    private var exportSource: File? = null

    init {
        io.execute(::cleanupSharedCache)
        io.execute(::cleanupOpenCopies)
        channel.setMethodCallHandler(::handle)
        incomingChannel.setMethodCallHandler { call, result ->
            if (call.method != "takePending") {
                result.notImplemented()
            } else {
                incomingListening = true
                val pending = pendingIncoming.toList()
                pendingIncoming.clear()
                result.success(pending)
            }
        }
    }

    fun receiveIncomingUris(uris: List<Uri>, intentFlags: Int, limitExceeded: Boolean) {
        runProvider<List<Map<String, Any?>>>(
            incomingProviders,
            complete = { output ->
                publishIncoming(output.getOrElse { listOf(mapOf("errorCode" to errorCode(it))) })
            },
            discard = { items ->
                items.forEach { item ->
                    val key = item["documentKey"] as? String
                    if (key != null && Uri.parse(key).scheme == "file") {
                        val file = localDocument(Uri.parse(key))
                        if (isReadOnlySharedCache(file)) file.delete()
                    }
                }
            },
        ) { expired ->
            val items = mutableListOf<Map<String, Any?>>()
            for (uri in uris.take(MAX_INCOMING_DOCUMENTS)) {
                if (expired()) break
                val item = try {
                    incomingDocument(uri, intentFlags)
                } catch (error: Exception) {
                    mapOf("errorCode" to when (error) {
                        is AccessError -> error.code
                        is SecurityException -> "permission_lost"
                        is FileNotFoundException -> "not_found"
                        else -> "shared_copy_failed"
                    })
                }
                items.add(item)
            }
            if (limitExceeded || uris.size > MAX_INCOMING_DOCUMENTS) {
                items.add(mapOf("errorCode" to "limit_exceeded"))
            }
            items
        }
    }

    fun rejectIncoming(errorCode: String) {
        main.post { publishIncoming(listOf(mapOf("errorCode" to errorCode))) }
    }

    private fun publishIncoming(items: List<Map<String, Any?>>) {
        if (incomingListening) {
            incomingChannel.invokeMethod("incoming", items)
        } else {
            pendingIncoming.addAll(items)
        }
    }

    private fun cleanupSharedCache() {
        val directory = File(context.cacheDir, "shared-in")
        val cutoff = System.currentTimeMillis() - SHARED_CACHE_MAX_AGE_MS
        directory.listFiles()?.forEach { file ->
            if (file.isFile && file.lastModified() < cutoff) file.delete()
        }
    }

    private fun cleanupOpenCopies() {
        val cutoff = System.currentTimeMillis() - OPEN_COPY_MAX_AGE_MS
        File(context.cacheDir, OPEN_COPY_DIRECTORY).listFiles()?.forEach { file ->
            if (file.isFile && file.lastModified() < cutoff) file.delete()
        }
    }

    fun dispose() {
        disposed.set(true)
        channel.setMethodCallHandler(null)
        incomingChannel.setMethodCallHandler(null)
        pendingPicker?.error("cancelled", "Picker closed", null)
        pendingPicker = null
        pendingScan?.error("cancelled", "スキャンをキャンセルしました。", null)
        pendingScan = null
        io.execute {
            descriptors.values.forEach { runCatching { it.close() } }
            descriptors.clear()
        }
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "scanImages") {
            scan(result)
            return
        }
        if (call.method == "pickPdfs" || call.method == "pickImages") {
            val images = call.method == "pickImages"
            pick(images || (call.argument<Boolean>("multiple") ?: true), images, result)
            return
        }
        if (call.method == "exportPdf") {
            export(call, result)
            return
        }
        if (call.method in setOf("openForRead", "isAccessible", "canWrite") &&
            call.argument<String>("documentKey")?.let { Uri.parse(it).scheme == "content" } == true
        ) {
            runProviderRead(result) { documentOperation(call) }
            return
        }
        when (call.method) {
            "openForRead", "close", "isAccessible", "canWrite", "writeBack", "recoverWriteBack",
            "copyWriteBackBackup",
            "persistedDocumentKeys", "forget" -> runIo(result) {
                when (call.method) {
                    "close" -> descriptors.remove(argument(call, "handleId"))?.close()
                    "persistedDocumentKeys" -> resolver.persistedUriPermissions
                        .filter { it.isReadPermission }.map { it.uri.toString() }
                    else -> documentOperation(call)
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun documentOperation(call: MethodCall): Any? {
        val uri = Uri.parse(argument(call, "documentKey"))
        return when (call.method) {
            "openForRead" -> open(uri)
            "isAccessible" -> try {
                if (uri.scheme == "file") {
                    FileInputStream(localDocument(uri)).use { }
                } else {
                    providerDescriptor(uri).close()
                }
                true
            } catch (_: Exception) {
                false
            }
            "canWrite" -> runCatching { canWrite(uri) }.getOrDefault(false)
            "writeBack" -> writeBack(
                uri,
                appFile(File(argument(call, "sourcePath"))),
                call.argument<String>("expectedOriginal")?.let { appFile(File(it)) },
            )
            "recoverWriteBack" -> if (uri.scheme == "file") null else recover(uri)
            "copyWriteBackBackup" -> copyWriteBackBackup(
                uri, appFile(File(argument(call, "directory"))),
            )
            "forget" -> forget(uri)
            else -> error("Unexpected file access operation")
        }
    }

    private fun errorCode(error: Throwable): String = when (error) {
        is AccessError -> error.code
        is SecurityException -> "permission_lost"
        is FileNotFoundException -> "not_found"
        else -> "io_error"
    }

    private fun <T> runProvider(
        workers: ThreadPoolExecutor,
        complete: (Result<T>) -> Unit,
        discard: (T) -> Unit,
        timeoutSeconds: Long = INCOMING_PROVIDER_TIMEOUT_SECONDS,
        action: (() -> Boolean) -> T,
    ) = runProviderRequest(
        workers, main, disposed, TimeUnit.SECONDS.toMillis(timeoutSeconds),
        complete, discard, action,
    )

    private fun runProviderRead(
        result: MethodChannel.Result,
        action: (() -> Boolean) -> Any?,
    ) = runProvider(
        readProviders,
        timeoutSeconds = 60,
        complete = { output ->
            output.fold(result::success) { result.error(errorCode(it), it.message, null) }
        },
        discard = { value ->
            val handle = (value as? Map<*, *>)?.get("handleId") as? String
            if (handle != null) descriptors.remove(handle)?.close()
        },
        action = action,
    )

    private fun argument(call: MethodCall, key: String): String =
        call.argument<String>(key) ?: throw AccessError("io_error", "Missing " + key)

    private fun runIo(result: MethodChannel.Result, action: () -> Any?) {
        io.execute {
            try {
                val value = action()
                main.post { result.success(if (value == Unit) null else value) }
            } catch (error: Exception) {
                val code = when (error) {
                    is AccessError -> error.code
                    is SecurityException -> "permission_lost"
                    is FileNotFoundException -> "not_found"
                    else -> "io_error"
                }
                main.post { result.error(code, error.message, null) }
            }
        }
    }

    @Suppress("DEPRECATION")
    private fun pick(multiple: Boolean, images: Boolean, result: MethodChannel.Result) {
        if (pendingPicker != null || pendingScan != null) {
            result.error("io_error", "A picker is already open", null)
            return
        }
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = if (images) "image/*" else "application/pdf"
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, multiple)
            addFlags(if (images) READ else READ or WRITE or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
        }
        pendingPicker = result
        pickingImages = images
        try {
            activity.startActivityForResult(intent, PICK_REQUEST)
        } catch (error: Exception) {
            pendingPicker = null
            result.error("io_error", error.message, null)
        }
    }

    @Suppress("DEPRECATION")
    private fun export(call: MethodCall, result: MethodChannel.Result) {
        if (pendingPicker != null || pendingScan != null) {
            result.error("io_error", "A picker is already open", null)
            return
        }
        try {
            val source = appFile(File(argument(call, "sourcePath")))
            if (!source.isFile) throw FileNotFoundException("Source PDF does not exist")
            val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "application/pdf"
                putExtra(Intent.EXTRA_TITLE, source.name)
                addFlags(READ or WRITE)
            }
            pendingPicker = result
            exportSource = source
            activity.startActivityForResult(intent, EXPORT_REQUEST)
        } catch (error: Exception) {
            pendingPicker = null
            exportSource = null
            result.error("io_error", error.message, null)
        }
    }

    @Suppress("DEPRECATION")
    private fun scan(result: MethodChannel.Result) {
        if (pendingScan != null || pendingPicker != null) {
            result.error("scan_busy", "別のファイル操作が進行中です。", null)
            return
        }
        val availability = GoogleApiAvailability.getInstance().isGooglePlayServicesAvailable(activity)
        if (availability != ConnectionResult.SUCCESS) {
            val message = when (availability) {
                ConnectionResult.SERVICE_MISSING -> "スキャンには Google Play 開発者サービスが必要です。"
                ConnectionResult.SERVICE_DISABLED -> "Google Play 開発者サービスを有効にしてください。"
                ConnectionResult.SERVICE_VERSION_UPDATE_REQUIRED -> "Google Play 開発者サービスを更新してください。"
                else -> "この端末では Google Play 開発者サービスを利用できません。"
            }
            result.error("scan_unavailable", message, null)
            return
        }
        val options = GmsDocumentScannerOptions.Builder()
            .setGalleryImportAllowed(false)
            .setPageLimit(SCAN_PAGE_LIMIT)
            .setResultFormats(GmsDocumentScannerOptions.RESULT_FORMAT_JPEG)
            .setScannerMode(GmsDocumentScannerOptions.SCANNER_MODE_BASE)
            .build()
        pendingScan = result
        fun fail(code: String, message: String) {
            if (pendingScan !== result) return
            pendingScan = null
            result.error(code, message, null)
        }
        try {
            GmsDocumentScanning.getClient(options).getStartScanIntent(activity)
                .addOnSuccessListener { sender ->
                    if (pendingScan === result) {
                        try {
                            activity.startIntentSenderForResult(sender, SCAN_REQUEST, null, 0, 0, 0)
                        } catch (error: Exception) {
                            fail("scan_failed", "スキャン画面を開けませんでした。")
                        }
                    }
                }
                .addOnFailureListener { error ->
                    if ((error as? MlKitException)?.errorCode == MlKitException.UNSUPPORTED) {
                        fail("scan_unavailable", "この端末はドキュメントスキャンに対応していません。")
                    } else {
                        fail("scan_start_failed", "スキャン機能を準備できませんでした。通信状況を確認して再試行してください。")
                    }
                }
                .addOnCanceledListener { fail("cancelled", "スキャンをキャンセルしました。") }
        } catch (error: Exception) {
            fail("scan_failed", "スキャン画面を開けませんでした。")
        }
    }

    fun scanned(resultCode: Int, data: Intent?) {
        val result = pendingScan ?: return
        pendingScan = null
        if (resultCode == Activity.RESULT_CANCELED) {
            result.error("cancelled", "スキャンをキャンセルしました。", null)
            return
        }
        runProviderRead(result) {
            try {
                val pages = if (resultCode == Activity.RESULT_OK) {
                    GmsDocumentScanningResult.fromActivityResultIntent(data)?.pages
                } else null
                if (pages.isNullOrEmpty() || pages.size > SCAN_PAGE_LIMIT) {
                    throw AccessError("scan_failed", "スキャン結果を受け取れませんでした。")
                }
                readImages(pages.map { it.imageUri }) { index, _ -> "スキャン ${index + 1}.jpg" }
            } catch (error: AccessError) {
                throw error
            } catch (error: Exception) {
                throw AccessError("scan_failed", "スキャン画像を読み込めませんでした。")
            }
        }
    }

    fun exported(accepted: Boolean, uri: Uri?) {
        val source = exportSource ?: return
        val result = pendingPicker ?: return
        exportSource = null
        pendingPicker = null
        if (!accepted || uri == null) {
            result.error("cancelled", "No destination selected", null)
            return
        }
        runIo(result) { writeVerified(uri, source, source.inputStream().use(::fingerprint)) }
    }

    fun picked(accepted: Boolean, data: Intent?) {
        val result = pendingPicker ?: return
        pendingPicker = null
        val images = pickingImages
        pickingImages = false
        if (!accepted || data == null) {
            result.error("cancelled", "No PDF selected", null)
            return
        }
        val uris = buildSet {
            data.data?.let { add(it) }
            data.clipData?.let { clip ->
                for (index in 0 until clip.itemCount) {
                    clip.getItemAt(index).uri?.let { add(it) }
                }
            }
        }
        runProviderRead(result) { expired ->
            if (uris.isEmpty()) throw AccessError("cancelled", "No PDF selected")
            if (images) return@runProviderRead readImages(uris)
            val documents = uris.map { uri ->
                if (expired()) throw providerTimeout()
                metadata(uri)
            }
            if (expired()) throw providerTimeout()
            val previous = resolver.persistedUriPermissions.associateBy { it.uri }
            try {
                uris.forEach { uri ->
                    try {
                        resolver.takePersistableUriPermission(uri, READ or WRITE)
                    } catch (_: SecurityException) {
                        resolver.takePersistableUriPermission(uri, READ)
                    }
                }
            } catch (error: Exception) {
                resolver.persistedUriPermissions.filter { it.uri in uris }.forEach { grant ->
                    val old = previous[grant.uri]
                    val added = (if (grant.isReadPermission && old?.isReadPermission != true) READ else 0) or
                        (if (grant.isWritePermission && old?.isWritePermission != true) WRITE else 0)
                    if (added != 0) runCatching {
                        resolver.releasePersistableUriPermission(grant.uri, added)
                    }
                }
                throw error
            }
            documents
        }
    }

    private fun incomingDocument(uri: Uri, intentFlags: Int): Map<String, Any?> {
        if (uri.scheme != "content") throw AccessError("permission_lost", "Invalid shared file")
        val metadata = incomingMetadata(uri)
        val name = metadata["displayName"] as? String ?: "共有されたPDF"
        requirePdf(uri)
        var persisted = resolver.persistedUriPermissions.any {
            it.uri == uri && it.isReadPermission
        }
        if (!persisted &&
            (intentFlags and Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION) != 0
        ) {
            persisted = try {
                resolver.takePersistableUriPermission(uri, READ or WRITE)
                true
            } catch (_: Exception) {
                try {
                    resolver.takePersistableUriPermission(uri, READ)
                    true
                } catch (_: Exception) {
                    false
                }
            }
        }
        if (!persisted) {
            val copy = copyIncoming(uri, metadata["size"] as? Long)
            return mapOf(
                "documentKey" to Uri.fromFile(copy).toString(),
                "displayName" to name,
                "mimeType" to "application/pdf",
                "readOnly" to true,
            )
        }
        val readOnly = !runCatching { canWrite(uri) }.getOrDefault(false)
        return mapOf(
            "documentKey" to uri.toString(),
            "displayName" to name,
            "size" to metadata["size"],
            "mimeType" to "application/pdf",
            "readOnly" to readOnly,
        )
    }

    private fun requirePdf(uri: Uri) {
        val header = ByteArray(1024)
        var count = 0
        withIncomingInput(uri) { stream, _ ->
            while (count < header.size) {
                val read = stream.read(header, count, header.size - count)
                if (read < 0) break
                if (read > 0) count += read
            }
        }
        val signature = "%PDF-".toByteArray(Charsets.US_ASCII)
        val found = (0..count - signature.size).any { start ->
            signature.indices.all { offset -> header[start + offset] == signature[offset] }
        }
        if (!found) throw AccessError("not_pdf", "Shared file is not a PDF")
    }

    private fun copyIncoming(uri: Uri, expectedSize: Long?): File {
        val directory = File(context.cacheDir, "shared-in").apply { mkdirs() }
        if (!directory.isDirectory) throw IOException("Could not create shared file cache")
        val available = availableCacheBytes(directory)
        if (available <= 0 || (expectedSize != null && expectedSize > available)) {
            throw AccessError("insufficient_storage", "Not enough space to copy the shared PDF")
        }
        val target = File.createTempFile("shared-", ".pdf", directory)
        try {
            withIncomingInput(uri) { input, declaredLength ->
                val size = expectedSize ?: declaredLength.takeIf { it >= 0 }
                if (size != null && size > availableCacheBytes(directory)) {
                    throw AccessError(
                        "insufficient_storage",
                        "Not enough space to copy the shared PDF",
                    )
                }
                target.outputStream().use { output ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        val count = input.read(buffer)
                        if (count < 0) break
                        if (availableCacheBytes(directory) < count) {
                            throw AccessError(
                                "insufficient_storage",
                                "Not enough space to copy the shared PDF",
                            )
                        }
                        output.write(buffer, 0, count)
                    }
                }
            }
            if (!target.setReadable(true, false) || !target.setWritable(false, false)) {
                throw IOException("Could not make shared PDF read-only")
            }
            return target
        } catch (error: Exception) {
            target.delete()
            if (availableCacheBytes(directory) <= 0) {
                throw AccessError("insufficient_storage", "Not enough space to copy the shared PDF")
            }
            throw error
        }
    }

    private fun availableCacheBytes(directory: File): Long {
        val statSpace = StatFs(directory.path).availableBytes
        return minOf(statSpace, context.cacheDir.usableSpace)
    }

    private fun incomingMetadata(uri: Uri): Map<String, Any?> {
        val signal = CancellationSignal()
        val timedOut = AtomicBoolean(false)
        val timeout = incomingTimeouts.schedule({
            timedOut.set(true)
            signal.cancel()
        }, INCOMING_PROVIDER_TIMEOUT_SECONDS, TimeUnit.SECONDS)
        try {
            var name = uri.lastPathSegment ?: "PDF"
            var size: Long? = null
            val columns = arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
            resolver.query(uri, columns, null, null, null, signal)?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    val sizeIndex = cursor.getColumnIndex(OpenableColumns.SIZE)
                    name = (if (nameIndex >= 0) cursor.getString(nameIndex) else null)?.takeIf { it.isNotBlank() }
                        ?: mediaStoreName(uri, signal) ?: name
                    if (sizeIndex >= 0 && !cursor.isNull(sizeIndex)) {
                        size = cursor.getLong(sizeIndex).takeIf { it >= 0 }
                    }
                }
            }
            if (timedOut.get()) throw providerTimeout()
            return mapOf("displayName" to name, "size" to size)
        } catch (error: Exception) {
            if (timedOut.get()) throw providerTimeout()
            throw error
        } finally {
            timeout.cancel(false)
        }
    }

    private fun withIncomingInput(uri: Uri, action: (InputStream, Long) -> Unit) {
        val signal = CancellationSignal()
        val timedOut = AtomicBoolean(false)
        val input = AtomicReference<InputStream?>()
        val timeout = incomingTimeouts.schedule({
            timedOut.set(true)
            signal.cancel()
            runCatching { input.get()?.close() }
        }, INCOMING_PROVIDER_TIMEOUT_SECONDS, TimeUnit.SECONDS)
        try {
            val descriptor = resolver.openAssetFileDescriptor(uri, "r", signal)
                ?: throw IOException("Provider did not return an asset descriptor")
            descriptor.use { asset ->
                asset.createInputStream().use { stream ->
                    input.set(stream)
                    if (timedOut.get()) stream.close()
                    action(stream, asset.length)
                }
            }
            if (timedOut.get()) throw providerTimeout()
        } catch (error: Exception) {
            if (timedOut.get()) throw providerTimeout()
            throw error
        } finally {
            timeout.cancel(false)
        }
    }

    private fun readImages(
        uris: Collection<Uri>,
        displayName: (Int, Uri) -> Any = { _, uri -> metadata(uri)["displayName"] ?: "画像" },
    ): List<Map<String, Any>> {
        if (uris.size > 50) throw AccessError("image_limit", "画像は50枚まで選択できます。")
        var inputRemaining = 64 * 1024 * 1024
        var outputRemaining = inputRemaining
        return uris.mapIndexed { index, uri ->
            val bytes = input(uri).use { stream ->
                val output = ByteArrayOutputStream()
                val buffer = ByteArray(64 * 1024)
                while (true) {
                    val count = stream.read(buffer)
                    if (count < 0) break
                    inputRemaining -= count
                    if (inputRemaining < 0) throw imageTooLarge()
                    output.write(buffer, 0, count)
                }
                output.toByteArray()
            }
            val normalized = normalizeImage(bytes)
            outputRemaining -= normalized.size
            if (outputRemaining < 0) throw imageTooLarge()
            mapOf("displayName" to displayName(index, uri), "bytes" to normalized)
        }
    }

    private fun metadata(uri: Uri): Map<String, Any?> {
        var name = uri.lastPathSegment ?: "PDF"
        var size: Long? = null
        val columns = arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
        resolver.query(uri, columns, null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) {
                val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                val sizeIndex = cursor.getColumnIndex(OpenableColumns.SIZE)
                name = (if (nameIndex >= 0) cursor.getString(nameIndex) else null)?.takeIf { it.isNotBlank() }
                    ?: mediaStoreName(uri, null) ?: name
                if (sizeIndex >= 0 && !cursor.isNull(sizeIndex)) {
                    size = cursor.getLong(sizeIndex).takeIf { it >= 0 }
                }
            }
        }
        return mapOf("documentKey" to uri.toString(), "displayName" to name, "size" to size)
    }

    // Android 9's MediaStore leaves _display_name empty for files its scanner
    // indexed (e.g. PDFs in Download), so a PDF opened from a file manager
    // through a content://media URI was named by its numeric row id. The
    // title column still holds the file name without its extension.
    private fun mediaStoreName(uri: Uri, signal: CancellationSignal?): String? {
        // Other users' and profiles' media URIs carry a user prefix (content://10@media/...).
        if (uri.host != MediaStore.AUTHORITY) return null
        val title = try {
            resolver.query(uri, arrayOf(MediaStore.MediaColumns.TITLE), null, null, null, signal)
                ?.use { cursor -> if (cursor.moveToFirst()) cursor.getString(0) else null }
        } catch (cancelled: android.os.OperationCanceledException) {
            throw cancelled
        } catch (ignored: Exception) {
            null
        }?.takeIf { it.isNotBlank() } ?: return null
        val extension = runCatching { resolver.getType(uri) }.getOrNull()
            ?.let { MimeTypeMap.getSingleton().getExtensionFromMimeType(it) }
        return if (extension == null || title.endsWith(".$extension", ignoreCase = true)) {
            title
        } else {
            "$title.$extension"
        }
    }
    private fun requireGrant(uri: Uri, write: Boolean = false) {
        if (uri.scheme != "content" || resolver.persistedUriPermissions.none {
                it.uri == uri && it.isReadPermission && (!write || it.isWritePermission)
            }) {
            throw AccessError("permission_lost", "PDF access expired. Select the PDF again.")
        }
    }

    private fun providerDescriptor(uri: Uri): ParcelFileDescriptor {
        requireGrant(uri)
        return resolver.openFileDescriptor(uri, "r")
            ?: throw IOException("Provider did not return a file descriptor")
    }

    /**
     * PDFium opens documents by path, so the zero-copy route hands it
     * /proc/self/fd/N. Re-opening that path is a new open() checked against this
     * app's UID: on Android 11+ shared storage (FUSE) refuses it for files the
     * app does not own, even though the URI grant made the provider's descriptor
     * readable. Pipes from cloud providers cannot be re-opened either.
     */
    private fun reopenable(descriptor: ParcelFileDescriptor): Boolean = try {
        FileInputStream(descriptorPath(descriptor)).use {
            Os.lseek(it.fd, 0, OsConstants.SEEK_SET)
        }
        true
    } catch (error: Exception) {
        Log.i(TAG, "Descriptor path re-open refused, copying: " + error.javaClass.simpleName +
            ": " + error.message)
        false
    }

    private fun descriptorPath(descriptor: ParcelFileDescriptor) = "/proc/self/fd/" + descriptor.fd

    /** Copies through the provider descriptor itself; never re-opens it by path. */
    private fun privateCopy(descriptor: ParcelFileDescriptor, handle: String): File {
        val directory = File(context.cacheDir, OPEN_COPY_DIRECTORY).apply { mkdirs() }
        val size = descriptor.statSize
        if (size > 0 && size >= availableCacheBytes(directory)) {
            throw AccessError("insufficient_storage", "Not enough space to open the PDF")
        }
        val target = File(directory, "$handle.pdf")
        try {
            FileInputStream(descriptor.fileDescriptor).use { input ->
                FileOutputStream(target).use { output -> input.copyTo(output, 256 * 1024) }
            }
            if (target.length() == 0L) throw AccessError("not_seekable", "Provider returned no data")
            return target
        } catch (error: Exception) {
            target.delete()
            if (error is AccessError) throw error
            if (availableCacheBytes(directory) <= 0) {
                throw AccessError("insufficient_storage", "Not enough space to open the PDF")
            }
            Log.w(TAG, "Provider read failed: " + error.javaClass.simpleName + ": " + error.message)
            throw AccessError("not_seekable", "Provider does not expose a readable PDF")
        }
    }

    private fun open(uri: Uri): Map<String, String> {
        val handle = UUID.randomUUID().toString()
        if (uri.scheme == "file") {
            val path = localDocument(uri).also { FileInputStream(it).use { } }.path
            return mapOf("path" to path, "handleId" to handle)
        }
        val descriptor = providerDescriptor(uri)
        try {
            if (reopenable(descriptor)) {
                descriptors[handle] = descriptor
                return mapOf("path" to descriptorPath(descriptor), "handleId" to handle)
            }
            val copy = privateCopy(descriptor, handle)
            runCatching { descriptor.close() }
            descriptors[handle] = java.io.Closeable { copy.delete() }
            return mapOf("path" to copy.path, "handleId" to handle)
        } catch (error: Exception) {
            runCatching { descriptor.close() }
            throw error
        }
    }

    private fun forget(uri: Uri) {
        if (uri.scheme == "file") {
            val path = uri.path ?: return
            val file = File(path).canonicalFile
            val sharedDirectory = File(context.cacheDir, "shared-in").canonicalFile
            if (file.parentFile == sharedDirectory && file.exists()) {
                if (!appFile(file).delete()) {
                    throw IOException("Could not remove shared PDF cache file")
                }
            }
            return
        }
        requireResolved(uri)
        val grant = resolver.persistedUriPermissions.firstOrNull { it.uri == uri } ?: return
        val flags = (if (grant.isReadPermission) READ else 0) or
            (if (grant.isWritePermission) WRITE else 0)
        resolver.releasePersistableUriPermission(uri, flags)
    }

    private fun appFile(file: File): File {
        val canonical = file.canonicalFile
        val root = File(context.applicationInfo.dataDir).canonicalPath
        if (!file.isAbsolute || !canonical.path.startsWith(root + File.separator)) {
            throw AccessError("permission_lost", "Path must be in the app container")
        }
        return canonical
    }

    private fun localDocument(uri: Uri): File {
        if (uri.authority?.isNotEmpty() == true) throw AccessError("io_error", "Invalid file URI")
        val file = appFile(File(uri.path ?: throw AccessError("io_error", "Missing file path")))
        if (!file.isFile) {
            if (isReadOnlySharedCache(file)) {
                throw AccessError("shared_copy_missing", "Shared PDF copy does not exist")
            }
            throw FileNotFoundException("PDF does not exist")
        }
        return file
    }

    private fun isReadOnlySharedCache(file: File): Boolean {
        val sharedDirectory = File(context.cacheDir, "shared-in").canonicalPath
        return file.canonicalPath.startsWith(sharedDirectory + File.separator)
    }

    private fun canWrite(uri: Uri): Boolean {
        if (uri.scheme == "file") {
            val file = localDocument(uri)
            return !isReadOnlySharedCache(file) && file.canWrite() && file.parentFile?.canWrite() == true
        }
        requireGrant(uri, write = true)
        return resolver.query(uri, arrayOf(Document.COLUMN_FLAGS), null, null, null)?.use {
            it.moveToFirst() && (it.getInt(0) and Document.FLAG_SUPPORTS_WRITE) != 0
        } ?: false
    }

    private fun requireOriginal(actual: Fingerprint, expected: Fingerprint) {
        if (actual != expected) {
            throw AccessError("original_changed", "The original PDF changed during editing")
        }
    }

    private fun writeBack(uri: Uri, source: File, expectedOriginal: File?) {
        if (uri.scheme == "file" && isReadOnlySharedCache(localDocument(uri))) {
            throw AccessError("read_only", "Shared PDF copies cannot be overwritten")
        }
        if (uri.scheme != "file" && !runCatching { canWrite(uri) }.getOrDefault(false)) {
            throw AccessError("read_only", "Shared PDF does not allow write access")
        }
        if (!source.isFile) throw FileNotFoundException("Source file does not exist")
        val base = expectedOriginal?.inputStream()?.use(::fingerprint)
        val candidate = source.inputStream().use(::fingerprint)
        if (uri.scheme == "file") {
            val original = localDocument(uri)
            val before = original.inputStream().use(::fingerprint)
            if (base != null) requireOriginal(before, base)
            val directory = original.parentFile!!
            val stagingPrefix = ".writeback-" + keyDigest(original.path) + "-"
            removeOrphanedStages(directory, stagingPrefix)
            atomicCopy(original, candidate, stagingPrefix = stagingPrefix, beforeReplace = {
                requireOriginal(original.inputStream().use(::fingerprint), before)
            }) { source.inputStream() }
            syncDirectory(directory)
            return
        }

        requireGrant(uri, write = true)
        requireResolved(uri)
        val pending = pendingWrite(uri)
        val directory = pending.journal.parentFile!!
        if (directory.mkdir()) {
            syncDirectory(directory.parentFile!!)
        } else if (!directory.isDirectory) {
            throw IOException("Cannot create the write-back backup directory")
        }
        val writing = try {
            atomicCopy(pending.candidate, candidate) { source.inputStream() }
            atomicCopy(pending.backup) { input(uri) }
            val original = pending.backup.inputStream().use(::fingerprint)
            if (base != null) requireOriginal(original, base)
            val prepared = Journal(original, candidate, WriteState.prepared)
            saveJournal(pending, prepared)
            val writing = prepared.copy(state = WriteState.writing)
            saveJournal(pending, writing)
            // Persist the intent before the final read, as opening "wt" may truncate immediately.
            requireOriginal(input(uri).use(::fingerprint), original)
            writing
        } catch (error: Exception) {
            try {
                clearPending(pending)
            } catch (cleanupError: Exception) {
                error.addSuppressed(cleanupError)
            }
            throw error
        }
        try {
            writeVerified(uri, pending.candidate, candidate) {
                beginVerification(pending, writing, WriteState.verifying)
            }
        } catch (error: Exception) {
            if (error is AccessError && error.code == "verify_failed") throw needsReview()
            if (error is AccessError && error.code == "needs_review") throw error
            requireResolved(uri)
            throw error
        }
        finishWrite(pending, writing)
    }

    private fun needsReview() =
        AccessError("needs_review", "The PDF and its write-back backup need review")

    private fun copyWriteBackBackup(uri: Uri, directory: File): Boolean {
        if (uri.scheme != "content") return false
        val pending = pendingWrite(uri)
        val original = readJournal(pending)?.original ?: return false
        if (!pending.backup.isFile || pending.backup.inputStream().use(::fingerprint) != original) {
            return false
        }
        val snapshot = File(directory, "original-backup.pdf")
        atomicCopy(snapshot) { pending.backup.inputStream() }
        return snapshot.inputStream().use(::fingerprint) == original
    }

    private fun requireResolved(uri: Uri) {
        if (recover(uri) == "needs_review") throw needsReview()
    }

    private fun recover(uri: Uri): String? {
        if (uri.scheme != "content") throw AccessError("permission_lost", "Invalid document key")
        val pending = pendingWrite(uri)
        removeOrphanedStages(pending.journal.parentFile!!, ".writeback-")
        if (!pending.journal.exists()) {
            // Older versions kept only a backup, with no record of the intended write.
            clearPending(pending)
            return if (legacyBackup(uri).exists()) "needs_review" else null
        }
        val journal = readJournal(pending) ?: return "needs_review"
        if (!journal.state.requiresContent) {
            clearPending(pending)
            return null
        }
        val current = try {
            requireGrant(uri)
            input(uri).use(::fingerprint)
        } catch (_: Exception) {
            null
        }
        val content = try {
            current?.let { recoveryContent(pending, journal, it) } ?: RecoveryContent.READ_FAILED
        } catch (_: Exception) {
            RecoveryContent.READ_FAILED
        }
        when (recoveryAction(journal.state, content)) {
            RecoveryAction.CLEAR -> {
                clearPending(pending)
                return null
            }
            RecoveryAction.NEEDS_REVIEW -> return "needs_review"
            RecoveryAction.RESTORE -> Unit
        }
        val restoring = journal.copy(state = WriteState.restoring)
        try {
            requireGrant(uri, write = true)
            if (pending.backup.inputStream().use(::fingerprint) != journal.original) {
                return "needs_review"
            }
            if (journal.state != WriteState.restoring) saveJournal(pending, restoring)
            if (input(uri).use(::fingerprint) != current) return "needs_review"
        } catch (_: Exception) {
            return "needs_review"
        }
        try {
            writeVerified(uri, pending.backup, journal.original) {
                beginVerification(pending, restoring, WriteState.verifyingRestore)
            }
        } catch (_: Exception) {
            return "needs_review"
        }
        finishWrite(pending, restoring)
        return null
    }

    private fun recoveryContent(
        pending: PendingWrite,
        journal: Journal,
        current: Fingerprint,
    ): RecoveryContent = when {
        current == journal.original && current == journal.candidate ->
            if (journal.state == WriteState.verifying) RecoveryContent.CANDIDATE else RecoveryContent.ORIGINAL
        current == journal.original -> RecoveryContent.ORIGINAL
        current == journal.candidate -> RecoveryContent.CANDIDATE
        // A short, exact prefix is evidence of our interrupted sequential write.
        journal.state == WriteState.restoring &&
            matchesPrefix(pending.backup, journal.original, current) -> RecoveryContent.BACKUP_PREFIX
        (journal.state == WriteState.writing || journal.state == WriteState.restoring) &&
            matchesPrefix(pending.candidate, journal.candidate, current) -> RecoveryContent.CANDIDATE_PREFIX
        else -> RecoveryContent.MISMATCH
    }

    private fun matchesPrefix(file: File, expected: Fingerprint, current: Fingerprint): Boolean =
        current.size < expected.size &&
            file.isFile &&
            file.inputStream().use(::fingerprint) == expected &&
            file.inputStream().use { fingerprint(it, current.size) } == current

    private fun beginVerification(pending: PendingWrite, journal: Journal, state: WriteState) {
        try {
            saveJournal(pending, journal.copy(state = state))
        } catch (error: Exception) {
            throw needsReview().apply { addSuppressed(error) }
        }
    }

    private fun finishWrite(pending: PendingWrite, journal: Journal) {
        try {
            saveJournal(pending, journal.copy(state = WriteState.complete))
            clearPending(pending)
        } catch (_: Exception) {
            Log.w("FileAccessChannel", "Write-back succeeded; journal cleanup will be retried")
        }
    }

    private fun saveJournal(pending: PendingWrite, journal: Journal) {
        val data = JSONObject()
            .put("originalSha256", journal.original.digest)
            .put("originalSize", journal.original.size)
            .put("candidateSha256", journal.candidate.digest)
            .put("candidateSize", journal.candidate.size)
            .put("state", journal.state.name)
        atomicCopy(pending.journal) { data.toString().byteInputStream() }
        syncDirectory(pending.journal.parentFile!!)
    }

    private fun readJournal(pending: PendingWrite): Journal? = try {
        val data = JSONObject(pending.journal.readText())
        Journal(
            Fingerprint(data.getLong("originalSize"), data.getString("originalSha256")),
            Fingerprint(data.getLong("candidateSize"), data.getString("candidateSha256")),
            WriteState.valueOf(data.getString("state")),
        )
    } catch (_: JSONException) {
        null
    } catch (_: IllegalArgumentException) {
        null
    } catch (_: IOException) {
        null
    }

    private fun clearPending(pending: PendingWrite) {
        if (pending.journal.exists()) {
            if (!pending.journal.delete()) throw IOException("Cannot remove the write-back journal")
            syncDirectory(pending.journal.parentFile!!)
        }
        for (file in listOf(pending.backup, pending.candidate)) {
            if (file.exists() && !file.delete()) {
                throw IOException("Cannot remove the write-back staging file")
            }
        }
    }

    private fun syncDirectory(directory: File) {
        val fd = try {
            Os.open(directory.path, OsConstants.O_RDONLY, 0)
        } catch (_: ErrnoException) {
            // The staged files are already synced. Directory sync is best effort if open fails.
            return
        }
        try {
            try {
                Os.fsync(fd)
            } catch (error: ErrnoException) {
                if (error.errno != OsConstants.EINVAL && error.errno != OsConstants.EROFS &&
                    error.errno != OsConstants.EOPNOTSUPP && error.errno != OsConstants.ENOSYS
                ) throw error
            }
        } finally {
            try {
                Os.close(fd)
            } catch (_: ErrnoException) {
                Log.w("FileAccessChannel", "Could not close the write-back directory descriptor")
            }
        }
    }

    private fun keyDigest(key: String): String =
        hex(MessageDigest.getInstance("SHA-256").digest(key.toByteArray()))

    private fun pendingWrite(uri: Uri): PendingWrite =
        PendingWrite(File(context.noBackupFilesDir, "writeback/" + keyDigest(uri.toString()) + ".json"))

    private fun legacyBackup(uri: Uri): File {
        val digest = MessageDigest.getInstance("SHA-1").digest(uri.toString().toByteArray())
        return File(context.filesDir, "writeback-backup/" + hex(digest) + ".pdf")
    }

    private fun atomicCopy(
        target: File,
        expected: Fingerprint? = null,
        stagingPrefix: String = ".writeback-",
        beforeReplace: () -> Unit = {},
        input: () -> InputStream,
    ) {
        val staged = File.createTempFile(stagingPrefix, ".tmp", target.parentFile)
        try {
            staged.outputStream().use { output ->
                input().use { it.copyTo(output) }
                output.fd.sync()
            }
            if (expected != null && staged.inputStream().use(::fingerprint) != expected) {
                throw AccessError("verify_failed", "Saved bytes did not match the source")
            }
            beforeReplace()
            Os.rename(staged.path, target.path)
        } finally {
            staged.delete()
        }
    }

    private fun removeOrphanedStages(directory: File, prefix: String) {
        val stageName = Regex(Regex.escape(prefix) + "[0-9]+\\.tmp")
        directory.listFiles()?.forEach { file ->
            if (stageName.matches(file.name) && file.isFile) file.delete()
        }
    }

    private fun input(uri: Uri): InputStream =
        resolver.openInputStream(uri) ?: throw IOException("Provider did not return an input stream")

    private fun writeVerified(
        uri: Uri,
        source: File,
        expected: Fingerprint,
        beforeClose: () -> Unit = {},
    ) {
        val output = resolver.openOutputStream(uri, "wt")
            ?: throw IOException("Provider did not return an output stream")
        output.use { stream ->
            source.inputStream().use { it.copyTo(stream) }
            if (stream is FileOutputStream) {
                try {
                    stream.fd.sync()
                } catch (_: IOException) {
                    // Some providers expose a pipe instead of a syncable file.
                }
            }
            // The provider may commit on close. Persist the verification phase first.
            beforeClose()
        }
        val actual = try {
            input(uri).use(::fingerprint)
        } catch (_: Exception) {
            null
        }
        if (actual != expected) {
            throw AccessError("verify_failed", "Saved bytes did not match the source")
        }
    }

    private fun fingerprint(input: InputStream): Fingerprint = fingerprint(input, Long.MAX_VALUE)

    private fun fingerprint(input: InputStream, limit: Long): Fingerprint {
        val digest = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(64 * 1024)
        var size = 0L
        while (size < limit) {
            val count = input.read(buffer, 0, minOf(buffer.size.toLong(), limit - size).toInt())
            if (count == -1) break
            digest.update(buffer, 0, count)
            size += count
        }
        return Fingerprint(size, hex(digest.digest()))
    }

    private fun hex(bytes: ByteArray) = bytes.joinToString("") { "%02x".format(it) }
}

private class AccessError(val code: String, message: String) : IOException(message)

private fun providerTimeout() =
    AccessError("provider_timeout", "The file provider timed out")

internal fun <T> runProviderRequest(
    workers: ThreadPoolExecutor,
    main: Handler,
    disposed: AtomicBoolean,
    timeoutMillis: Long,
    complete: (Result<T>) -> Unit,
    discard: (T) -> Unit,
    action: (() -> Boolean) -> T,
) {
    val finished = AtomicBoolean(false)
    val timeout = Runnable {
        if (finished.compareAndSet(false, true) && !disposed.get()) {
            complete(Result.failure(providerTimeout()))
        }
    }
    main.postDelayed(timeout, timeoutMillis)
    try {
        workers.execute {
            val output = runCatching { action { finished.get() || disposed.get() } }
            if (finished.compareAndSet(false, true)) {
                main.removeCallbacks(timeout)
                main.post {
                    if (!disposed.get()) complete(output)
                    else output.onSuccess { runCatching { discard(it) } }
                }
            } else {
                output.onSuccess { runCatching { discard(it) } }
            }
        }
    } catch (_: RejectedExecutionException) {
        main.removeCallbacks(timeout)
        complete(Result.failure(AccessError("provider_busy", "File provider workers are busy")))
    }
}

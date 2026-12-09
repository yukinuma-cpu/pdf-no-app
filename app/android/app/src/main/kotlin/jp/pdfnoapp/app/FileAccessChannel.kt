package jp.pdfnoapp.app

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.provider.DocumentsContract.Document
import android.provider.OpenableColumns
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONException
import org.json.JSONObject
import java.io.File
import java.io.FileInputStream
import java.io.FileNotFoundException
import java.io.IOException
import java.io.InputStream
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.Executors

internal class FileAccessChannel(
    private val activity: Activity,
    messenger: BinaryMessenger,
) {
    companion object {
        const val PICK_REQUEST = 0x5041
        const val EXPORT_REQUEST = 0x5042
        private const val READ = Intent.FLAG_GRANT_READ_URI_PERMISSION
        private const val WRITE = Intent.FLAG_GRANT_WRITE_URI_PERMISSION

        // Serialize access even across activity/engine recreation.
        private val io = Executors.newSingleThreadExecutor()
    }

    private class AccessError(val code: String, message: String) : IOException(message)
    private data class Fingerprint(val size: Long, val digest: String)
    private enum class WriteState { prepared, writing, complete }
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
    private val descriptors = mutableMapOf<String, ParcelFileDescriptor>()
    private var pendingPicker: MethodChannel.Result? = null
    private var exportSource: File? = null

    init {
        channel.setMethodCallHandler(::handle)
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        pendingPicker?.error("cancelled", "Picker closed", null)
        pendingPicker = null
        io.execute {
            descriptors.values.forEach { runCatching { it.close() } }
            descriptors.clear()
        }
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "pickPdfs") {
            pick(call.argument<Boolean>("multiple") ?: true, result)
            return
        }
        if (call.method == "exportPdf") {
            export(call, result)
            return
        }
        when (call.method) {
            "openForRead", "close", "isAccessible", "canWrite", "writeBack", "recoverWriteBack",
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
                    readableDescriptor(uri).close()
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
            "forget" -> forget(uri)
            else -> error("Unexpected file access operation")
        }
    }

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
    private fun pick(multiple: Boolean, result: MethodChannel.Result) {
        if (pendingPicker != null) {
            result.error("io_error", "A picker is already open", null)
            return
        }
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "application/pdf"
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, multiple)
            addFlags(READ or WRITE or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
        }
        pendingPicker = result
        try {
            activity.startActivityForResult(intent, PICK_REQUEST)
        } catch (error: Exception) {
            pendingPicker = null
            result.error("io_error", error.message, null)
        }
    }

    @Suppress("DEPRECATION")
    private fun export(call: MethodCall, result: MethodChannel.Result) {
        if (pendingPicker != null) {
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
        runIo(result) {
            if (uris.isEmpty()) throw AccessError("cancelled", "No PDF selected")
            val documents = uris.map { uri -> metadata(uri) }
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

    private fun metadata(uri: Uri): Map<String, Any?> {
        var name = uri.lastPathSegment ?: "PDF"
        var size: Long? = null
        val columns = arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
        resolver.query(uri, columns, null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) {
                val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                val sizeIndex = cursor.getColumnIndex(OpenableColumns.SIZE)
                if (nameIndex >= 0) name = cursor.getString(nameIndex) ?: name
                if (sizeIndex >= 0 && !cursor.isNull(sizeIndex)) {
                    size = cursor.getLong(sizeIndex).takeIf { it >= 0 }
                }
            }
        }
        return mapOf("documentKey" to uri.toString(), "displayName" to name, "size" to size)
    }

    private fun requireGrant(uri: Uri, write: Boolean = false) {
        if (uri.scheme != "content" || resolver.persistedUriPermissions.none {
                it.uri == uri && it.isReadPermission && (!write || it.isWritePermission)
            }) {
            throw AccessError("permission_lost", "PDF access expired. Select the PDF again.")
        }
    }

    private fun readableDescriptor(uri: Uri): ParcelFileDescriptor {
        requireGrant(uri)
        val descriptor = resolver.openFileDescriptor(uri, "r")
            ?: throw IOException("Provider did not return a file descriptor")
        try {
            // PDFium requires random access and must be able to reopen this path.
            FileInputStream(descriptorPath(descriptor)).use {
                Os.lseek(it.fd, 0, OsConstants.SEEK_SET)
            }
            return descriptor
        } catch (error: Exception) {
            runCatching { descriptor.close() }
            throw AccessError("io_error", "Provider does not expose a seekable PDF path")
        }
    }

    private fun descriptorPath(descriptor: ParcelFileDescriptor) = "/proc/self/fd/" + descriptor.fd

    private fun open(uri: Uri): Map<String, String> {
        val handle = UUID.randomUUID().toString()
        val path = if (uri.scheme == "file") {
            localDocument(uri).also { FileInputStream(it).use { } }.path
        } else {
            val descriptor = readableDescriptor(uri)
            descriptors[handle] = descriptor
            descriptorPath(descriptor)
        }
        return mapOf("path" to path, "handleId" to handle)
    }

    private fun forget(uri: Uri) {
        if (uri.scheme == "file") return
        val grant = resolver.persistedUriPermissions.firstOrNull { it.uri == uri } ?: return
        requireResolved(uri)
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
        if (!file.isFile) throw FileNotFoundException("PDF does not exist")
        return file
    }

    private fun canWrite(uri: Uri): Boolean {
        if (uri.scheme == "file") {
            val file = localDocument(uri)
            return file.canWrite() && file.parentFile?.canWrite() == true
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
        if (!source.isFile) throw FileNotFoundException("Source file does not exist")
        val base = expectedOriginal?.inputStream()?.use(::fingerprint)
        val candidate = source.inputStream().use(::fingerprint)
        if (uri.scheme == "file") {
            val original = localDocument(uri)
            val before = original.inputStream().use(::fingerprint)
            if (base != null) requireOriginal(before, base)
            atomicCopy(original, candidate, beforeReplace = {
                requireOriginal(original.inputStream().use(::fingerprint), before)
            }) { source.inputStream() }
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
            requireOriginal(input(uri).use(::fingerprint), original)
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
            writeVerified(uri, pending.candidate, candidate)
        } catch (error: Exception) {
            try {
                requireResolved(uri)
            } catch (restoreError: Exception) {
                if (restoreError is AccessError && restoreError.code == "needs_review") throw restoreError
                throw AccessError("io_error", "Write failed and recovery is pending: " + restoreError.message)
            }
            throw error
        }
        saveJournal(pending, writing.copy(state = WriteState.complete))
        clearPending(pending)
    }

    private fun requireResolved(uri: Uri) {
        if (recover(uri) == "needs_review") {
            throw AccessError("needs_review", "The PDF and its write-back backup need review")
        }
    }

    private fun recover(uri: Uri): String? {
        if (uri.scheme != "content") throw AccessError("permission_lost", "Invalid document key")
        val pending = pendingWrite(uri)
        if (!pending.journal.exists()) {
            // Older versions kept only a backup, with no record of the intended write.
            clearPending(pending)
            return if (legacyBackup(uri).exists()) "needs_review" else null
        }
        val journal = readJournal(pending) ?: return "needs_review"
        requireGrant(uri)
        val current = input(uri).use(::fingerprint)
        if (current == journal.candidate || current == journal.original) {
            clearPending(pending)
            return null
        }
        // A short, exact prefix is evidence of our interrupted sequential write. An
        // arbitrary mismatch during writing can also be a concurrent provider update.
        if (journal.state != WriteState.writing ||
            current.size >= journal.candidate.size ||
            !pending.candidate.isFile ||
            pending.candidate.inputStream().use(::fingerprint) != journal.candidate ||
            pending.candidate.inputStream().use { fingerprint(it, current.size) } != current ||
            !pending.backup.isFile ||
            pending.backup.inputStream().use(::fingerprint) != journal.original
        ) {
            return "needs_review"
        }
        requireGrant(uri, write = true)
        if (input(uri).use(::fingerprint) != current) return "needs_review"
        writeVerified(uri, pending.backup, journal.original)
        clearPending(pending)
        return null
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
            Os.fsync(fd)
        } finally {
            Os.close(fd)
        }
    }

    private fun pendingWrite(uri: Uri): PendingWrite {
        val digest = MessageDigest.getInstance("SHA-256").digest(uri.toString().toByteArray())
        return PendingWrite(File(context.noBackupFilesDir, "writeback/" + hex(digest) + ".json"))
    }

    private fun legacyBackup(uri: Uri): File {
        val digest = MessageDigest.getInstance("SHA-1").digest(uri.toString().toByteArray())
        return File(context.filesDir, "writeback-backup/" + hex(digest) + ".pdf")
    }

    private fun atomicCopy(
        target: File,
        expected: Fingerprint? = null,
        beforeReplace: () -> Unit = {},
        input: () -> InputStream,
    ) {
        val staged = File.createTempFile(".writeback-", ".tmp", target.parentFile)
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

    private fun input(uri: Uri): InputStream =
        resolver.openInputStream(uri) ?: throw IOException("Provider did not return an input stream")

    private fun writeVerified(uri: Uri, source: File, expected: Fingerprint) {
        val output = resolver.openOutputStream(uri, "wt")
            ?: throw IOException("Provider did not return an output stream")
        output.use { stream -> source.inputStream().use { it.copyTo(stream) } }
        if (input(uri).use(::fingerprint) != expected) {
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

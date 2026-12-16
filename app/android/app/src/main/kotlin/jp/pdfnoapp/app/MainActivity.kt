package jp.pdfnoapp.app

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.system.Os
import android.view.WindowInsets
import android.view.WindowInsetsController
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var disposeOcr: (() -> Unit)? = null
    private var fileAccess: FileAccessChannel? = null
    private var readerSystemUi: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        // Rust's std::env::temp_dir() falls back to /data/local/tmp on Android, which apps
        // cannot write. The native editors create their scratch and journal directories
        // there unless TMPDIR names an app-owned directory.
        Os.setenv("TMPDIR", cacheDir.absolutePath, true)
        super.configureFlutterEngine(flutterEngine)
        fileAccess = FileAccessChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        receiveIncomingIntent(intent)
        disposeOcr = registerOcr(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        readerSystemUi = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "jp.pdfnoapp.app/reader_system_ui",
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                if (call.method == "setGestureExclusion") {
                    // Edge strips that open the reader's side menus. Android
                    // caps the excluded height per edge (200dp).
                    if (Build.VERSION.SDK_INT >= 29) {
                        val rects = (call.arguments as? List<*>).orEmpty().mapNotNull { item ->
                            val values = (item as? List<*>)?.mapNotNull { (it as? Number)?.toInt() }
                            if (values == null || values.size != 4) {
                                null
                            } else {
                                android.graphics.Rect(values[0], values[1], values[2], values[3])
                            }
                        }
                        window.decorView.systemGestureExclusionRects = rects
                    }
                    result.success(null)
                    return@setMethodCallHandler
                }
                val immersive = call.arguments as? Boolean
                if (call.method != "setImmersive" || immersive == null) {
                    result.notImplemented()
                } else {
                    if (Build.VERSION.SDK_INT >= 35) {
                        // Edge-to-edge remains enabled while the reader hides system bars.
                        window.insetsController?.let { controller ->
                            val bars = WindowInsets.Type.statusBars() or WindowInsets.Type.navigationBars()
                            if (immersive) {
                                controller.systemBarsBehavior =
                                    WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
                                controller.hide(bars)
                            } else {
                                controller.show(bars)
                                controller.systemBarsBehavior = WindowInsetsController.BEHAVIOR_DEFAULT
                            }
                        }
                    }
                    result.success(null)
                }
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        disposeOcr?.invoke()
        disposeOcr = null
        fileAccess?.dispose()
        fileAccess = null
        readerSystemUi?.setMethodCallHandler(null)
        readerSystemUi = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        receiveIncomingIntent(intent)
    }

    @Suppress("DEPRECATION")
    private fun receiveIncomingIntent(intent: Intent?) {
        if (intent == null || intent.action !in setOf(
                Intent.ACTION_VIEW,
                Intent.ACTION_SEND,
                Intent.ACTION_SEND_MULTIPLE,
            )
        ) return
        setIntent(Intent(this, MainActivity::class.java).setAction(Intent.ACTION_MAIN))
        // The resolved MIME type can be missing or generic (application/octet-stream).
        // The %PDF- header check in FileAccessChannel decides; only reject explicit non-PDF types.
        val type = intent.type
        if (type != null && type != "application/pdf" && type != "application/octet-stream" &&
            !type.startsWith("*/") && type != "application/x-pdf"
        ) {
            fileAccess?.rejectIncoming("not_pdf")
            return
        }
        val uris = linkedSetOf<Uri>()
        var limitExceeded = false
        fun addUri(uri: Uri?) {
            if (uri == null || uri in uris) return
            if (uris.size == FileAccessChannel.MAX_INCOMING_DOCUMENTS) {
                limitExceeded = true
            } else {
                uris.add(uri)
            }
        }
        when (intent.action) {
            Intent.ACTION_VIEW -> addUri(intent.data)
            Intent.ACTION_SEND -> {
                val stream = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri
                }
                addUri(stream)
            }
            Intent.ACTION_SEND_MULTIPLE -> {
                val streams = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)
                }
                streams?.forEach { uri -> addUri(uri) }
            }
        }
        intent.clipData?.let { clip ->
            for (index in 0 until clip.itemCount) {
                addUri(clip.getItemAt(index).uri)
            }
        }
        if (uris.isEmpty()) {
            fileAccess?.rejectIncoming("invalid_pdf")
        } else {
            fileAccess?.receiveIncomingUris(uris.toList(), intent.flags, limitExceeded)
        }
    }

    @Deprecated("Uses FlutterActivity's activity result callback")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == FileAccessChannel.PICK_REQUEST) {
            fileAccess?.picked(resultCode == Activity.RESULT_OK, data)
        } else if (requestCode == FileAccessChannel.EXPORT_REQUEST) {
            fileAccess?.exported(resultCode == Activity.RESULT_OK, data?.data)
        } else if (requestCode == FileAccessChannel.SCAN_REQUEST) {
            fileAccess?.scanned(resultCode, data)
        }
    }
}

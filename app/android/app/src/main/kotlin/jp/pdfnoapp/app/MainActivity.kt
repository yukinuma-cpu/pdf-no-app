package jp.pdfnoapp.app

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.view.WindowInsets
import android.view.WindowInsetsController
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var fileAccess: FileAccessChannel? = null
    private var readerSystemUi: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        fileAccess = FileAccessChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        receiveIncomingIntent(intent)
        readerSystemUi = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "jp.pdfnoapp.app/reader_system_ui",
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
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
        if (intent == null || intent.action !in setOf(Intent.ACTION_VIEW, Intent.ACTION_SEND)) return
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
        val uri = when (intent.action) {
            Intent.ACTION_VIEW -> intent.data
            Intent.ACTION_SEND -> {
                val stream = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri
                }
                stream ?: intent.clipData?.takeIf { it.itemCount > 0 }?.getItemAt(0)?.uri
            }
            else -> null
        }
        if (uri == null) {
            fileAccess?.rejectIncoming("invalid_pdf")
        } else {
            fileAccess?.receiveIncomingUri(uri, intent.flags)
        }
    }

    @Deprecated("Uses FlutterActivity's activity result callback")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == FileAccessChannel.PICK_REQUEST) {
            fileAccess?.picked(resultCode == Activity.RESULT_OK, data)
        } else if (requestCode == FileAccessChannel.EXPORT_REQUEST) {
            fileAccess?.exported(resultCode == Activity.RESULT_OK, data?.data)
        }
    }
}

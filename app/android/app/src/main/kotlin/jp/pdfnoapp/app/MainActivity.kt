package jp.pdfnoapp.app

import android.app.Activity
import android.content.Intent
import android.os.Build
import android.view.WindowInsets
import android.view.WindowInsetsController
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import pdfnoapp.ocr.registerOcr

class MainActivity : FlutterActivity() {
    private var fileAccess: FileAccessChannel? = null
    private var disposeOcr: (() -> Unit)? = null
    private var readerSystemUi: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        fileAccess = FileAccessChannel(this, flutterEngine.dartExecutor.binaryMessenger)
        disposeOcr = registerOcr(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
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
        disposeOcr?.invoke()
        disposeOcr = null
        readerSystemUi?.setMethodCallHandler(null)
        readerSystemUi = null
        super.cleanUpFlutterEngine(flutterEngine)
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

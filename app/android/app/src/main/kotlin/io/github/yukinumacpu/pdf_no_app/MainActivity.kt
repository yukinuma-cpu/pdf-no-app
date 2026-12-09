package io.github.yukinumacpu.pdf_no_app

import android.app.Activity
import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
    private var fileAccess: FileAccessChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        fileAccess = FileAccessChannel(this, flutterEngine.dartExecutor.binaryMessenger)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        fileAccess?.dispose()
        fileAccess = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    @Deprecated("Uses FlutterActivity's activity result callback")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == FileAccessChannel.PICK_REQUEST) {
            fileAccess?.picked(resultCode == Activity.RESULT_OK, data)
        }
    }
}

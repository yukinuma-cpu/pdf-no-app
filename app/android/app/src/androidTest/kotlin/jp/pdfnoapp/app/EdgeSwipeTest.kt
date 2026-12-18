package jp.pdfnoapp.app

import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.ParcelFileDescriptor
import android.util.Log
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.UiObject2
import java.io.ByteArrayOutputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.regex.Pattern
import org.junit.After
import org.junit.Assert.fail
import org.junit.Assume.assumeTrue
import org.junit.Test

/**
 * Swipes from the outer thirds open the side menus under gesture navigation (#280).
 *
 * The swipes are injected as system input under gesture navigation, so this
 * also checks that the app stays in front. On the CI emulator a back swipe
 * injected through UiAutomation never reaches the system gesture. System Back
 * at the physical edges is checked by hand on a phone.
 */
class EdgeSwipeTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val device = UiDevice.getInstance(instrumentation)
    private val app = instrumentation.targetContext.packageName
    private val fileName = "edge-swipe-test-${System.currentTimeMillis()}.pdf"
    private val sharedPath = "/sdcard/Download/$fileName"

    @After
    fun restore() {
        runCatching { shell("rm -f $sharedPath") }
        runCatching { shell("cmd overlay enable-exclusive --category $THREE_BUTTON") }
    }

    @Test
    fun edgeSwipesOpenSideMenusUnderGestureNavigation() {
        assumeTrue(Build.VERSION.SDK_INT >= 31) // executeShellCommandRw
        if (!shell("cmd overlay list").contains(GESTURAL)) fail("No gesture navigation overlay", "overlay")
        shell("cmd overlay enable-exclusive --category $GESTURAL")
        // navigation_mode 2 is gesture navigation; the swipes prove nothing without it.
        val modeDeadline = System.currentTimeMillis() + 20_000
        var mode = ""
        while (System.currentTimeMillis() < modeDeadline) {
            mode = shell("settings get secure navigation_mode").trim()
            if (mode == "2") break
            Thread.sleep(500)
        }
        Log.i(TAG, "navigation_mode=$mode overlays=${shell("cmd overlay list").lines().filter { "navbar" in it }}")
        if (mode != "2") fail("Gesture navigation did not turn on (navigation_mode=$mode)", "mode")
        Thread.sleep(3_000)

        writeAsShell(sharedPath, onePagePdf())
        // executeShellCommand does not parse quotes, so take the URI from the scan
        // instead of a MediaStore query with a where clause.
        val uri = scan(sharedPath) ?: fail("Not in MediaStore after the scan", "mediastore")
        shell("am start -W -a android.intent.action.VIEW -d $uri -t application/pdf --grant-read-uri-permission -p $app")
        val tabs = waitFor("Open tabs.*|開いているタブ.*", 60) ?: fail("Reader did not open", "reader")
        Thread.sleep(2_000) // let the document finish loading

        val width = device.displayWidth
        // Use the reader area below the top bar.
        val y = (tabs.visibleBounds.bottom + device.displayHeight) / 2

        swipe(fromLeft = true, y = y)
        waitFor("Close tab|タブを閉じる", 10) ?: fail("Left edge swipe did not open the tab list", "left")
        assertInApp("left")
        device.pressBack()
        waitGone("Close tab|タブを閉じる") ?: fail("Tab list did not close", "left-close")

        swipe(fromLeft = false, y = y)
        waitFor("Thumbnails|サムネイル", 10) ?: fail("Right edge swipe did not open the thumbnails", "right")
        assertInApp("right")
        device.pressBack()
        waitGone("Thumbnails|サムネイル") ?: fail("Thumbnails did not close", "right-close")

        // The start zones are thirds of the reader area, so they must work in
        // landscape too.
        device.setOrientationLeft()
        try {
            Thread.sleep(2_000)
            val tabsLand = waitFor("Open tabs.*|開いているタブ.*", 20) ?: fail("Reader lost after rotation", "rotate")
            val yLand = (tabsLand.visibleBounds.bottom + device.displayHeight) / 2
            swipe(fromLeft = true, y = yLand)
            waitFor("Close tab|タブを閉じる", 10) ?: fail("Left swipe did not open the tab list in landscape", "left-land")
            device.pressBack()
            waitGone("Close tab|タブを閉じる") ?: fail("Tab list did not close in landscape", "left-land-close")
            swipe(fromLeft = false, y = yLand)
            waitFor("Thumbnails|サムネイル", 10) ?: fail("Right swipe did not open the thumbnails in landscape", "right-land")
            device.pressBack()
        } finally {
            device.setOrientationNatural()
            device.unfreezeRotation()
        }

        // System Back at the physical edge requires a phone check.
        Log.i(TAG, "edge swipes ok at y=$y, width=$width")
    }

    private fun swipe(fromLeft: Boolean, y: Int) {
        val width = device.displayWidth
        val startX = if (fromLeft) width / 4 else width * 3 / 4
        val endX = if (fromLeft) width * 6 / 10 else width * 4 / 10
        device.swipe(startX, y, endX, y, 25)
    }

    private fun assertInApp(tag: String) {
        if (device.currentPackageName != app) fail("Left the app (${device.currentPackageName})", tag)
    }

    /** Flutter exposes labels as text or as content descriptions depending on the widget. */
    private fun label(regex: String): UiObject2? {
        val pattern = Pattern.compile(regex, Pattern.DOTALL)
        return device.findObject(By.pkg(app).text(pattern)) ?: device.findObject(By.pkg(app).desc(pattern))
    }

    private fun waitFor(regex: String, seconds: Long): UiObject2? {
        val deadline = System.currentTimeMillis() + seconds * 1000
        while (System.currentTimeMillis() < deadline) {
            label(regex)?.let { return it }
            Thread.sleep(300)
        }
        return null
    }

    private fun waitGone(regex: String): Unit? {
        val deadline = System.currentTimeMillis() + 10_000
        while (System.currentTimeMillis() < deadline) {
            if (label(regex) == null) return Unit
            Thread.sleep(300)
        }
        return null
    }

    private fun fail(message: String, tag: String): Nothing {
        // connectedAndroidTest uninstalls the app afterwards, so log the screen instead of saving it.
        runCatching {
            val xml = ByteArrayOutputStream().also { device.dumpWindowHierarchy(it) }.toString()
            xml.chunked(3000).forEach { Log.i(TAG, "$tag: $it") }
        }
        fail(message)
        error("unreachable")
    }

    private fun writeAsShell(path: String, bytes: ByteArray) {
        val (output, input) = instrumentation.uiAutomation.executeShellCommandRw("tee $path")
        ParcelFileDescriptor.AutoCloseOutputStream(input).use { it.write(bytes) }
        ParcelFileDescriptor.AutoCloseInputStream(output).use { it.readBytes() }
        if (!shell("ls -l $path").contains(fileName)) fail("Shell did not write the PDF", "write")
    }

    private fun shell(command: String): String =
        ParcelFileDescriptor.AutoCloseInputStream(
            instrumentation.uiAutomation.executeShellCommand(command),
        ).use { String(it.readBytes()) }

    private fun scan(path: String): Uri? {
        val done = CountDownLatch(1)
        var scanned: Uri? = null
        MediaScannerConnection.scanFile(instrumentation.targetContext, arrayOf(path), null) { _, uri ->
            scanned = uri
            done.countDown()
        }
        done.await(20, TimeUnit.SECONDS)
        return scanned
    }

    private fun onePagePdf(): ByteArray {
        val content = "0 0 1 rg 30 30 240 240 re f"
        val objects = listOf(
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] /Contents 4 0 R >>",
            "<< /Length ${content.length} >>\nstream\n$content\nendstream",
        )
        val out = ByteArrayOutputStream()
        out.write("%PDF-1.4\n".toByteArray())
        val offsets = objects.mapIndexed { index, body ->
            val offset = out.size()
            out.write("${index + 1} 0 obj\n$body\nendobj\n".toByteArray())
            offset
        }
        val xref = out.size()
        val table = StringBuilder("xref\n0 ${objects.size + 1}\n0000000000 65535 f \n")
        offsets.forEach { table.append(String.format("%010d 00000 n \n", it)) }
        table.append("trailer\n<< /Size ${objects.size + 1} /Root 1 0 R >>\nstartxref\n$xref\n%%EOF\n")
        out.write(table.toString().toByteArray())
        return out.toByteArray()
    }

    private companion object {
        const val TAG = "EdgeSwipeTest"
        const val GESTURAL = "com.android.internal.systemui.navbar.gestural"
        const val THREE_BUTTON = "com.android.internal.systemui.navbar.threebutton"
    }
}

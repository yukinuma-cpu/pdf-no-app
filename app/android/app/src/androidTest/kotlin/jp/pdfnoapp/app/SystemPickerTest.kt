package jp.pdfnoapp.app

import android.content.Intent
import android.media.MediaScannerConnection
import android.os.Build
import android.os.ParcelFileDescriptor
import android.util.Log
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.UiObject2
import androidx.test.uiautomator.Until
import java.io.ByteArrayOutputStream
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.regex.Pattern
import org.junit.After
import org.junit.Assert.assertNotNull
import org.junit.Assert.fail
import org.junit.Assume.assumeTrue
import org.junit.Test

/**
 * Opens a PDF through the real system picker (DocumentsUI), the path users take (#257).
 *
 * The PDF is written to the shared Download folder by the shell user, so this app does
 * not own it and holds no storage permission: the same situation as a PDF saved by a
 * browser on a real device. Integration tests only cover file:// paths in the app
 * container, which never reach the provider descriptor code.
 */
class SystemPickerTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val device = UiDevice.getInstance(instrumentation)
    private val fileName = "saf-picker-test-${System.currentTimeMillis()}.pdf"
    private val sharedPath = "/sdcard/Download/$fileName"

    @After
    fun removeSharedPdf() {
        runCatching { shell("rm -f $sharedPath") }
    }

    @Test
    fun opensPdfPickedFromDownloadsThroughDocumentsUi() {
        assumeTrue(Build.VERSION.SDK_INT >= 31) // executeShellCommandRw
        writeAsShell(sharedPath, onePagePdf())
        scan(sharedPath)

        val context = instrumentation.targetContext
        val launch = context.packageManager.getLaunchIntentForPackage(context.packageName)
            ?: error("No launch intent")
        context.startActivity(launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK))

        val open = waitFor("Open PDFs.*|PDFを開く.*", 60)
            ?: fail("Home screen did not show the open button", "home")
        open.click()

        val picker = Pattern.compile("com\\.(google\\.)?android\\.documentsui")
        assertNotNull("System picker did not appear", device.wait(Until.hasObject(By.pkg(picker)), 20_000))
        val item = findInDownloads(picker) ?: fail("Picked file not listed in Downloads", "picker")
        item.click()
        // A multi-select picker that stays open after the tap needs its confirm button.
        if (!device.wait(Until.gone(By.pkg(picker)), 3_000)) {
            device.findObject(By.pkg(picker).text(Pattern.compile("(?i)select|選択")))?.click()
        }

        val notSeekable = ".*Save the PDF to your device and choose it again.*|.*PDFを端末に保存してから.*"
        // The viewer shows the page counter and a tab titled with the file name.
        val opened = ".*(\\b1\\s*/\\s*1\\b|" + Pattern.quote(fileName.removeSuffix(".pdf")) + ").*"
        val deadline = System.currentTimeMillis() + 45_000
        while (System.currentTimeMillis() < deadline) {
            if (label(notSeekable) != null) fail("App reported not_seekable for a picked PDF", "not-seekable")
            if (label(opened) != null) return
            Thread.sleep(500)
        }
        fail("Picked PDF did not open in the viewer", "not-opened")
    }

    private fun findInDownloads(picker: Pattern): UiObject2? {
        val file = By.pkg(picker).text(fileName)
        device.wait(Until.findObject(file), 5_000)?.let { return it }
        // Open the roots drawer and choose Downloads.
        device.findObject(By.pkg(picker).desc(Pattern.compile("(?i)show roots|ルートを表示")))?.click()
        device.wait(Until.findObject(By.pkg(picker).text(Pattern.compile("(?i)downloads?|ダウンロード"))), 10_000)
            ?.click()
        device.wait(Until.findObject(file), 10_000)?.let { return it }
        // Fall back to search, which covers both list and grid layouts.
        device.findObject(By.pkg(picker).desc(Pattern.compile("(?i)search|検索")))?.click()
        device.wait(Until.findObject(By.pkg(picker).focused(true)), 5_000)?.text = fileName
        device.pressEnter()
        return device.wait(Until.findObject(file), 15_000)
    }

    /** Flutter exposes labels as text or as content descriptions depending on the widget. */
    private fun label(regex: String): UiObject2? {
        val pattern = Pattern.compile(regex, Pattern.DOTALL)
        val app = instrumentation.targetContext.packageName
        return device.findObject(By.pkg(app).text(pattern))
            ?: device.findObject(By.pkg(app).desc(pattern))
    }

    private fun waitFor(regex: String, seconds: Long): UiObject2? {
        val deadline = System.currentTimeMillis() + seconds * 1000
        while (System.currentTimeMillis() < deadline) {
            label(regex)?.let { return it }
            Thread.sleep(500)
        }
        return null
    }

    private fun fail(message: String, tag: String): Nothing {
        // connectedAndroidTest uninstalls the app afterwards, so log the screen instead of saving it.
        runCatching {
            val xml = ByteArrayOutputStream().also { device.dumpWindowHierarchy(it) }.toString()
            xml.chunked(3000).forEach { Log.i("PickerTest", "$tag: $it") }
        }
        fail(message)
        error("unreachable")
    }

    private fun writeAsShell(path: String, bytes: ByteArray) {
        val (output, input) = instrumentation.uiAutomation.executeShellCommandRw("tee $path")
        ParcelFileDescriptor.AutoCloseOutputStream(input).use { it.write(bytes) }
        ParcelFileDescriptor.AutoCloseInputStream(output).use { it.readBytes() }
        if (!shell("ls -l $path").contains(fileName)) fail("Shell did not write the PDF")
    }

    private fun shell(command: String): String =
        ParcelFileDescriptor.AutoCloseInputStream(
            instrumentation.uiAutomation.executeShellCommand(command),
        ).use { String(it.readBytes()) }

    private fun scan(path: String) {
        val done = CountDownLatch(1)
        MediaScannerConnection.scanFile(instrumentation.targetContext, arrayOf(path), null) { _, _ ->
            done.countDown()
        }
        done.await(20, TimeUnit.SECONDS)
    }

    private companion object {
        const val CONTENT = "0 0 1 rg 50 50 200 200 re f"
    }

    private fun onePagePdf(): ByteArray {
        val objects = listOf(
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] /Contents 4 0 R >>",
            CONTENT.let { "<< /Length ${it.length} >>\nstream\n$it\nendstream" },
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
}

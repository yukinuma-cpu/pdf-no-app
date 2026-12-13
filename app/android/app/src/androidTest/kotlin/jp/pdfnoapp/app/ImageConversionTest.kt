package jp.pdfnoapp.app

import android.util.Base64
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class ImageConversionTest {
    @Test
    fun convertsGifAndPreservesJpeg() {
        val gif = Base64.decode("R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAkQBADs=", Base64.DEFAULT)
        val jpeg = FileAccessChannel.normalizeImage(gif)
        assertTrue(jpeg.size > 2 && jpeg[0] == 0xff.toByte() && jpeg[1] == 0xd8.toByte())
        assertArrayEquals(jpeg, FileAccessChannel.normalizeImage(jpeg))
    }
}

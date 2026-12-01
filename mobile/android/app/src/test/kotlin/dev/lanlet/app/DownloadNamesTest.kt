package dev.lanlet.app

import org.junit.Assert.*
import org.junit.Test

class DownloadNamesTest {
    @Test fun `encoded original filename wins over fallback`() {
        assertEquals("测试照片+1.jpg", contentDispositionName("attachment; filename=download.jpg; filename*=UTF-8''%E6%B5%8B%E8%AF%95%E7%85%A7%E7%89%87+1.jpg"))
        assertEquals("sample-test-photo.jpg", contentDispositionName("attachment; filename*=UTF-8''sample-test-photo.jpg"))
    }
    @Test fun `plain names and invalid encoding use safe fallbacks`() {
        assertEquals("photo.jpg", contentDispositionName("attachment; filename=\"photo.jpg\""))
        assertEquals("fallback.jpg", contentDispositionName("attachment; filename=fallback.jpg; filename*=UTF-8''%invalid"))
        assertNull(contentDispositionName(null))
        assertNull(contentDispositionName("inline"))
        assertEquals("_private_test.jpg", contentDispositionName("attachment; filename=\"../private/test.jpg\""))
        assertTrue(contentDispositionName("attachment; filename=\"" + "测".repeat(200) + "\"")!!.toByteArray(Charsets.UTF_8).size <= 200)
    }
}

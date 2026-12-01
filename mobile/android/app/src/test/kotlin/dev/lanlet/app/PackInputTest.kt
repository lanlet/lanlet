package dev.lanlet.app

import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import org.junit.Assert.*
import org.junit.Test

class PackInputTest {
    @Test fun `picker results are inbox owned independently of a Dart callback`() {
        assertEquals(FileResultRoute.IMPORT_INBOX, fileResultRoute(IMPORT_PACK_REQUEST))
        assertEquals(FileResultRoute.EXPORT_CALLBACK, fileResultRoute(EXPORT_FILE_REQUEST))
        assertEquals(FileResultRoute.IGNORE, fileResultRoute(999))
    }

    @Test fun `only granted content VIEW and SEND are eligible`() {
        for (action in listOf("android.intent.action.VIEW", "android.intent.action.SEND")) {
            assertTrue(acceptsPackIntent(action, "content", true))
            assertFalse(acceptsPackIntent(action, "content", false))
            assertFalse(acceptsPackIntent(action, "file", true))
            assertFalse(acceptsPackIntent(action, "https", true))
            assertFalse(acceptsPackIntent(action, null, true))
        }
        assertFalse(acceptsPackIntent("android.intent.action.MAIN", "content", true))
        assertFalse(acceptsPackIntent("android.intent.action.SEND_MULTIPLE", "content", true))
    }

    @Test fun `provider size claims are unnecessary and bytes above limit never reach disk`() {
        val output = ByteArrayOutputStream()
        try {
            copyPack(ByteArrayInputStream(ByteArray(100)), output, 99)
            fail("Oversize input accepted")
        } catch (_: IllegalArgumentException) { }
        assertTrue(output.size() <= 99)
        val exact = ByteArrayOutputStream()
        copyPack(ByteArrayInputStream(byteArrayOf(1, 2, 3)), exact, 3)
        assertArrayEquals(byteArrayOf(1, 2, 3), exact.toByteArray())
    }
    @Test fun `cold and warm deliveries wait without overwriting or repeating active dialogs`() {
        val inbox = PackInbox(2)
        assertEquals(PackInbox.Reservation.ACCEPTED, inbox.reserve("cold"))
        assertEquals(PackInbox.Reservation.DUPLICATE, inbox.reserve("cold"))
        inbox.complete(mapOf("token" to "cold", "path" to "cold.zip"))
        assertEquals(PackInbox.Reservation.ACCEPTED, inbox.reserve("warm"))
        inbox.complete(mapOf("token" to "warm", "error" to "bad file"))
        assertEquals(PackInbox.Reservation.FULL, inbox.reserve("overflow"))
        assertEquals("cold.zip", inbox.take()!!["path"])
        assertEquals(PackInbox.Reservation.DUPLICATE, inbox.reserve("cold")) // Still awaiting confirmation.
        inbox.finish("cold")
        assertEquals("bad file", inbox.take()!!["error"])
        assertNull(inbox.take()) // Resuming does not replay a consumed delivery.
        assertEquals(PackInbox.Reservation.ACCEPTED, inbox.reserve("cold")) // Deliberately opening again is allowed.
    }

    @Test fun `overflow feedback is rate limited`() {
        val notice = InboxOverflowNotice(3000)
        assertTrue(notice.shouldShow(1000))
        assertFalse(notice.shouldShow(1001))
        assertFalse(notice.shouldShow(3999))
        assertTrue(notice.shouldShow(4000))
    }

}

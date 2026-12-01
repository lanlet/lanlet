package dev.lanlet.app

import java.io.InputStream
import java.io.OutputStream

internal const val MAX_PACK_BYTES = 64L * 1024 * 1024
internal const val IMPORT_PACK_REQUEST = 901
internal const val EXPORT_FILE_REQUEST = 902

internal enum class FileResultRoute { IMPORT_INBOX, EXPORT_CALLBACK, IGNORE }

internal fun fileResultRoute(requestCode: Int): FileResultRoute = when (requestCode) {
    IMPORT_PACK_REQUEST -> FileResultRoute.IMPORT_INBOX
    EXPORT_FILE_REQUEST -> FileResultRoute.EXPORT_CALLBACK
    else -> FileResultRoute.IGNORE
}

internal fun acceptsPackIntent(action: String?, scheme: String?, readGrant: Boolean): Boolean =
    action in setOf("android.intent.action.VIEW", "android.intent.action.SEND") &&
        scheme == "content" && readGrant

internal fun copyPack(input: InputStream, output: OutputStream, limit: Long = MAX_PACK_BYTES) {
    val buffer = ByteArray(65536)
    var total = 0L
    while (true) {
        val count = input.read(buffer)
        if (count < 0) return
        total += count
        require(total <= limit) { "功能包超过 64 MiB" }
        output.write(buffer, 0, count)
    }
}

/** All access is on the activity thread; reservations include copies and dialogs. */
internal class PackInbox(private val capacity: Int = 4) {
    enum class Reservation { ACCEPTED, DUPLICATE, FULL }
    private val active = mutableSetOf<String>()
    private val ready = ArrayDeque<Map<String, String>>()
    fun reserve(token: String): Reservation {
        if (token in active) return Reservation.DUPLICATE
        if (active.size >= capacity) return Reservation.FULL
        active.add(token)
        return Reservation.ACCEPTED
    }
    fun complete(message: Map<String, String>) { ready.addLast(message) }
    fun take(): Map<String, String>? = if (ready.isEmpty()) null else ready.removeFirst()
    fun finish(token: String?) { active.remove(token) }
}

/** Prevents a burst of rejected intents from covering the UI with Toasts. */
internal class InboxOverflowNotice(private val intervalMillis: Long = 3000) {
    private var lastShownAt = Long.MIN_VALUE
    fun shouldShow(nowMillis: Long): Boolean {
        if (lastShownAt != Long.MIN_VALUE && nowMillis - lastShownAt < intervalMillis) return false
        lastShownAt = nowMillis
        return true
    }
}

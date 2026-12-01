package dev.lanlet.app

import java.net.URLDecoder

/** RFC 5987 filename* takes precedence; document names must never contain paths. */
internal fun contentDispositionName(disposition: String?): String? {
    if (disposition == null) return null
    val encoded = Regex("(?:^|;)\\s*filename\\*\\s*=\\s*\"?UTF-8'[^']*'([^;\"]+)", RegexOption.IGNORE_CASE)
        .find(disposition)?.groupValues?.get(1)
    val decoded = encoded?.let {
        try { URLDecoder.decode(it.trim().replace("+", "%2B"), "UTF-8") } catch (_: IllegalArgumentException) { null }
    }
    val ordinary = Regex("(?:^|;)\\s*filename\\s*=\\s*(?:\"([^\"]*)\"|([^;]*))", RegexOption.IGNORE_CASE)
        .find(disposition)?.let { it.groupValues[1].ifEmpty { it.groupValues[2].trim() } }
    val name = (decoded ?: ordinary)?.replace(Regex("[\\\\/:*?\"<>|\\p{Cntrl}]"), "_")?.trim()?.trim('.')
    if (name.isNullOrBlank()) return null
    val result = StringBuilder()
    for (point in name.codePoints().toArray()) {
        val next = String(Character.toChars(point))
        if ((result.toString() + next).toByteArray(Charsets.UTF_8).size > 200) break
        result.append(next)
    }
    return result.toString().ifBlank { null }
}

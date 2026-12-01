package dev.lanlet.app

import android.app.Activity
import android.content.Intent
import android.content.ClipData
import androidx.core.content.FileProvider
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Process
import android.os.SystemClock
import android.provider.OpenableColumns
import android.widget.Toast
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

/** SAF grants access only to the document the user selects. No storage permission. */
class PlatformFiles(private val activity: MainActivity, engine: FlutterEngine) {
    private data class StagedPack(val file: File, val displayName: String)
    private var pending: MethodChannel.Result? = null
    private var exportFile: File? = null
    private val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "lanlet/platform")
    private val vault = CredentialVault(activity)
    private val inbox = PackInbox()
    private val overflowNotice = InboxOverflowNotice()
    private var closed = false
    init {
        // Staging has no authority to install anything and can be discarded after process death.
        activity.cacheDir.listFiles()?.filter { it.name.startsWith("import-") }?.forEach { it.delete() }
        WebActivity.favoriteAction = { nodeId, packId, reply ->
            channel.invokeMethod("toggleFavorite", mapOf("nodeId" to nodeId, "packId" to packId), object : MethodChannel.Result {
                override fun success(result: Any?) = reply(result as? Boolean)
                override fun error(code: String, message: String?, details: Any?) = reply(null)
                override fun notImplemented() = reply(null)
            })
        }
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "takePack" -> result.success(inbox.take())
                    "finishPack" -> {
                        inbox.finish(call.argument<String>("token"))
                        result.success(null)
                    }
                    "pickPack" -> {
                        check(pending == null) { "文件选择器已打开" }
                        pending = result
                        activity.startActivityForResult(Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            type = "*/*"; addCategory(Intent.CATEGORY_OPENABLE)
                        }, IMPORT_PACK_REQUEST)
                    }
                    "export" -> {
                        check(pending == null) { "文件选择器已打开" }
                        val source = File(requireNotNull(call.argument<String>("path")))
                        require(source.isFile)
                        exportFile = source; pending = result
                        activity.startActivityForResult(Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                            type = call.argument<String>("mime") ?: "application/zip"
                            addCategory(Intent.CATEGORY_OPENABLE)
                            putExtra(Intent.EXTRA_TITLE, call.argument<String>("name") ?: source.name)
                        }, EXPORT_FILE_REQUEST)
                    }
                    "shareLink" -> {
                        val url = requireNotNull(call.argument<String>("url"))
                        val parsed = Uri.parse(url)
                        val host = parsed.host.orEmpty()
                        require(parsed.scheme in listOf("http", "https") && host.isNotBlank())
                        require(parsed.userInfo == null && parsed.encodedQuery == null && parsed.encodedFragment == null)
                        require(host != "localhost" && host != "::1" && host != "0.0.0.0" && !host.startsWith("127."))
                        val send = Intent(Intent.ACTION_SEND).apply {
                            type = "text/plain"
                            putExtra(Intent.EXTRA_TEXT, url)
                        }
                        activity.startActivity(Intent.createChooser(send, call.argument<String>("title")))
                        result.success(null)
                    }
                    "shareFile" -> {
                        val source = File(requireNotNull(call.argument<String>("path")))
                        require(source.isFile)
                        val name = (call.argument<String>("name") ?: source.name).replace(Regex("[^\\p{L}\\p{N}._ -]"), "_").take(180).ifBlank { "app.lanlet" }
                        val mime = call.argument<String>("mime") ?: "application/zip"
                        Thread {
                            try {
                                val folder = File(activity.cacheDir, "shared").apply { mkdirs() }
                                // A later share cannot change the bytes behind an existing grant.
                                val batch = File(folder, java.util.UUID.randomUUID().toString()).apply { mkdirs() }
                                val copy = File(batch, name).also { source.copyTo(it) }
                                val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.sharedfiles", copy)
                                activity.runOnUiThread {
                                    try {
                                        check(!closed) { "Activity closed" }
                                        val send = Intent(Intent.ACTION_SEND).apply {
                                            type = mime
                                            putExtra(Intent.EXTRA_STREAM, uri)
                                            clipData = ClipData.newRawUri("Lanlet", uri)
                                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                        }
                                        activity.startActivity(Intent.createChooser(send, null))
                                        result.success(null)
                                    } catch (error: Exception) { result.error("SHARE", error.message, null) }
                                }
                            } catch (error: Exception) { activity.runOnUiThread { result.error("SHARE", error.message, null) } }
                        }.start()
                    }
                    "apk" -> {
                        val app = activity.applicationInfo
                        check(app.splitSourceDirs.isNullOrEmpty()) { "当前安装来自拆分包，请安装完整 Lanlet APK 后导出" }
                        result.success(app.sourceDir)
                    }
                    "accessRevoked" -> {
                        WebActivity.accessRevoked(call.argument<String>("nodeId"), call.argument<String>("packId"), call.argument<Int>("status") ?: 403)
                        result.success(null)
                    }
                    "getCredential" -> result.success(vault.get(requireNotNull(call.argument<String>("nodeId")), requireNotNull(call.argument<String>("packId"))))
                    "saveCredential" -> {
                        vault.put(requireNotNull(call.argument<String>("nodeId")), requireNotNull(call.argument<String>("packId")), requireNotNull(call.argument<String>("password")))
                        result.success(null)
                    }
                    "forgetCredentials" -> {
                        vault.forget(call.argument<String>("nodeId"), call.argument<String>("packId"))
                        result.success(null)
                    }
                    "openCommunity" -> {
                        check(android.os.Build.VERSION.SDK_INT >= 28) { "独立社区窗口需要 Android 9 或更高版本" }
                        val url = requireNotNull(call.argument<String>("url"))
                        val parsed = Uri.parse(url)
                        require(parsed.scheme == "https" && !parsed.host.isNullOrBlank() && parsed.userInfo == null)
                        activity.startActivity(Intent(activity, CommunityActivity::class.java).putExtra("url", url))
                        result.success(null)
                    }
                    "openWeb" -> {
                        val url = requireNotNull(call.argument<String>("url"))
                        val parsed = android.net.Uri.parse(url)
                        require(parsed.scheme in listOf("http", "https") && !parsed.host.isNullOrBlank() && parsed.userInfo == null)
                        activity.startActivity(Intent(activity, WebActivity::class.java).putExtra("url", url).putExtra("title", call.argument<String>("title")).putExtra("nodeId", call.argument<String>("nodeId")).putExtra("packId", call.argument<String>("packId")).putExtra("favorite", call.argument<Boolean>("favorite") == true).putExtra("english", call.argument<Boolean>("english") == true).putExtra("dark", call.argument<Boolean>("dark") == true))
                        result.success(null)
                    }
                    "hosting" -> {
                        if (call.argument<Boolean>("enabled") == true) {
                            val intent = Intent(activity, HostService::class.java)
                            if (android.os.Build.VERSION.SDK_INT >= 26) activity.startForegroundService(intent) else activity.startService(intent)
                        } else activity.stopService(Intent(activity, HostService::class.java))
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (error: Exception) {
                pending = null
                result.error("PLATFORM", error.message, null)
            }
        }
    }
    fun onActivityResult(request: Int, status: Int, data: Intent?) {
        if (fileResultRoute(request) == FileResultRoute.IGNORE) return
        if (fileResultRoute(request) == FileResultRoute.IMPORT_INBOX) {
            // The Dart future cannot survive Activity/process recreation. Resolve it
            // when present, but always deliver a selected document through the inbox.
            val callback = pending
            pending = null
            callback?.success(null)
            val uri = data?.data
            if (status == Activity.RESULT_OK && uri != null) {
                enqueue(uri.toString()) { stage(uri) }
            }
            return
        }
        val callback = pending ?: return
        pending = null
        val uri = data?.data
        val source = exportFile
        exportFile = null
        if (status != Activity.RESULT_OK || uri == null) { callback.success(null); return }
        // Documents can be large and remote providers can block: never copy on the UI thread.
        Thread {
            try {
                val exportSource = requireNotNull(source)
                activity.contentResolver.openOutputStream(uri, "wt")!!.use { output -> exportSource.inputStream().use { it.copyTo(output) } }
                val path = uri.toString()
                activity.runOnUiThread { callback.success(path) }
            } catch (error: Exception) {
                activity.runOnUiThread { callback.error("FILE", error.message, null) }
            }
        }.start()
    }

    private fun stage(uri: Uri): StagedPack {
        require(uri.scheme == "content") { "请选择可读取的文档" }
        require(activity.checkUriPermission(uri, Process.myPid(), Process.myUid(),
            Intent.FLAG_GRANT_READ_URI_PERMISSION) == PackageManager.PERMISSION_GRANTED) { "文件未授予读取权限，请重新选择" }
        val displayName = try {
            activity.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
                val column = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (column >= 0 && cursor.moveToFirst()) cursor.getString(column) else null
            }
        } catch (_: Exception) { null }?.takeIf { it.isNotBlank() } ?: "收到的网页应用.zip"
        val dest = File.createTempFile("import-", ".zip", activity.cacheDir)
        try {
            requireNotNull(activity.contentResolver.openInputStream(uri)).use { input ->
                dest.outputStream().use { output -> copyPack(input, output) }
            }
            return StagedPack(dest, displayName)
        } catch (error: Exception) {
            dest.delete()
            throw error
        }
    }

    @Suppress("DEPRECATION")
    fun receiveIntent(intent: Intent) {
        if (intent.action !in setOf(Intent.ACTION_VIEW, Intent.ACTION_SEND)) return
        val uri = try {
            if (intent.action == Intent.ACTION_SEND) intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM) else intent.data
        } catch (_: Exception) { null }
        val token = uri?.toString() ?: "invalid"
        enqueue(token) {
            require(acceptsPackIntent(intent.action, uri?.scheme,
                intent.flags and Intent.FLAG_GRANT_READ_URI_PERMISSION != 0)) { "请通过文件管理器授予文档读取权限后打开" }
            stage(requireNotNull(uri))
        }
    }

    private fun enqueue(token: String, stagePack: () -> StagedPack) {
        if (closed) return
        when (inbox.reserve(token)) {
            PackInbox.Reservation.DUPLICATE -> return
            PackInbox.Reservation.FULL -> {
                if (overflowNotice.shouldShow(SystemClock.elapsedRealtime())) {
                    Toast.makeText(activity, "已有多个功能包等待处理，请稍后再打开", Toast.LENGTH_SHORT).show()
                }
                return
            }
            PackInbox.Reservation.ACCEPTED -> Unit
        }
        Thread {
            val message = try {
                val staged = stagePack()
                mapOf("token" to token, "path" to staged.file.absolutePath, "displayName" to staged.displayName)
            } catch (error: Exception) {
                mapOf("token" to token, "error" to (error.message ?: "无法读取功能包"))
            }
            activity.runOnUiThread {
                if (closed) {
                    message["path"]?.let { File(it).delete() }
                } else {
                    inbox.complete(message)
                    channel.invokeMethod("packsAvailable", null)
                }
            }
        }.start()
    }

    fun close() {
        closed = true
        while (true) {
            val message = inbox.take() ?: break
            message["path"]?.let { File(it).delete() }
        }
        WebActivity.favoriteAction = null
        channel.setMethodCallHandler(null)
    }

}
